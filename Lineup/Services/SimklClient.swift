import Foundation
import Security
import Observation

/// Simkl PIN authorization session returned by `GET /oauth/pin`.
struct SimklPINSession: Equatable, Sendable {
    let userCode: String
    let verificationURL: URL
    let expiresAt: Date
    let pollInterval: TimeInterval

    /// Pre-filled verification URL (`https://simkl.com/pin/<CODE>`) so Safari
    /// opens with the PIN already entered.
    var prefilledURL: URL {
        let cleaned = userCode.replacingOccurrences(of: "-", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return verificationURL }
        let base = verificationURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return URL(string: "\(base)/\(cleaned)") ?? verificationURL
    }
}

struct SimklAccount: Codable, Equatable, Sendable {
    let id: Int
    let username: String
}

enum SimklError: LocalizedError {
    case missingClientID
    case invalidResponse
    case serverMessage(String)

    var errorDescription: String? {
        switch self {
        case .missingClientID:
            return "Simkl Client ID isn’t configured yet. Add LINEUP_SIMKL_CLIENT_ID to your build secrets or enter a Client ID below."
        case .invalidResponse:
            return "Simkl returned an unexpected response. Try again."
        case .serverMessage(let message):
            return message
        }
    }
}

/// Manages Simkl PIN-code linking, secure token storage, and watch history sync.
@MainActor
@Observable
final class SimklTrackingStore {
    static let shared = SimklTrackingStore()

    static let customClientIDKey = "Lineup.tracking.simklClientID.v1"
    private static let accountDefaultsKey = "Lineup.tracking.simklAccount.v1"
    private static let lastSyncedKey = "Lineup.tracking.simklLastSynced.v1"
    private static let syncedCountKey = "Lineup.tracking.simklSyncedCount.v1"
    private static let keychainService = "com.nulldev85.Lineup.simkl"
    private static let keychainAccount = "access_token"

    private(set) var account: SimklAccount?
    private(set) var isSyncing = false
    private(set) var lastSynced: Date?
    private(set) var syncedCount: Int = 0
    private(set) var lastError: String?

    var isLinked: Bool { account != nil && accessToken != nil }

    var statusSummary: String {
        if let account {
            return account.username.isEmpty ? "Linked" : "@\(account.username)"
        }
        return "Not linked"
    }

    var effectiveClientID: String? {
        let custom = (UserDefaults.standard.string(forKey: Self.customClientIDKey) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !custom.isEmpty { return custom }
        if let bundled = Self.bundledClientID(), !bundled.isEmpty { return bundled }
        return nil
    }

    var hasBundledClientID: Bool {
        if let bundled = Self.bundledClientID(), !bundled.isEmpty { return true }
        return false
    }

    private var accessToken: String? {
        Self.readKeychainToken()
    }

    private init() {
        restore()
    }

    func restore() {
        if let data = UserDefaults.standard.data(forKey: Self.accountDefaultsKey),
           let decoded = try? JSONDecoder().decode(SimklAccount.self, from: data),
           Self.readKeychainToken() != nil {
            account = decoded
        } else {
            account = nil
        }
        if let ts = UserDefaults.standard.object(forKey: Self.lastSyncedKey) as? TimeInterval {
            lastSynced = Date(timeIntervalSince1970: ts)
        }
        syncedCount = UserDefaults.standard.integer(forKey: Self.syncedCountKey)
    }

    func requestPIN() async throws -> SimklPINSession {
        guard let clientID = effectiveClientID else { throw SimklError.missingClientID }
        var components = URLComponents(string: "https://api.simkl.com/oauth/pin")!
        components.queryItems = [URLQueryItem(name: "client_id", value: clientID)]
        guard let url = components.url else { throw SimklError.invalidResponse }

        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw SimklError.invalidResponse
        }
        struct PINResponse: Decodable {
            let result: String?
            let user_code: String?
            let verification_url: String?
            let expires_in: Double?
            let interval: Double?
            let message: String?
        }
        let decoded = try JSONDecoder().decode(PINResponse.self, from: data)
        guard decoded.result == "OK", let code = decoded.user_code, !code.isEmpty else {
            throw SimklError.serverMessage(decoded.message ?? "Could not start Simkl sign-in.")
        }
        let verifyURL = decoded.verification_url.flatMap(URL.init(string:)) ?? URL(string: "https://simkl.com/pin")!
        let ttl = max(60, decoded.expires_in ?? 900)
        let interval = max(3, decoded.interval ?? 5)
        return SimklPINSession(
            userCode: code,
            verificationURL: verifyURL,
            expiresAt: Date().addingTimeInterval(ttl),
            pollInterval: interval
        )
    }

    /// Polls Simkl once for PIN approval. Returns `true` once linked.
    func pollPIN(_ session: SimklPINSession) async throws -> Bool {
        guard let clientID = effectiveClientID else { throw SimklError.missingClientID }
        let cleaned = session.userCode.replacingOccurrences(of: "-", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        var components = URLComponents(string: "https://api.simkl.com/oauth/pin/\(cleaned)")!
        components.queryItems = [URLQueryItem(name: "client_id", value: clientID)]
        guard let url = components.url else { throw SimklError.invalidResponse }

        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            return false
        }
        struct PollResponse: Decodable {
            let result: String?
            let access_token: String?
            let message: String?
        }
        let decoded = try JSONDecoder().decode(PollResponse.self, from: data)
        guard decoded.result == "OK", let token = decoded.access_token, !token.isEmpty else {
            return false
        }
        Self.saveKeychainToken(token)
        let profile = (try? await fetchAccount(token: token, clientID: clientID))
            ?? SimklAccount(id: 0, username: "Simkl")
        account = profile
        if let encoded = try? JSONEncoder().encode(profile) {
            UserDefaults.standard.set(encoded, forKey: Self.accountDefaultsKey)
        }
        lastError = nil
        Task { await syncNow() }
        return true
    }

    func syncNow() async {
        guard let clientID = effectiveClientID, let token = accessToken else { return }
        guard !isSyncing else { return }
        isSyncing = true
        lastError = nil
        defer { isSyncing = false }

        do {
            var request = URLRequest(url: URL(string: "https://api.simkl.com/sync/all-items/")!)
            request.timeoutInterval = 20
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue(clientID, forHTTPHeaderField: "simkl-api-key")
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                lastError = "Simkl sync failed. Try again in a moment."
                return
            }
            if let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                let movies = (root["movies"] as? [Any])?.count ?? 0
                let shows = (root["shows"] as? [Any])?.count ?? 0
                let anime = (root["anime"] as? [Any])?.count ?? 0
                syncedCount = movies + shows + anime
                UserDefaults.standard.set(syncedCount, forKey: Self.syncedCountKey)
            }
            let now = Date()
            lastSynced = now
            UserDefaults.standard.set(now.timeIntervalSince1970, forKey: Self.lastSyncedKey)
        } catch {
            lastError = error.localizedDescription
        }
    }

    func unlink() {
        Self.deleteKeychainToken()
        account = nil
        lastSynced = nil
        syncedCount = 0
        lastError = nil
        UserDefaults.standard.removeObject(forKey: Self.accountDefaultsKey)
        UserDefaults.standard.removeObject(forKey: Self.lastSyncedKey)
        UserDefaults.standard.removeObject(forKey: Self.syncedCountKey)
    }

    private func fetchAccount(token: String, clientID: String) async throws -> SimklAccount {
        var request = URLRequest(url: URL(string: "https://api.simkl.com/users/settings")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(clientID, forHTTPHeaderField: "simkl-api-key")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw SimklError.invalidResponse
        }
        struct SettingsResponse: Decodable {
            struct User: Decodable { let name: String? }
            struct Account: Decodable { let id: Int? }
            let user: User?
            let account: Account?
        }
        let decoded = try JSONDecoder().decode(SettingsResponse.self, from: data)
        return SimklAccount(
            id: decoded.account?.id ?? 0,
            username: decoded.user?.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "Simkl"
        )
    }

    private static func bundledClientID() -> String? {
        guard let url = Bundle.main.url(forResource: "LineupMetadata", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let values = try? JSONDecoder().decode([String: String].self, from: data) else {
            return nil
        }
        let raw = values["simkl"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        return raw?.isEmpty == false ? raw : nil
    }

    // MARK: - Keychain

    private static func saveKeychainToken(_ token: String) {
        let data = Data(token.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount
        ]
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }

    private static func readKeychainToken() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              let token = String(data: data, encoding: .utf8),
              !token.isEmpty else {
            return nil
        }
        return token
    }

    private static func deleteKeychainToken() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount
        ]
        SecItemDelete(query as CFDictionary)
    }
}
