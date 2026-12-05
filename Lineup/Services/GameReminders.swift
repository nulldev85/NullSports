import Foundation
import UserNotifications

@MainActor
final class GameReminders: ObservableObject {
    static let shared = GameReminders()

    enum LeadTime: Int, CaseIterable, Identifiable {
        case atStart = 0
        case fiveMinutes = 5
        case fifteenMinutes = 15
        case thirtyMinutes = 30
        case oneHour = 60

        var id: Int { rawValue }

        var title: String {
            switch self {
            case .atStart: "At start"
            case .fiveMinutes: "5 min before"
            case .fifteenMinutes: "15 min before"
            case .thirtyMinutes: "30 min before"
            case .oneHour: "1 hour before"
            }
        }
    }

    @Published private(set) var manualGameIDs: Set<String> = []
    @Published private(set) var authorizationMessage: String?
    @Published var remindFollowedTeams: Bool = false {
        didSet {
            guard oldValue != remindFollowedTeams else { return }
            defaults.set(remindFollowedTeams, forKey: followedTeamsReminderKey)
            CloudSettingsSync.shared.localSettingsChanged()
            if remindFollowedTeams {
                Task { await requestPermissionAndReschedule() }
            } else {
                Task { await reschedule() }
            }
        }
    }
    @Published var leadMinutes: Int = LeadTime.fifteenMinutes.rawValue {
        didSet {
            guard oldValue != leadMinutes else { return }
            defaults.set(leadMinutes, forKey: leadMinutesKey)
            CloudSettingsSync.shared.localSettingsChanged()
            Task { await reschedule() }
        }
    }

    private let defaults = UserDefaults.standard
    private let oldTeamsKey = "Lineup.followedTeams"
    private let gamesKey = "Lineup.manualGameReminders"
    private let followedTeamsReminderKey = "Lineup.remindFollowedTeams"
    private let leadMinutesKey = "Lineup.reminderLeadMinutes"
    private let notificationPrefix = "lineup.game."
    private var knownGames: [SportsGame] = []
    private var followedTeams = FollowedTeams()

    private init() { restore() }

    func restore() {
        defaults.removeObject(forKey: oldTeamsKey)
        manualGameIDs = []
        if let data = defaults.data(forKey: gamesKey),
           let games = try? JSONDecoder().decode(Set<String>.self, from: data) {
            manualGameIDs = games
        }
        let savedAuto = defaults.bool(forKey: followedTeamsReminderKey)
        if remindFollowedTeams != savedAuto { remindFollowedTeams = savedAuto }
        let savedLead = defaults.object(forKey: leadMinutesKey) as? Int ?? LeadTime.fifteenMinutes.rawValue
        if leadMinutes != savedLead { leadMinutes = savedLead }
        Task {
            await removeUnselectedPendingRequests()
            if !manualGameIDs.isEmpty || remindFollowedTeams { await requestPermissionAndReschedule() }
            else { await reschedule() }
        }
    }

    var leadTimeOption: LeadTime {
        LeadTime(rawValue: leadMinutes) ?? .fifteenMinutes
    }

    func reminds(_ game: SportsGame) -> Bool { manualGameIDs.contains(game.id) }

    func toggleGame(_ game: SportsGame) {
        if !manualGameIDs.insert(game.id).inserted { manualGameIDs.remove(game.id) }
        persist()
        Task { await requestPermissionAndReschedule() }
    }

    func updateGames(_ games: [SportsGame], followedTeams: FollowedTeams? = nil) {
        knownGames = games
        if let followedTeams { self.followedTeams = followedTeams }
        Task { await reschedule() }
    }

    func updateFollowedTeams(_ teams: FollowedTeams) {
        followedTeams = teams
        Task { await reschedule() }
    }

    private func follows(_ game: SportsGame) -> Bool {
        if game.league.isTennis, let tour = game.league.seriesFollow, followedTeams.contains(tour.key) {
            return true
        }
        if let racing = game.racingFollow { return followedTeams.contains(racing.key) }
        return FollowedSlate.follows(SportsLibrary.preferenceGame(game), in: followedTeams)
    }

    private func shouldRemind(_ game: SportsGame) -> Bool {
        manualGameIDs.contains(game.id) || (remindFollowedTeams && follows(game))
    }

    private func persist() {
        defaults.set(try? JSONEncoder().encode(manualGameIDs), forKey: gamesKey)
        CloudSettingsSync.shared.localSettingsChanged()
    }

    private func requestPermissionAndReschedule() async {
        do {
            #if os(tvOS)
            let granted = try await UNUserNotificationCenter.current().requestAuthorization(options: [.badge])
            #else
            let granted = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
            #endif
            authorizationMessage = granted ? nil : "Enable Lineup notifications in device settings to receive reminders."
        } catch {
            authorizationMessage = "Notification permission could not be requested."
        }
        await reschedule()
    }

    private func removeUnselectedPendingRequests() async {
        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests()
        let selected = Set(knownGames.filter(shouldRemind).map { notificationPrefix + $0.id }
                           + manualGameIDs.map { notificationPrefix + $0 })
        let stale = pending.map(\.identifier).filter { $0.hasPrefix(notificationPrefix) && !selected.contains($0) }
        center.removePendingNotificationRequests(withIdentifiers: stale)
    }

    private func reschedule() async {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else { return }
        // Keep previously scheduled alerts until the app has a usable schedule.
        guard !knownGames.isEmpty else { return }
        let now = Date()
        let upcoming = knownGames.filter { game in
            game.isUpcoming && shouldRemind(game)
        }
        let wanted = Set(upcoming.map { notificationPrefix + $0.id })
        let pending = await center.pendingNotificationRequests()
        let stale = pending.map(\.identifier).filter { $0.hasPrefix(notificationPrefix) && !wanted.contains($0) }
        center.removePendingNotificationRequests(withIdentifiers: stale)
        let leadSeconds = TimeInterval(max(0, leadMinutes) * 60)
        for game in upcoming {
            let fireDate = game.start.addingTimeInterval(-leadSeconds)
            guard fireDate > now else { continue }
            let content = UNMutableNotificationContent()
            #if os(tvOS)
            content.badge = 1
            #else
            content.title = game.matchupLine
            content.body = "Starts at \(game.start.formatted(date: .omitted, time: .shortened)) in Lineup."
            content.sound = .default
            content.userInfo = ["gameID": game.id]
            #endif
            let trigger = UNCalendarNotificationTrigger(dateMatching: Calendar.current.dateComponents(
                [.year, .month, .day, .hour, .minute], from: fireDate), repeats: false)
            try? await center.add(UNNotificationRequest(identifier: notificationPrefix + game.id,
                content: content, trigger: trigger))
        }
    }
}
