import Foundation
import Security
import Observation

/// Simkl AUTH V2 Device / PIN authorization session returned by `POST /oauth2/device`.
struct SimklPINSession: Equatable, Sendable {
    let deviceCode: String
    let userCode: String
    let verificationURL: URL
    let verificationCompleteURL: URL?
    let expiresAt: Date
    let pollInterval: TimeInterval

    /// Pre-filled verification URL (`https://simkl.com/pin?pin=<CODE>`) so Safari
    /// opens with the PIN already entered.
    var prefilledURL: URL {
        if let verificationCompleteURL { return verificationCompleteURL }
        let cleaned = userCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return verificationURL }
        var components = URLComponents(url: verificationURL, resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "pin", value: cleaned)]
        return components?.url ?? verificationURL
    }
}

struct SimklAccount: Codable, Equatable, Sendable {
    let id: Int
    let username: String
}

enum SimklPollOutcome: Equatable, Sendable {
    case pending
    case slowDown
    case expired
    case linked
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

/// Manages Simkl AUTH V2 PIN-code linking, secure Keychain token storage,
/// automatic refresh-token rotation, and watch history sync.
@MainActor
@Observable
final class SimklTrackingStore {
    static let shared = SimklTrackingStore()

    static let customClientIDKey = "Lineup.tracking.simklClientID.v1"
    private static let accountDefaultsKey = "Lineup.tracking.simklAccount.v1"
    private static let lastSyncedKey = "Lineup.tracking.simklLastSynced.v1"
    private static let syncedCountKey = "Lineup.tracking.simklSyncedCount.v1"
    private static let tokenExpiresAtKey = "Lineup.tracking.simklTokenExpiresAt.v1"
    private static let keychainService = "com.nulldev85.Lineup.simkl"
    private static let keychainAccessAccount = "access_token"
    private static let keychainRefreshAccount = "refresh_token"
    private static let userAgent = "Lineup/1.0"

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
        Self.readKeychain(account: Self.keychainAccessAccount)
    }

    private var refreshToken: String? {
        Self.readKeychain(account: Self.keychainRefreshAccount)
    }

    private init() {
        restore()
    }

    func restore() {
        if let data = UserDefaults.standard.data(forKey: Self.accountDefaultsKey),
           let decoded = try? JSONDecoder().decode(SimklAccount.self, from: data),
           Self.readKeychain(account: Self.keychainAccessAccount) != nil {
            account = decoded
        } else {
            account = nil
        }
        if let ts = UserDefaults.standard.object(forKey: Self.lastSyncedKey) as? TimeInterval {
            lastSynced = Date(timeIntervalSince1970: ts)
        }
        syncedCount = UserDefaults.standard.integer(forKey: Self.syncedCountKey)
    }

    /// Starts Simkl AUTH V2 Device Authorization (`POST /oauth2/device`).
    func requestPIN() async throws -> SimklPINSession {
        guard let clientID = effectiveClientID else { throw SimklError.missingClientID }
        var request = URLRequest(url: URL(string: "https://api.simkl.com/oauth2/device")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.httpBody = Self.formEncoded([
            ("client_id", clientID),
            ("scope", "media:read media:write")
        ])

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw SimklError.invalidResponse }

        struct DeviceResponse: Decodable {
            let device_code: String?
            let user_code: String?
            let verification_uri: String?
            let verification_uri_complete: String?
            let expires_in: Double?
            let interval: Double?
            let error: String?
            let error_description: String?
            let message: String?
        }

        let decoded = try? JSONDecoder().decode(DeviceResponse.self, from: data)
        guard (200...299).contains(http.statusCode),
              let deviceCode = decoded?.device_code, !deviceCode.isEmpty,
              let userCode = decoded?.user_code, !userCode.isEmpty else {
            let detail = decoded?.error_description ?? decoded?.message ?? decoded?.error
            throw SimklError.serverMessage(detail ?? "Could not start Simkl sign-in (HTTP \(http.statusCode)).")
        }

        let verifyURL = decoded?.verification_uri.flatMap(URL.init(string:)) ?? URL(string: "https://simkl.com/pin")!
        let completeURL = decoded?.verification_uri_complete.flatMap(URL.init(string:))
        let ttl = max(60, decoded?.expires_in ?? 900)
        let interval = max(3, decoded?.interval ?? 5)

        return SimklPINSession(
            deviceCode: deviceCode,
            userCode: userCode,
            verificationURL: verifyURL,
            verificationCompleteURL: completeURL,
            expiresAt: Date().addingTimeInterval(ttl),
            pollInterval: interval
        )
    }

    /// Polls Simkl AUTH V2 token endpoint (`POST /oauth2/token`) for device approval.
    func pollPIN(_ session: SimklPINSession) async throws -> SimklPollOutcome {
        guard let clientID = effectiveClientID else { throw SimklError.missingClientID }
        var request = URLRequest(url: URL(string: "https://api.simkl.com/oauth2/token")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.httpBody = Self.formEncoded([
            ("grant_type", "urn:ietf:params:oauth:grant-type:device_code"),
            ("client_id", clientID),
            ("device_code", session.deviceCode)
        ])

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { return .pending }

        struct TokenResponse: Decodable {
            let access_token: String?
            let refresh_token: String?
            let expires_in: Double?
            let error: String?
            let error_description: String?
        }

        let decoded = try? JSONDecoder().decode(TokenResponse.self, from: data)

        if (200...299).contains(http.statusCode),
           let token = decoded?.access_token, !token.isEmpty {
            storeTokens(
                accessToken: token,
                refreshToken: decoded?.refresh_token,
                expiresIn: decoded?.expires_in
            )
            let profile = (try? await fetchAccount(token: token, clientID: clientID))
                ?? SimklAccount(id: 0, username: "Simkl")
            account = profile
            if let encoded = try? JSONEncoder().encode(profile) {
                UserDefaults.standard.set(encoded, forKey: Self.accountDefaultsKey)
            }
            lastError = nil
            Task { await syncNow() }
            return .linked
        }

        switch decoded?.error {
        case "slow_down":
            return .slowDown
        case "expired_token", "access_denied":
            return .expired
        default:
            return .pending
        }
    }

    func syncNow() async {
        guard let clientID = effectiveClientID else { return }
        guard !isSyncing else { return }
        isSyncing = true
        lastError = nil
        defer { isSyncing = false }

        guard let token = await validAccessToken(clientID: clientID) else {
            lastError = "Simkl session expired. Unlink and link again."
            return
        }

        do {
            var request = URLRequest(url: URL(string: "https://api.simkl.com/sync/all-items/")!)
            request.timeoutInterval = 20
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue(clientID, forHTTPHeaderField: "simkl-api-key")
            var (data, response) = try await URLSession.shared.data(for: request)

            if let http = response as? HTTPURLResponse, http.statusCode == 401,
               let refreshed = await refreshAccessToken(clientID: clientID) {
                request.setValue("Bearer \(refreshed)", forHTTPHeaderField: "Authorization")
                (data, response) = try await URLSession.shared.data(for: request)
            }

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
        Self.deleteKeychain(account: Self.keychainAccessAccount)
        Self.deleteKeychain(account: Self.keychainRefreshAccount)
        account = nil
        lastSynced = nil
        syncedCount = 0
        lastError = nil
        UserDefaults.standard.removeObject(forKey: Self.accountDefaultsKey)
        UserDefaults.standard.removeObject(forKey: Self.lastSyncedKey)
        UserDefaults.standard.removeObject(forKey: Self.syncedCountKey)
        UserDefaults.standard.removeObject(forKey: Self.tokenExpiresAtKey)
    }

    private func validAccessToken(clientID: String) async -> String? {
        guard let current = accessToken else { return nil }
        let expiresAt = UserDefaults.standard.double(forKey: Self.tokenExpiresAtKey)
        if expiresAt > 0, Date().timeIntervalSince1970 >= expiresAt - 300 {
            if let refreshed = await refreshAccessToken(clientID: clientID) {
                return refreshed
            }
        }
        return current
    }

    private func refreshAccessToken(clientID: String) async -> String? {
        guard let refresh = refreshToken, !refresh.isEmpty else { return nil }
        var request = URLRequest(url: URL(string: "https://api.simkl.com/oauth2/token")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.httpBody = Self.formEncoded([
            ("grant_type", "refresh_token"),
            ("client_id", clientID),
            ("refresh_token", refresh)
        ])

        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            return nil
        }

        struct RefreshResponse: Decodable {
            let access_token: String?
            let refresh_token: String?
            let expires_in: Double?
        }

        guard let decoded = try? JSONDecoder().decode(RefreshResponse.self, from: data),
              let newAccess = decoded.access_token, !newAccess.isEmpty else {
            return nil
        }

        storeTokens(
            accessToken: newAccess,
            refreshToken: decoded.refresh_token ?? refresh,
            expiresIn: decoded.expires_in
        )
        return newAccess
    }

    private func storeTokens(accessToken: String, refreshToken: String?, expiresIn: Double?) {
        Self.saveKeychain(accessToken, account: Self.keychainAccessAccount)
        if let refreshToken, !refreshToken.isEmpty {
            Self.saveKeychain(refreshToken, account: Self.keychainRefreshAccount)
        }
        if let expiresIn, expiresIn > 0 {
            let expiry = Date().timeIntervalSince1970 + expiresIn
            UserDefaults.standard.set(expiry, forKey: Self.tokenExpiresAtKey)
        }
    }

    private func fetchAccount(token: String, clientID: String) async throws -> SimklAccount {
        var request = URLRequest(url: URL(string: "https://api.simkl.com/users/settings")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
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

    private static func formEncoded(_ pairs: [(String, String)]) -> Data? {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "+&=")
        let joined = pairs.map { key, value in
            let k = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
            let v = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
            return "\(k)=\(v)"
        }.joined(separator: "&")
        return joined.data(using: .utf8)
    }

    private static func bundledClientID() -> String? {
        guard let url = Bundle.main.url(forResource: "LineupMetadata", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let values = try? JSONDecoder().decode([String: String].self, from: data) else {
            return nil
        }
        return values["simkl"]?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Keychain

    private static func saveKeychain(_ token: String, account: String) {
        let data = Data(token.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
        var attributes = query
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(attributes as CFDictionary, nil)
    }

    private static func readKeychain(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: account,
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

    private static func deleteKeychain(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}
