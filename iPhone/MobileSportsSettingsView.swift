import SwiftUI

// MARK: - Shared Team Logo Cluster & Floating Search Bar

/// Crisp overlapping horizontal row of selected team logos, displayed right before
/// the disclosure chevron on "Your teams" and "No spoilers by team".
struct MobileFollowedTeamLogoCluster: View {
    let teams: [FollowedTeam]
    var maxVisible: Int = 5
    var badgeSize: CGFloat = 24

    var body: some View {
        let visible = Array(teams.prefix(maxVisible))
        let overflow = max(0, teams.count - visible.count)
        HStack(spacing: 4) {
            HStack(spacing: -5) {
                ForEach(Array(visible.enumerated()), id: \.element.id) { index, team in
                    teamLogo(team)
                        .frame(width: badgeSize, height: badgeSize)
                        .zIndex(Double(visible.count - index))
                }
            }
            if overflow > 0 {
                Text("+\(overflow)")
                    .font(.interDigits(11, .bold))
                    .foregroundStyle(Color.white.opacity(0.68))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.white.opacity(0.08), in: Capsule())
            }
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func teamLogo(_ team: FollowedTeam) -> some View {
        if let league = SportsLeague(rawValue: team.league.lowercased()),
           league.isRacing || team.abbreviation == "TOUR" {
            SportsMark(league: league, size: badgeSize)
        } else {
            TeamBadge(url: team.logo, fallback: team.abbreviation, size: badgeSize, tight: true)
        }
    }
}

/// Floating pill search bar pinned at the bottom of Sports picker screens,
/// styled with Lineup's translucent card surface and hairline border.
struct MobileSettingsFloatingSearchBar: View {
    @Binding var text: String
    let placeholder: String
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .foregroundStyle(Color.white.opacity(0.55))
            TextField(
                "",
                text: $text,
                prompt: Text(placeholder).foregroundStyle(Color.white.opacity(0.45))
            )
            .font(.inter(15, .medium))
            .foregroundStyle(Color.white.opacity(0.95))
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .focused($isFocused)
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.42))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 44)
        .background(.ultraThinMaterial, in: Capsule())
        .background(Color.black.opacity(0.38), in: Capsule())
        .overlay(Capsule().strokeBorder(Color.white.opacity(isFocused ? 0.22 : 0.12), lineWidth: 1))
        .padding(.horizontal, LineupPanelStyle.margin)
        .padding(.top, 8)
        .padding(.bottom, 10)
    }
}

// MARK: - Main Sports Settings Page

struct MobileSportsSettingsPage: View {
    @Environment(SportsLibrary.self) private var library
    @EnvironmentObject private var reminders: GameReminders
    @AppStorage(SportsVisibility.storageKey) private var hiddenSportsRaw = ""
    @AppStorage(SportsCompetitionVisibility.storageKey) private var hiddenCompetitionsRaw = ""
    @AppStorage(SportsSpoilerSettings.hideAllKey) private var noSpoilers = false
    @AppStorage(SportsSpoilerSettings.teamsKey) private var noSpoilerTeamsRaw = ""
    @AppStorage(CollegeFootballRankings.Poll.storageKey) private var collegePoll = CollegeFootballRankings.Poll.ap.rawValue
    @Binding var clearingPreferences: Bool
    @State private var showingResetSetup = false

    private static let cardFill = Color.white.opacity(0.075)
    private static let cardBorder = Color.white.opacity(0.09)

    private var hiddenLeagues: Set<SportsLeague> {
        SportsVisibility.hidden(hiddenSportsRaw)
    }

    private var activeCategoriesCount: Int {
        SportsCategory.allCases.filter { category in
            category.leagues.contains { !hiddenLeagues.contains($0) }
        }.count
    }

    private var activeLeaguesCount: Int {
        let nonSoccer = SportsLeague.allCases.filter { $0 != .soccer && !hiddenLeagues.contains($0) }.count
        if hiddenLeagues.contains(.soccer) {
            return nonSoccer
        }
        let hiddenComps = SportsCompetitionVisibility.hidden(hiddenCompetitionsRaw)
        let activeSoccer = SportsCompetitionCatalog.bundled.competitions.filter { !hiddenComps.contains($0.id) }.count
        return nonSoccer + activeSoccer
    }

    private var spoilerTeams: [FollowedTeam] {
        let keys = SportsSpoilerSettings.teamKeys(from: noSpoilerTeamsRaw)
        guard !keys.isEmpty else { return [] }
        let byKey = Dictionary(uniqueKeysWithValues: library.followedTeams.teams.map { ($0.key.storageKey, $0) })
        let dirByKey = Dictionary(uniqueKeysWithValues: SportsTeamDirectory.bundled.teams.map { ($0.key.storageKey, $0.followedTeam) })
        return keys.sorted().compactMap { byKey[$0] ?? dirByKey[$0] }
    }

    private var preferencesValue: String {
        let count = library.teamPreferences.listed().count
        return count == 0 ? "None" : count.formatted()
    }

    private var followingFooter: String {
        if let profile = library.activeProfile {
            return "We match live games against \(profile.name)’s guide. Follow your teams to spotlight their games in Sports."
        }
        return "We match live games against your provider’s guide. Follow your teams to spotlight their games in Sports."
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                followingGroup
                remindersGroup
                scoresGroup
                liveTVGroup
            }
            .padding(.horizontal, LineupPanelStyle.margin)
            .padding(.top, 8)
            .padding(.bottom, 32)
        }
        .background { MobileSettingsBackdrop() }
        .lineupPresentation()
        .navigationTitle("Sports")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .mobileHideScrollEdges()
        .confirmationDialog(
            "Set up Sports again?",
            isPresented: $showingResetSetup,
            titleVisibility: .visible
        ) {
            Button("Show All Sports & Leagues") {
                hiddenSportsRaw = ""
                hiddenCompetitionsRaw = ""
            }
            if !library.followedTeams.isEmpty {
                Button("Reset Sports, Leagues & Teams", role: .destructive) {
                    hiddenSportsRaw = ""
                    hiddenCompetitionsRaw = ""
                    for team in library.followedTeams.teams {
                        library.unfollow(team.key)
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Restore every sport and league to your guide, or clear your followed teams too.")
        }
    }

    // MARK: - Sections

    private var followingGroup: some View {
        let sportsValue = activeCategoriesCount == SportsCategory.allCases.count
            ? "All"
            : "\(activeCategoriesCount) of \(SportsCategory.allCases.count)"

        return settingsGroup("FOLLOWING", footer: followingFooter) {
            NavigationLink {
                MobileSportsCategoriesView()
            } label: {
                cardRow("Sports", symbol: "sportscourt.fill",
                        tint: Color(red: 0.18, green: 0.78, blue: 0.46),
                        value: sportsValue)
            }
            .buttonStyle(.plain)

            cardDivider
            NavigationLink {
                MobileSportsLeaguesView().environment(library)
            } label: {
                cardRow("Leagues", symbol: "trophy.fill",
                        tint: Color(red: 0.42, green: 0.54, blue: 1.0),
                        value: activeLeaguesCount.formatted())
            }
            .buttonStyle(.plain)

            cardDivider
            NavigationLink {
                SportsTeamsSettingsView().environment(library)
            } label: {
                cardRow(title: "Your teams", symbol: "star.fill",
                        tint: Color(red: 1.0, green: 0.76, blue: 0.18),
                        showsChevron: true) {
                    if library.followedTeams.isEmpty {
                        valuePill("None")
                    } else {
                        MobileFollowedTeamLogoCluster(teams: library.followedTeams.teams)
                    }
                }
            }
            .buttonStyle(.plain)

            cardDivider
            Button { showingResetSetup = true } label: {
                cardRow(title: "Set up again", symbol: "arrow.counterclockwise",
                        tint: LineupStyle.highlight,
                        titleColor: LineupStyle.highlight,
                        showsChevron: false) {
                    EmptyView()
                }
            }
            .buttonStyle(.plain)
        }
    }

    private var remindersGroup: some View {
        let footer = reminders.authorizationMessage
            ?? "Automatically notify you before your followed teams play."
        return settingsGroup("REMINDERS", footer: footer) {
            cardToggleRow("When your teams play", symbol: "bell.badge.fill",
                          tint: Color(red: 0.98, green: 0.38, blue: 0.38),
                          isOn: Binding(
                            get: { reminders.remindFollowedTeams },
                            set: { reminders.remindFollowedTeams = $0 }
                          ))

            cardDivider
            Menu {
                ForEach(GameReminders.LeadTime.allCases) { option in
                    Button {
                        reminders.leadMinutes = option.rawValue
                    } label: {
                        if reminders.leadTimeOption == option {
                            Label(option.title, systemImage: "checkmark")
                        } else {
                            Text(option.title)
                        }
                    }
                }
            } label: {
                cardRow(title: "When to remind", symbol: "clock.fill",
                        tint: Color(red: 0.36, green: 0.64, blue: 1.0),
                        showsChevron: false) {
                    HStack(spacing: 5) {
                        Text(reminders.leadTimeOption.title)
                            .font(.inter(12.5, .semibold))
                            .foregroundStyle(Color.white.opacity(0.68))
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 10, weight: .bold, design: .rounded))
                            .foregroundStyle(Color.white.opacity(0.42))
                    }
                    .padding(.horizontal, 9).padding(.vertical, 4)
                    .background(Color.white.opacity(0.07), in: Capsule())
                }
            }
            .buttonStyle(.plain)
        }
    }

    private var scoresGroup: some View {
        let count = SportsSpoilerSettings.teamKeys(from: noSpoilerTeamsRaw).count
        return settingsGroup(
            "SCORES",
            footer: "In Lineup, scores are live; “No spoilers” hides them while games are on or finished so you can watch without seeing the result."
        ) {
            cardToggleRow("No spoilers", symbol: "eye.slash.fill",
                          tint: Color(red: 0.68, green: 0.46, blue: 0.98),
                          isOn: $noSpoilers)

            cardDivider
            NavigationLink {
                MobileNoSpoilersByTeamView().environment(library)
            } label: {
                cardRow(title: "No spoilers by team", symbol: "shield.lefthalf.filled",
                        tint: Color(red: 0.22, green: 0.78, blue: 0.68),
                        showsChevron: true) {
                    if !spoilerTeams.isEmpty {
                        MobileFollowedTeamLogoCluster(teams: spoilerTeams, maxVisible: 4, badgeSize: 22)
                    } else {
                        valuePill(count.formatted())
                    }
                }
            }
            .buttonStyle(.plain)
        }
    }

    private var liveTVGroup: some View {
        settingsGroup(
            "LIVE TV & GUIDE",
            footer: "Choose preferred team channels, pick your college rankings poll, or keep duplicate channels across custom groups."
        ) {
            NavigationLink {
                MobilePreferredChannelsView(clearingPreferences: $clearingPreferences)
                    .environment(library)
            } label: {
                cardRow("Preferred Channels", symbol: "star.square.on.square.fill",
                        tint: Color(red: 0.36, green: 0.64, blue: 1.0),
                        value: preferencesValue)
            }
            .buttonStyle(.plain)

            cardDivider
            NavigationLink {
                MobileCollegePollView { library.refreshSchedule() }
            } label: {
                cardRow("College Top 25", symbol: "list.number",
                        tint: Color(red: 0.98, green: 0.52, blue: 0.22),
                        value: (CollegeFootballRankings.Poll(rawValue: collegePoll) ?? .ap).title)
            }
            .buttonStyle(.plain)

            cardDivider
            cardToggleRow("Show Duplicate Channels", symbol: "square.on.square",
                          tint: Color(red: 0.48, green: 0.62, blue: 0.98),
                          isOn: Binding(get: { library.showsDuplicateChannels },
                                        set: { library.showsDuplicateChannels = $0 }))
        }
    }

    // MARK: - Lineup Settings Card Primitives

    private func settingsGroup<Content: View>(_ title: String, footer: String? = nil,
                                              @ViewBuilder content: () -> Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        return VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.inter(11.5, .heavy)).tracking(0.75)
                .foregroundStyle(Color.white.opacity(0.62))
                .padding(.horizontal, 4)

            VStack(spacing: 0) { content() }
                .background(Self.cardFill, in: shape)
                .overlay(shape.strokeBorder(Self.cardBorder, lineWidth: 1))
                .clipShape(shape)

            if let footer {
                Text(footer)
                    .font(.inter(12, .medium))
                    .foregroundStyle(Color.white.opacity(0.46))
                    .padding(.horizontal, 6)
            }
        }
    }

    private var cardDivider: some View {
        Rectangle()
            .fill(Color.white.opacity(0.065))
            .frame(height: 1)
            .padding(.leading, 56)
    }

    private func valuePill(_ text: String) -> some View {
        Text(text)
            .font(.inter(12.5, .semibold))
            .foregroundStyle(Color.white.opacity(0.62))
            .lineLimit(1)
            .padding(.horizontal, 9).padding(.vertical, 4)
            .background(Color.white.opacity(0.07), in: Capsule())
    }

    private func cardRow(_ title: String, symbol: String, tint: Color,
                         value: String? = nil) -> some View {
        cardRow(title: title, symbol: symbol, tint: tint, showsChevron: true) {
            if let value, !value.isEmpty {
                valuePill(value)
            }
        }
    }

    private func cardRow<Trailing: View>(title: String, symbol: String, tint: Color,
                                         titleColor: Color = Color.white.opacity(0.94),
                                         showsChevron: Bool = true,
                                         @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                .foregroundStyle(tint)
                .frame(width: 32, height: 32)
                .background(tint.opacity(0.16), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .accessibilityHidden(true)
            Text(title)
                .font(.inter(15, .semibold))
                .foregroundStyle(titleColor)
                .lineLimit(1)
            Spacer(minLength: 8)
            trailing()
            if showsChevron {
                Image(systemName: "chevron.right")
                    .font(.system(size: 11.5, weight: .bold, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.28))
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 13).padding(.vertical, 11)
        .contentShape(Rectangle())
    }

    private func cardToggleRow(_ title: String, symbol: String, tint: Color,
                               isOn: Binding<Bool>) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                .foregroundStyle(tint)
                .frame(width: 32, height: 32)
                .background(tint.opacity(0.16), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .accessibilityHidden(true)
            Toggle(isOn: isOn) {
                Text(title)
                    .font(.inter(15, .semibold))
                    .foregroundStyle(Color.white.opacity(0.94))
                    .lineLimit(1)
            }
            .tint(LineupStyle.highlight)
        }
        .padding(.horizontal, 13).padding(.vertical, 9)
        .contentShape(Rectangle())
    }
}

// MARK: - Sports Categories Picker ("Following > Sports")

struct MobileSportsCategoriesView: View {
    @AppStorage(SportsVisibility.storageKey) private var hiddenRaw = ""

    private static let cardFill = Color.white.opacity(0.075)
    private static let cardBorder = Color.white.opacity(0.09)

    var body: some View {
        let hidden = SportsVisibility.hidden(hiddenRaw)
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        let visibleCount = SportsCategory.allCases.filter { cat in
            cat.leagues.contains { !hidden.contains($0) }
        }.count

        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                VStack(spacing: 0) {
                    ForEach(Array(SportsCategory.allCases.enumerated()), id: \.element.id) { index, category in
                        let isShown = category.leagues.contains { !hidden.contains($0) }
                        let isLastShown = isShown && visibleCount <= 1
                        Button {
                            guard !isLastShown else { return }
                            hiddenRaw = SportsVisibility.setting(category.leagues, hidden: isShown, in: hiddenRaw)
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: category.symbol)
                                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                                    .foregroundStyle(isShown ? LineupStyle.highlight : Color.white.opacity(0.45))
                                    .frame(width: 30, height: 30)
                                    .background(
                                        (isShown ? LineupStyle.highlight : Color.white).opacity(0.12),
                                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    )
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(category.title)
                                        .font(.inter(15, .semibold))
                                        .foregroundStyle(Color.white.opacity(0.94))
                                    Text(category.leagues.map(MobileLeagueMenu.title).joined(separator: " · "))
                                        .font(.inter(12, .medium))
                                        .foregroundStyle(Color.white.opacity(0.48))
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 8)
                                if isShown {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 14, weight: .bold, design: .rounded))
                                        .foregroundStyle(LineupStyle.highlight)
                                }
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 12)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .opacity(isLastShown ? 0.6 : 1)

                        if index < SportsCategory.allCases.count - 1 {
                            Rectangle()
                                .fill(Color.white.opacity(0.065))
                                .frame(height: 1)
                                .padding(.leading, 56)
                        }
                    }
                }
                .background(Self.cardFill, in: shape)
                .overlay(shape.strokeBorder(Self.cardBorder, lineWidth: 1))
                .clipShape(shape)

                Text("Sports you turn off are left out of the Sports tab, its list of leagues, and live scores. Teams you follow in them stay followed.")
                    .font(.inter(12, .medium))
                    .foregroundStyle(Color.white.opacity(0.46))
                    .padding(.horizontal, 6)
            }
            .padding(.horizontal, LineupPanelStyle.margin)
            .padding(.top, 12)
            .padding(.bottom, 32)
        }
        .background { MobileSettingsBackdrop() }
        .lineupPresentation()
        .navigationTitle("Sports")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .mobileHideScrollEdges()
    }
}

// MARK: - Leagues Picker ("Following > Leagues")

struct MobileSportsLeaguesView: View {
    @Environment(SportsLibrary.self) private var library
    @AppStorage(SportsVisibility.storageKey) private var hiddenLeaguesRaw = ""
    @AppStorage(SportsCompetitionVisibility.storageKey) private var hiddenCompetitionsRaw = ""
    @State private var query = ""
    @State private var expandedGroups: Set<String> = []

    private static let cardFill = Color.white.opacity(0.075)
    private static let cardBorder = Color.white.opacity(0.09)

    private struct LeagueItem: Identifiable {
        let id: String
        let title: String
        let region: String
        let league: SportsLeague
        let competition: SportsCompetition?
        let flag: String?
    }

    private struct LeagueGroup: Identifiable {
        let id: String
        let title: String
        let flag: String?
        let symbol: String?
        let items: [LeagueItem]
    }

    private enum SportRow: Identifiable {
        case group(LeagueGroup)
        case item(LeagueItem)

        var id: String {
            switch self {
            case .group(let group): "group:\(group.id)"
            case .item(let item): "item:\(item.id)"
            }
        }
    }

    private struct SportSection: Identifiable {
        let category: SportsCategory
        let rows: [SportRow]
        var id: String { category.id }
    }

    private var hiddenLeagues: Set<SportsLeague> {
        SportsVisibility.hidden(hiddenLeaguesRaw)
    }

    private var hiddenCompetitions: Set<String> {
        SportsCompetitionVisibility.hidden(hiddenCompetitionsRaw)
    }

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var sections: [SportSection] {
        let comps = Dictionary(uniqueKeysWithValues: SportsCompetitionCatalog.bundled.competitions.map { ($0.id, $0) })
        func soccerItem(_ id: String, region: String, flag: String? = nil) -> LeagueItem? {
            guard let comp = comps[id] else { return nil }
            return LeagueItem(id: "soccer.\(comp.id)", title: comp.name, region: region,
                              league: .soccer, competition: comp, flag: flag)
        }

        let soccerRows: [SportRow] = [
            soccerItem("usa.1", region: "United States", flag: "🇺🇸").map { .item($0) },
            .group(LeagueGroup(
                id: "soccer.england", title: "England", flag: "🏴󠁧󠁢󠁥󠁮󠁧󠁿", symbol: nil,
                items: [
                    soccerItem("eng.1", region: "England", flag: "🏴󠁧󠁢󠁥󠁮󠁧󠁿"),
                    soccerItem("eng.fa", region: "England", flag: "🏴󠁧󠁢󠁥󠁮󠁧󠁿"),
                    soccerItem("eng.league_cup", region: "England", flag: "🏴󠁧󠁢󠁥󠁮󠁧󠁿")
                ].compactMap { $0 }
            )),
            .group(LeagueGroup(
                id: "soccer.spain", title: "Spain", flag: "🇪🇸", symbol: nil,
                items: [
                    soccerItem("esp.1", region: "Spain", flag: "🇪🇸"),
                    soccerItem("esp.copa_del_rey", region: "Spain", flag: "🇪🇸"),
                    soccerItem("esp.super_cup", region: "Spain", flag: "🇪🇸")
                ].compactMap { $0 }
            )),
            soccerItem("ita.1", region: "Italy", flag: "🇮🇹").map { .item($0) },
            soccerItem("ger.1", region: "Germany", flag: "🇩🇪").map { .item($0) },
            soccerItem("fra.1", region: "France", flag: "🇫🇷").map { .item($0) },
            soccerItem("usa.nwsl", region: "United States", flag: "🇺🇸").map { .item($0) },
            .group(LeagueGroup(
                id: "soccer.clubs", title: "Club competitions", flag: nil, symbol: "trophy.fill",
                items: [
                    soccerItem("uefa.champions", region: "Europe"),
                    soccerItem("uefa.europa", region: "Europe"),
                    soccerItem("uefa.europa.conf", region: "Europe")
                ].compactMap { $0 }
            )),
            .group(LeagueGroup(
                id: "soccer.national", title: "National teams", flag: nil, symbol: "globe",
                items: [
                    soccerItem("fifa.world", region: "International"),
                    soccerItem("fifa.wwc", region: "International"),
                    soccerItem("uefa.euro", region: "Europe"),
                    soccerItem("conmebol.america", region: "South America"),
                    soccerItem("concacaf.gold", region: "North America"),
                    soccerItem("caf.nations", region: "Africa"),
                    soccerItem("afc.asian.cup", region: "Asia"),
                    soccerItem("uefa.nations", region: "Europe")
                ].compactMap { $0 }
            ))
        ].compactMap { $0 }

        let basketballRows: [SportRow] = [
            .group(LeagueGroup(
                id: "basketball.us", title: "United States", flag: "🇺🇸", symbol: nil,
                items: [
                    LeagueItem(id: "nba", title: "NBA", region: "United States", league: .nba, competition: nil, flag: "🇺🇸"),
                    LeagueItem(id: "ncaab", title: "NCAA Division I Basketball", region: "United States", league: .ncaab, competition: nil, flag: "🇺🇸")
                ]
            ))
        ]

        let motorsportRows: [SportRow] = [
            .item(LeagueItem(id: "f1", title: "Formula 1", region: "International", league: .f1, competition: nil, flag: nil)),
            .item(LeagueItem(id: "nascar", title: "NASCAR Cup Series", region: "United States", league: .nascar, competition: nil, flag: "🇺🇸"))
        ]

        let footballRows: [SportRow] = [
            .group(LeagueGroup(
                id: "football.us", title: "United States", flag: "🇺🇸", symbol: nil,
                items: [
                    LeagueItem(id: "nfl", title: "NFL", region: "United States", league: .nfl, competition: nil, flag: "🇺🇸"),
                    LeagueItem(id: "ncaaf", title: "NCAA Division I Football", region: "United States", league: .ncaaf, competition: nil, flag: "🇺🇸")
                ]
            ))
        ]

        let hockeyRows: [SportRow] = [
            .item(LeagueItem(id: "nhl", title: "NHL", region: "United States & Canada", league: .nhl, competition: nil, flag: "🇺🇸"))
        ]

        let baseballRows: [SportRow] = [
            .item(LeagueItem(id: "mlb", title: "MLB", region: "United States & Canada", league: .mlb, competition: nil, flag: "🇺🇸"))
        ]

        let mmaRows: [SportRow] = [
            .item(LeagueItem(id: "ufc", title: "UFC", region: "International", league: .ufc, competition: nil, flag: nil))
        ]

        let tennisRows: [SportRow] = [
            .item(LeagueItem(id: "atp", title: "ATP Tour", region: "Men’s Tennis", league: .atp, competition: nil, flag: nil)),
            .item(LeagueItem(id: "wta", title: "WTA Tour", region: "Women’s Tennis", league: .wta, competition: nil, flag: nil))
        ]

        let all: [SportSection] = [
            SportSection(category: .soccer, rows: soccerRows),
            SportSection(category: .basketball, rows: basketballRows),
            SportSection(category: .motorsport, rows: motorsportRows),
            SportSection(category: .football, rows: footballRows),
            SportSection(category: .hockey, rows: hockeyRows),
            SportSection(category: .baseball, rows: baseballRows),
            SportSection(category: .mma, rows: mmaRows),
            SportSection(category: .tennis, rows: tennisRows)
        ]

        guard !trimmedQuery.isEmpty else { return all }
        return all.compactMap { section in
            let matching: [SportRow] = section.rows.flatMap { row -> [SportRow] in
                switch row {
                case .item(let item):
                    return matches(item, category: section.category) ? [.item(item)] : []
                case .group(let group):
                    let matchedChildren = group.items.filter { matches($0, category: section.category) }
                    return matchedChildren.map { .item($0) }
                }
            }
            return matching.isEmpty ? nil : SportSection(category: section.category, rows: matching)
        }
    }

    private func matches(_ item: LeagueItem, category: SportsCategory) -> Bool {
        let haystack = "\(item.title) \(item.region) \(category.title) \(item.league.shortName) \(item.league.fullName)"
        return haystack.localizedStandardContains(trimmedQuery)
    }

    private func isSelected(_ item: LeagueItem) -> Bool {
        if let comp = item.competition {
            return !hiddenLeagues.contains(.soccer) && !hiddenCompetitions.contains(comp.id)
        }
        return !hiddenLeagues.contains(item.league)
    }

    private func toggle(_ item: LeagueItem) {
        if let comp = item.competition {
            if hiddenLeagues.contains(.soccer) {
                hiddenLeaguesRaw = SportsVisibility.setting(.soccer, hidden: false, in: hiddenLeaguesRaw)
                hiddenCompetitionsRaw = SportsCompetitionVisibility.setting(comp.id, hidden: false, in: hiddenCompetitionsRaw)
            } else {
                let currentlyHidden = hiddenCompetitions.contains(comp.id)
                hiddenCompetitionsRaw = SportsCompetitionVisibility.setting(comp.id, hidden: !currentlyHidden, in: hiddenCompetitionsRaw)
            }
        } else {
            let currentlyHidden = hiddenLeagues.contains(item.league)
            hiddenLeaguesRaw = SportsVisibility.setting(item.league, hidden: !currentlyHidden, in: hiddenLeaguesRaw)
        }
    }

    private func isInGuide(_ item: LeagueItem) -> Bool {
        let games = library.gamesByLeague[item.league] ?? []
        if let comp = item.competition {
            return games.contains { $0.competition?.id == comp.id }
        }
        return !games.isEmpty
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) {
                if sections.isEmpty {
                    Text("No matching competitions.")
                        .font(.inter(15, .medium))
                        .foregroundStyle(Color.white.opacity(0.55))
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.top, 40)
                } else {
                    ForEach(sections) { section in
                        sportCard(section)
                    }
                }
            }
            .padding(.horizontal, LineupPanelStyle.margin)
            .padding(.top, 10)
            .padding(.bottom, 24)
        }
        .safeAreaInset(edge: .bottom) {
            MobileSettingsFloatingSearchBar(text: $query, placeholder: "Search competitions")
        }
        .background { MobileSettingsBackdrop() }
        .lineupPresentation()
        .navigationTitle("Leagues")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .mobileHideScrollEdges()
    }

    private func sportCard(_ section: SportSection) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        return VStack(alignment: .leading, spacing: 8) {
            Text(section.category.title.uppercased())
                .font(.inter(11.5, .heavy)).tracking(0.75)
                .foregroundStyle(Color.white.opacity(0.62))
                .padding(.horizontal, 4)

            VStack(spacing: 0) {
                ForEach(Array(section.rows.enumerated()), id: \.element.id) { index, row in
                    switch row {
                    case .group(let group):
                        groupView(group)
                    case .item(let item):
                        leagueRow(item, indented: false)
                    }
                    if index < section.rows.count - 1 {
                        rowDivider
                    }
                }
            }
            .background(Self.cardFill, in: shape)
            .overlay(shape.strokeBorder(Self.cardBorder, lineWidth: 1))
            .clipShape(shape)
        }
    }

    @ViewBuilder
    private func groupView(_ group: LeagueGroup) -> some View {
        let isExpanded = expandedGroups.contains(group.id)
        let selectedCount = group.items.filter(isSelected).count

        Button {
            withAnimation(.easeInOut(duration: 0.2)) {
                if !expandedGroups.insert(group.id).inserted {
                    expandedGroups.remove(group.id)
                }
            }
        } label: {
            HStack(spacing: 12) {
                groupLeadingIcon(group)
                    .frame(width: 28, height: 28)
                Text(group.title)
                    .font(.inter(15.5, .semibold))
                    .foregroundStyle(Color.white.opacity(0.94))
                Spacer(minLength: 8)
                if selectedCount > 0 {
                    Text(selectedCount.formatted())
                        .font(.interDigits(13.5, .semibold))
                        .foregroundStyle(Color.white.opacity(0.54))
                }
                Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.36))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)

        if isExpanded {
            ForEach(group.items) { child in
                rowDivider
                leagueRow(child, indented: true)
            }
        }
    }

    @ViewBuilder
    private func groupLeadingIcon(_ group: LeagueGroup) -> some View {
        if let flag = group.flag {
            Text(flag)
                .font(.system(size: 20))
        } else if let symbol = group.symbol {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold, design: .rounded))
                .foregroundStyle(Color.white.opacity(0.82))
                .frame(width: 28, height: 28)
                .background(Color.white.opacity(0.08), in: Circle())
        }
    }

    private func leagueRow(_ item: LeagueItem, indented: Bool) -> some View {
        let selected = isSelected(item)
        let inGuide = isInGuide(item)

        return Button {
            toggle(item)
        } label: {
            HStack(spacing: 12) {
                leagueMark(item)
                    .frame(width: 28, height: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title)
                        .font(.inter(15, .semibold))
                        .foregroundStyle(Color.white.opacity(0.94))
                        .lineLimit(1)
                    Text(item.region)
                        .font(.inter(12, .medium))
                        .foregroundStyle(Color.white.opacity(0.50))
                        .lineLimit(1)
                    if inGuide {
                        HStack(spacing: 4) {
                            Image(systemName: "tv")
                                .font(.system(size: 10, weight: .semibold))
                            Text("In your guide")
                                .font(.inter(11.5, .medium))
                        }
                        .foregroundStyle(Color.white.opacity(0.46))
                        .padding(.top, 1)
                    }
                }
                Spacer(minLength: 8)
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                        .foregroundStyle(LineupStyle.highlight)
                }
            }
            .padding(.leading, indented ? 28 : 14)
            .padding(.trailing, 14)
            .padding(.vertical, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder
    private func leagueMark(_ item: LeagueItem) -> some View {
        if let comp = item.competition {
            SportsMark(league: .soccer, competition: comp, size: 26)
        } else {
            MobileLeagueLogo(league: item.league, size: 26)
        }
    }

    private var rowDivider: some View {
        Rectangle()
            .fill(Color.white.opacity(0.065))
            .frame(height: 1)
            .padding(.leading, 54)
    }
}

// MARK: - No Spoilers By Team Picker ("Scores > No spoilers by team")

struct MobileNoSpoilersByTeamView: View {
    @Environment(SportsLibrary.self) private var library
    @AppStorage(SportsSpoilerSettings.teamsKey) private var teamKeysRaw = ""
    @State private var query = ""

    private static let cardFill = Color.white.opacity(0.075)
    private static let cardBorder = Color.white.opacity(0.09)

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var protectedTeams: [FollowedTeam] {
        let keys = SportsSpoilerSettings.teamKeys(from: teamKeysRaw)
        guard !keys.isEmpty else { return [] }
        let byKey = Dictionary(uniqueKeysWithValues: library.followedTeams.teams.map { ($0.key.storageKey, $0) })
        let dirByKey = Dictionary(uniqueKeysWithValues: SportsTeamDirectory.bundled.teams.map { ($0.key.storageKey, $0.followedTeam) })
        return keys.sorted().compactMap { byKey[$0] ?? dirByKey[$0] }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) {
                if trimmedQuery.isEmpty {
                    if !protectedTeams.isEmpty {
                        teamCard(title: "NO SPOILERS", teams: protectedTeams)
                    }
                    if !library.followedTeams.isEmpty {
                        let unhiddenFollowed = library.followedTeams.teams.filter {
                            !SportsSpoilerSettings.isHidden($0.key, in: teamKeysRaw)
                        }
                        if !unhiddenFollowed.isEmpty {
                            teamCard(title: "YOUR TEAMS", teams: unhiddenFollowed)
                        }
                    } else if protectedTeams.isEmpty {
                        Text("Search for a team below or follow teams first to hide their live scores.")
                            .font(.inter(14, .medium))
                            .foregroundStyle(Color.white.opacity(0.55))
                            .padding(.horizontal, 6)
                            .padding(.top, 12)
                    }
                } else {
                    let results = SportsTeamDirectory.bundled.teams(matching: trimmedQuery).map(\.followedTeam)
                    if results.isEmpty {
                        Text("No matching teams.")
                            .font(.inter(15, .medium))
                            .foregroundStyle(Color.white.opacity(0.55))
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.top, 40)
                    } else {
                        teamCard(title: "TEAMS", teams: results)
                    }
                }
            }
            .padding(.horizontal, LineupPanelStyle.margin)
            .padding(.top, 10)
            .padding(.bottom, 24)
        }
        .safeAreaInset(edge: .bottom) {
            MobileSettingsFloatingSearchBar(text: $query, placeholder: "Search for a team")
        }
        .background { MobileSettingsBackdrop() }
        .lineupPresentation()
        .navigationTitle("No spoilers by team")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .mobileHideScrollEdges()
    }

    private func teamCard(title: String, teams: [FollowedTeam]) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        return VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.inter(11.5, .heavy)).tracking(0.75)
                .foregroundStyle(Color.white.opacity(0.62))
                .padding(.horizontal, 4)

            VStack(spacing: 0) {
                ForEach(Array(teams.enumerated()), id: \.element.id) { index, team in
                    let isProtected = SportsSpoilerSettings.isHidden(team.key, in: teamKeysRaw)
                    Button {
                        teamKeysRaw = SportsSpoilerSettings.toggling(team.key, in: teamKeysRaw)
                    } label: {
                        HStack(spacing: 12) {
                            TeamBadge(url: team.logo, fallback: team.abbreviation, size: 32, tight: true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(team.name)
                                    .font(.inter(15, .semibold))
                                    .foregroundStyle(Color.white.opacity(0.94))
                                    .lineLimit(1)
                                Text(team.league)
                                    .font(.inter(12, .medium))
                                    .foregroundStyle(Color.white.opacity(0.50))
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 8)
                            if isProtected {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 14, weight: .bold, design: .rounded))
                                    .foregroundStyle(LineupStyle.highlight)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if index < teams.count - 1 {
                        Rectangle()
                            .fill(Color.white.opacity(0.065))
                            .frame(height: 1)
                            .padding(.leading, 58)
                    }
                }
            }
            .background(Self.cardFill, in: shape)
            .overlay(shape.strokeBorder(Self.cardBorder, lineWidth: 1))
            .clipShape(shape)
        }
    }
}
