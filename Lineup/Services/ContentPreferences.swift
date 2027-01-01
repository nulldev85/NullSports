import Foundation
import Observation

enum ContentRefreshFrequency: String, CaseIterable, Identifiable, Sendable {
    case oneDay = "1d"
    case twoDays = "2d"
    case threeDays = "3d"
    case fiveDays = "5d"
    case sevenDays = "7d"
    case everyAccess = "every"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .oneDay: "1 day"
        case .twoDays: "2 days"
        case .threeDays: "3 days"
        case .fiveDays: "5 days"
        case .sevenDays: "7 days"
        case .everyAccess: "Every access"
        }
    }

    var interval: TimeInterval {
        switch self {
        case .oneDay: 86_400
        case .twoDays: 2 * 86_400
        case .threeDays: 3 * 86_400
        case .fiveDays: 5 * 86_400
        case .sevenDays: 7 * 86_400
        case .everyAccess: 0
        }
    }
}

enum EPGRefreshFrequency: String, CaseIterable, Identifiable, Sendable {
    case h8 = "8h"
    case h12 = "12h"
    case h24 = "24h"
    case h36 = "36h"
    case h48 = "48h"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .h8: "8 h"
        case .h12: "12 h"
        case .h24: "24 h"
        case .h36: "36 h"
        case .h48: "48 h"
        }
    }

    var interval: TimeInterval {
        switch self {
        case .h8: 8 * 3600
        case .h12: 12 * 3600
        case .h24: 24 * 3600
        case .h36: 36 * 3600
        case .h48: 48 * 3600
        }
    }
}

enum ContentCategoryOrder: String, CaseIterable, Identifiable, Sendable {
    case defaultOrder = "default"
    case ascending = "az"
    case descending = "za"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .defaultOrder: "Default"
        case .ascending: "A → Z"
        case .descending: "Z → A"
        }
    }
}

enum ContentCategoryKind: String, CaseIterable, Identifiable, Sendable {
    case movies
    case series
    case live

    var id: String { rawValue }

    var title: String {
        switch self {
        case .movies: "Movies"
        case .series: "Series"
        case .live: "Live"
        }
    }
}

struct ContentMetadataLanguage: Identifiable, Equatable, Hashable, Sendable {
    let code: String
    let title: String
    var id: String { code }

    static let sameAsApp = ContentMetadataLanguage(code: "app", title: "Same as app")

    static let all: [ContentMetadataLanguage] = [
        .sameAsApp,
        ContentMetadataLanguage(code: "af-ZA", title: "Afrikaans"),
        ContentMetadataLanguage(code: "ca-AD", title: "Català (Andorra)"),
        ContentMetadataLanguage(code: "ca-ES", title: "Català (Espanya)"),
        ContentMetadataLanguage(code: "cs-CZ", title: "Čeština"),
        ContentMetadataLanguage(code: "da-DK", title: "Dansk"),
        ContentMetadataLanguage(code: "de-DE", title: "Deutsch"),
        ContentMetadataLanguage(code: "en-AU", title: "English (Australia)"),
        ContentMetadataLanguage(code: "en-CA", title: "English (Canada)"),
        ContentMetadataLanguage(code: "en-GB", title: "English (United Kingdom)"),
        ContentMetadataLanguage(code: "en-US", title: "English (United States)"),
        ContentMetadataLanguage(code: "es-ES", title: "Español"),
        ContentMetadataLanguage(code: "fr-FR", title: "Français"),
        ContentMetadataLanguage(code: "it-IT", title: "Italiano"),
        ContentMetadataLanguage(code: "nl-NL", title: "Nederlands"),
        ContentMetadataLanguage(code: "pl-PL", title: "Polski"),
        ContentMetadataLanguage(code: "pt-BR", title: "Português"),
        ContentMetadataLanguage(code: "sv-SE", title: "Svenska"),
        ContentMetadataLanguage(code: "tr-TR", title: "Türkçe"),
        ContentMetadataLanguage(code: "ja-JP", title: "日本語"),
        ContentMetadataLanguage(code: "ko-KR", title: "한국어"),
        ContentMetadataLanguage(code: "zh-CN", title: "中文")
    ]

    static func option(for code: String) -> ContentMetadataLanguage {
        all.first { $0.code == code } ?? .sameAsApp
    }
}

/// Thread-safe static accessors for background actors (`LibraryMetadataResolver`,
/// `ProviderVOD`, `SportsLibrary`).
enum ContentPreferences {
    static let contentRefreshKey = "lineup.content.refreshFrequency.v1"
    static let epgRefreshKey = "lineup.content.epgRefreshFrequency.v1"
    static let metadataLanguageKey = "lineup.content.metadataLanguage.v1"
    static let includeAdultKey = "lineup.content.includeAdult.v1"
    static let categoryOrderPrefix = "lineup.content.categoryOrder.v1."
    static let smartHidePrefix = "lineup.content.smartHide.v1."
    static let customNamesPrefix = "lineup.content.customNames.v1."
    static let customOrderPrefix = "lineup.content.customOrder.v1."
    static let vodHiddenPrefix = "lineup.content.vodHidden.v1."

    static var contentRefreshFrequency: ContentRefreshFrequency {
        let raw = UserDefaults.standard.string(forKey: contentRefreshKey) ?? ""
        return ContentRefreshFrequency(rawValue: raw) ?? .oneDay
    }

    static var contentRefreshInterval: TimeInterval {
        contentRefreshFrequency.interval
    }

    static var epgRefreshFrequency: EPGRefreshFrequency {
        let raw = UserDefaults.standard.string(forKey: epgRefreshKey) ?? ""
        return EPGRefreshFrequency(rawValue: raw) ?? .h8
    }

    static var epgRefreshInterval: TimeInterval {
        epgRefreshFrequency.interval
    }

    static var metadataLanguageCode: String {
        UserDefaults.standard.string(forKey: metadataLanguageKey) ?? ContentMetadataLanguage.sameAsApp.code
    }

    static var resolvedTMDBLanguage: String {
        let code = metadataLanguageCode
        if code == ContentMetadataLanguage.sameAsApp.code {
            return Locale.preferredLanguages.first ?? "en-US"
        }
        return code
    }

    static var includeAdultContent: Bool {
        UserDefaults.standard.bool(forKey: includeAdultKey)
    }
}

/// Observable store backing Content Management, Smart Hide, Metadata, and Refresh settings.
@MainActor
@Observable
final class ContentPreferencesStore {
    static let shared = ContentPreferencesStore()

    private(set) var revision: Int = 0

    var contentRefresh: ContentRefreshFrequency {
        didSet {
            UserDefaults.standard.set(contentRefresh.rawValue, forKey: ContentPreferences.contentRefreshKey)
            bump()
        }
    }

    var epgRefresh: EPGRefreshFrequency {
        didSet {
            UserDefaults.standard.set(epgRefresh.rawValue, forKey: ContentPreferences.epgRefreshKey)
            bump()
        }
    }

    var metadataLanguage: String {
        didSet {
            UserDefaults.standard.set(metadataLanguage, forKey: ContentPreferences.metadataLanguageKey)
            bump()
        }
    }

    var includeAdultContent: Bool {
        didSet {
            UserDefaults.standard.set(includeAdultContent, forKey: ContentPreferences.includeAdultKey)
            bump()
        }
    }

    private init() {
        contentRefresh = ContentPreferences.contentRefreshFrequency
        epgRefresh = ContentPreferences.epgRefreshFrequency
        metadataLanguage = ContentPreferences.metadataLanguageCode
        includeAdultContent = ContentPreferences.includeAdultContent
    }

    private func bump() {
        revision &+= 1
        CloudSettingsSync.shared.localSettingsChanged()
    }

    // MARK: - Category Order

    func categoryOrder(for kind: ContentCategoryKind) -> ContentCategoryOrder {
        _ = revision
        let raw = UserDefaults.standard.string(forKey: ContentPreferences.categoryOrderPrefix + kind.rawValue) ?? ""
        return ContentCategoryOrder(rawValue: raw) ?? .defaultOrder
    }

    func setCategoryOrder(_ order: ContentCategoryOrder, for kind: ContentCategoryKind) {
        UserDefaults.standard.set(order.rawValue, forKey: ContentPreferences.categoryOrderPrefix + kind.rawValue)
        if order != .defaultOrder {
            // Clear manual drag order when switching to alphabetical sort.
            UserDefaults.standard.removeObject(forKey: ContentPreferences.customOrderPrefix + kind.rawValue)
        }
        bump()
    }

    // MARK: - Smart Hide Keywords

    func smartHideKeywords(for kind: ContentCategoryKind) -> [String] {
        _ = revision
        return UserDefaults.standard.stringArray(forKey: ContentPreferences.smartHidePrefix + kind.rawValue) ?? []
    }

    func addSmartHideKeyword(_ raw: String, for kind: ContentCategoryKind) {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        var list = smartHideKeywords(for: kind)
        guard !list.contains(where: { $0.caseInsensitiveCompare(cleaned) == .orderedSame }) else { return }
        list.append(cleaned)
        UserDefaults.standard.set(list, forKey: ContentPreferences.smartHidePrefix + kind.rawValue)
        bump()
    }

    func removeSmartHideKeyword(_ keyword: String, for kind: ContentCategoryKind) {
        var list = smartHideKeywords(for: kind)
        list.removeAll { $0.caseInsensitiveCompare(keyword) == .orderedSame }
        UserDefaults.standard.set(list, forKey: ContentPreferences.smartHidePrefix + kind.rawValue)
        bump()
    }

    func matchesSmartHide(_ categoryName: String, for kind: ContentCategoryKind) -> Bool {
        let keywords = smartHideKeywords(for: kind)
        guard !keywords.isEmpty else { return false }
        let lower = categoryName.lowercased()
        return keywords.contains { lower.contains($0.lowercased()) }
    }

    // MARK: - Custom Category Names

    func customNames(for kind: ContentCategoryKind) -> [String: String] {
        _ = revision
        guard let data = UserDefaults.standard.data(forKey: ContentPreferences.customNamesPrefix + kind.rawValue),
              let dict = try? JSONDecoder().decode([String: String].self, from: data) else {
            return [:]
        }
        return dict
    }

    func displayName(for category: XtreamCategory, kind: ContentCategoryKind) -> String {
        let custom = customNames(for: kind)[category.id]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return custom.isEmpty ? category.categoryName : custom
    }

    func setCustomName(_ name: String, for categoryID: String, kind: ContentCategoryKind) {
        var dict = customNames(for: kind)
        let cleaned = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.isEmpty {
            dict.removeValue(forKey: categoryID)
        } else {
            dict[categoryID] = cleaned
        }
        if let data = try? JSONEncoder().encode(dict) {
            UserDefaults.standard.set(data, forKey: ContentPreferences.customNamesPrefix + kind.rawValue)
        }
        bump()
    }

    // MARK: - Manual Drag Order

    func customOrder(for kind: ContentCategoryKind) -> [String] {
        _ = revision
        return UserDefaults.standard.stringArray(forKey: ContentPreferences.customOrderPrefix + kind.rawValue) ?? []
    }

    func setCustomOrder(_ ids: [String], for kind: ContentCategoryKind) {
        UserDefaults.standard.set(ids, forKey: ContentPreferences.customOrderPrefix + kind.rawValue)
        UserDefaults.standard.set(ContentCategoryOrder.defaultOrder.rawValue,
                                  forKey: ContentPreferences.categoryOrderPrefix + kind.rawValue)
        bump()
    }

    // MARK: - VOD Hidden Categories (Movies & Series)

    func hiddenVODCategoryIDs(for kind: ContentCategoryKind) -> Set<String> {
        _ = revision
        guard kind != .live else { return [] }
        return Set(UserDefaults.standard.stringArray(forKey: ContentPreferences.vodHiddenPrefix + kind.rawValue) ?? [])
    }

    func setVODCategoryHidden(_ hidden: Bool, id: String, kind: ContentCategoryKind) {
        guard kind != .live else { return }
        var ids = hiddenVODCategoryIDs(for: kind)
        if hidden { ids.insert(id) } else { ids.remove(id) }
        UserDefaults.standard.set(Array(ids).sorted(), forKey: ContentPreferences.vodHiddenPrefix + kind.rawValue)
        bump()
    }

    // MARK: - Applying Order & Naming

    func arranged(_ categories: [XtreamCategory], kind: ContentCategoryKind) -> [XtreamCategory] {
        _ = revision
        let order = categoryOrder(for: kind)
        let names = customNames(for: kind)
        func label(_ cat: XtreamCategory) -> String {
            let c = names[cat.id]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return c.isEmpty ? cat.categoryName : c
        }
        switch order {
        case .ascending:
            return categories.sorted { label($0).localizedCaseInsensitiveCompare(label($1)) == .orderedAscending }
        case .descending:
            return categories.sorted { label($0).localizedCaseInsensitiveCompare(label($1)) == .orderedDescending }
        case .defaultOrder:
            let manual = customOrder(for: kind)
            guard !manual.isEmpty else { return categories }
            let rank = Dictionary(manual.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { first, _ in first })
            return categories.enumerated().sorted { lhs, rhs in
                let r0 = rank[lhs.element.id] ?? (manual.count + lhs.offset)
                let r1 = rank[rhs.element.id] ?? (manual.count + rhs.offset)
                return r0 < r1
            }.map(\.element)
        }
    }
}
