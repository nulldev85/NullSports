import SwiftUI

/// Settings and game menus share SportsLibrary's provider-scoped follows.
/// This directory is independent of today's schedule and network state.
struct SportsTeamsSettingsView: View {
    @Environment(SportsLibrary.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var selectedLeague: SportsLeague? = .nfl
    @State private var soccerCompetition: String?
    #if !os(tvOS)
    @State private var teamPage: MobileTeamPageTarget?
    #endif
    private let directory = SportsTeamDirectory.bundled

    var body: some View {
        #if os(tvOS)
        television
        #else
        phone
        #endif
    }

    private var savingNote: String {
        library.activeProfile.map { "Saved for \($0.name). Your teams appear in Sports when they play." }
            ?? "Add an IPTV provider in Settings to save your teams."
    }

    #if os(tvOS)
    private var visibleTeams: [FollowedTeam] {
        if let selectedLeague {
            if let series = selectedLeague.seriesFollow {
                return query.isEmpty || series.name.localizedStandardContains(query) ? [series] : []
            }
            return directory.teams(in: selectedLeague, matching: query)
                .filter { selectedLeague != .soccer || soccerCompetition == nil || ($0.competitions ?? []).contains(soccerCompetition!) }
                .map(\.followedTeam)
        }
        return library.followedTeams.teams.filter {
            query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || ($0.name + " " + $0.abbreviation + " " + $0.league).localizedStandardContains(query)
        }
    }

    private var television: some View {
        VStack(alignment: .leading, spacing: 30) {
            HStack(alignment: .top, spacing: 30) {
                PageTitle(eyebrow: "Settings", title: "My Teams",
                          detail: "Choose a league and follow your teams, even when they aren’t playing.")
                Spacer(minLength: 20)
                Button("Done") { dismiss() }.lineupButtonStyle()
            }
            Text(savingNote).font(.inter(19)).foregroundStyle(LineupStyle.secondary)
            HStack(alignment: .top, spacing: 36) {
                ScrollView {
                    VStack(spacing: 12) {
                        leagueChoice(nil)
                        ForEach(SportsTeamDirectory.leagues + [.f1, .nascar]) { league in leagueChoice(league) }
                    }
                }
                .padding(18)
                .background(LineupPanelStyle.fill, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .frame(width: 300)
                .focusSection()
                VStack(alignment: .leading, spacing: 24) {
                    HStack {
                        Text(selectedLeague.map(SportsTeamDirectory.title) ?? "Following").font(.inter(30, .bold))
                        Spacer()
                        Text(selectedLeague?.isRacing == true ? "Follow the series" : "\(visibleTeams.count) \(visibleTeams.count == 1 ? "team" : "teams")")
                            .font(.inter(19)).foregroundStyle(LineupStyle.secondary)
                    }
                    if selectedLeague == .soccer { SoccerCompetitionFilter(selected: $soccerCompetition) }
                    TextField("Search teams", text: $query)
                        .font(.inter(22)).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .padding(18)
                        .background(LineupPanelStyle.well, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .accessibilityIdentifier("lineup.teams.search")
                    if visibleTeams.isEmpty {
                        LineupUnavailableView(query.isEmpty ? "No teams followed yet" : "No matching teams",
                            systemImage: "star",
                            description: Text(query.isEmpty ? "Choose a league to add your teams." : "Try another team name or abbreviation."))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ScrollView {
                            LazyVGrid(columns: [GridItem(.flexible(), spacing: 20), GridItem(.flexible(), spacing: 20)], spacing: 20) {
                                ForEach(visibleTeams) { team in SportsTeamFollowButton(team: team, showsLeague: selectedLeague == nil) }
                            }
                            .padding(10)
                        }
                    }
                }
                .focusSection()
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .padding(.horizontal, 80).padding(.vertical, 48)
        .foregroundStyle(LineupStyle.text)
        .background(LineupStyle.background.ignoresSafeArea())
        .onExitCommand { dismiss() }
    }

    private func choose(_ league: SportsLeague?) {
        guard league != selectedLeague else { return }
        selectedLeague = league
        query = ""
        soccerCompetition = nil
    }

    private func leagueChoice(_ league: SportsLeague?) -> some View {
        let chosen = league == selectedLeague
        let count = league.map { value in library.followedTeams.teams.filter { $0.league == value.rawValue.uppercased() }.count }
            ?? library.followedTeams.count
        // The league the remote is on is the one shown, as in the system's
        // own sidebars. Chosen only by Select, the outline stayed on the
        // last league chosen while the remote went on down the list, with
        // nothing but a faint lift to say where it was.
        return TVSelectable(scale: 1.02, fillRadius: 14, action: {
            choose(league)
        }, onFocusChange: { focused in
            if focused { choose(league) }
        }, requestInitialFocus: league == .nfl) {
            HStack(spacing: 14) {
                if let league { SportsTeamLeagueLogo(league: league, size: 42) }
                else { LineupIconTile(symbol: "star.fill", size: 42) }
                Text(league.map(SportsTeamDirectory.title) ?? "Following").font(.inter(21, .semibold)).lineLimit(2)
                Spacer(minLength: 0)
                if count > 0 { Text(count.formatted()).font(.inter(18, .bold)).foregroundStyle(LineupStyle.highlight) }
            }
            .padding(14).frame(maxWidth: .infinity, minHeight: 80)
            .background(chosen ? LineupPanelStyle.well : .clear, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(chosen ? LineupStyle.highlight : .clear, lineWidth: 2)
            }
        }
        .accessibilityAddTraits(chosen ? [.isSelected, .isButton] : [.isButton])
    }
    #else
    private static let cardFill = Color.white.opacity(0.075)
    private static let cardBorder = Color.white.opacity(0.09)

    private static let nationalCompetitionIDs: Set<String> = [
        "fifa.world", "fifa.wwc", "uefa.euro", "conmebol.america",
        "concacaf.gold", "caf.nations", "afc.asian.cup", "uefa.nations"
    ]

    private static let featuredSoccerCompetitionIDs: [String] = [
        "eng.1", "ger.1", "esp.1", "fra.1", "ita.1",
        "uefa.champions", "uefa.europa", "uefa.europa.conf",
        "eng.fa", "usa.1", "usa.nwsl"
    ]

    private enum BrowseDestination: Identifiable {
        case league(SportsLeague)
        case soccerCompetition(SportsCompetition)
        case allCompetitions
        case nationalTeams

        var id: String {
            switch self {
            case .league(let league): "league.\(league.rawValue)"
            case .soccerCompetition(let comp): "comp.\(comp.id)"
            case .allCompetitions: "allCompetitions"
            case .nationalTeams: "nationalTeams"
            }
        }
    }

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var nationalTeams: [SportsTeamDirectory.Team] {
        directory.teams.filter { team in
            team.league == .soccer && !(Set(team.competitions ?? []).isDisjoint(with: Self.nationalCompetitionIDs))
        }
    }

    private var suggestedTeams: [FollowedTeam] {
        var picks: [FollowedTeam] = []
        let preferredNames = ["United States", "USMNT"]
        if let usa = nationalTeams.first(where: { team in
            preferredNames.contains { team.name.localizedCaseInsensitiveContains($0) }
        }), !library.isFollowing(usa.key) {
            picks.append(usa.followedTeam)
        }
        return picks
    }

    private var browseEntries: [BrowseDestination] {
        let compsByID = Dictionary(SportsCompetitionCatalog.bundled.competitions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var entries: [BrowseDestination] = []
        for id in Self.featuredSoccerCompetitionIDs {
            if let comp = compsByID[id] {
                entries.append(.soccerCompetition(comp))
            }
        }
        for league in [SportsLeague.nfl, .nba, .nhl, .mlb, .ncaaf, .ncaab] {
            entries.append(.league(league))
        }
        entries.append(.allCompetitions)
        entries.append(.nationalTeams)
        return entries
    }

    private func followedCount(for destination: BrowseDestination) -> Int {
        switch destination {
        case .league(let league):
            return library.followedTeams.teams.filter { $0.league == league.rawValue.uppercased() }.count
        case .soccerCompetition(let comp):
            return library.followedTeams.teams.filter { followed in
                guard followed.league == "SOCCER",
                      let entry = SportsTeamDirectory.soccerByIdentity[followed.team] else { return false }
                return (entry.competitions ?? []).contains(comp.id)
            }.count
        case .allCompetitions, .nationalTeams:
            return 0
        }
    }

    private var phone: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) {
                if trimmedQuery.isEmpty {
                    if !library.followedTeams.isEmpty {
                        teamsCard("YOUR TEAMS", teams: library.followedTeams.teams, isSuggested: false)
                    }
                    if !suggestedTeams.isEmpty {
                        teamsCard("SUGGESTED", teams: suggestedTeams, isSuggested: true)
                    }
                    browseCard
                    seriesCard
                } else {
                    let results = directory.teams(matching: trimmedQuery).map(\.followedTeam)
                    let series = [SportsLeague.atp, .wta, .f1, .nascar].compactMap(\.seriesFollow).filter {
                        $0.name.localizedStandardContains(trimmedQuery) || $0.league.localizedStandardContains(trimmedQuery)
                    }
                    let combined = results + series
                    if combined.isEmpty {
                        Text("No matching teams. Try a name or abbreviation.")
                            .font(.inter(15, .medium))
                            .foregroundStyle(Color.white.opacity(0.55))
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.top, 40)
                    } else {
                        teamsCard("TEAMS", teams: combined, isSuggested: false)
                    }
                }
            }
            .padding(.horizontal, LineupPanelStyle.margin)
            .padding(.top, 10)
            .padding(.bottom, 24)
        }
        .safeAreaInset(edge: .bottom) {
            MobileSettingsFloatingSearchBar(text: $query, placeholder: "Search for a team or national team")
        }
        .background { MobileSettingsBackdrop() }
        .lineupPresentation()
        .navigationTitle("Your teams")
        .navigationBarTitleDisplayMode(.inline)
        .lineupFullScreenCover(item: $teamPage) { MobileTeamPage(target: $0) }
    }

    private func teamsCard(_ title: String, teams: [FollowedTeam], isSuggested: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        return VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.inter(11.5, .heavy)).tracking(0.75)
                .foregroundStyle(Color.white.opacity(0.62))
                .padding(.horizontal, 4)

            VStack(spacing: 0) {
                ForEach(Array(teams.enumerated()), id: \.element.id) { index, team in
                    phoneRow(team, isSuggested: isSuggested)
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

    private var browseCard: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        let entries = browseEntries
        return VStack(alignment: .leading, spacing: 8) {
            Text("BROWSE")
                .font(.inter(11.5, .heavy)).tracking(0.75)
                .foregroundStyle(Color.white.opacity(0.62))
                .padding(.horizontal, 4)

            VStack(spacing: 0) {
                ForEach(Array(entries.enumerated()), id: \.element.id) { index, destination in
                    browseRow(destination)
                    if index < entries.count - 1 {
                        Rectangle()
                            .fill(Color.white.opacity(0.065))
                            .frame(height: 1)
                            .padding(.leading, 54)
                    }
                }
            }
            .background(Self.cardFill, in: shape)
            .overlay(shape.strokeBorder(Self.cardBorder, lineWidth: 1))
            .clipShape(shape)

            Text(savingNote)
                .font(.inter(12, .medium))
                .foregroundStyle(Color.white.opacity(0.46))
                .padding(.horizontal, 6)
        }
    }

    private var seriesCard: some View {
        let toursAndRacing = [SportsLeague.f1, .nascar, .atp, .wta].compactMap(\.seriesFollow)
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        return VStack(alignment: .leading, spacing: 8) {
            Text("TOURS & SERIES")
                .font(.inter(11.5, .heavy)).tracking(0.75)
                .foregroundStyle(Color.white.opacity(0.62))
                .padding(.horizontal, 4)

            VStack(spacing: 0) {
                ForEach(Array(toursAndRacing.enumerated()), id: \.element.id) { index, series in
                    SportsTeamFollowButton(team: series, showsLeague: true)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                    if index < toursAndRacing.count - 1 {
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

    @ViewBuilder
    private func browseRow(_ destination: BrowseDestination) -> some View {
        let count = followedCount(for: destination)
        NavigationLink {
            switch destination {
            case .league(let league):
                SportsLeagueTeamsView(league: league)
            case .soccerCompetition(let comp):
                SportsLeagueTeamsView(league: .soccer, initialCompetition: comp)
            case .allCompetitions:
                SportsAllCompetitionsBrowseView()
            case .nationalTeams:
                SportsNationalTeamsView(teams: nationalTeams)
            }
        } label: {
            HStack(spacing: 12) {
                browseIcon(destination)
                    .frame(width: 28, height: 28)
                Text(browseTitle(destination))
                    .font(.inter(15.5, .semibold))
                    .foregroundStyle(Color.white.opacity(0.94))
                    .lineLimit(1)
                Spacer(minLength: 8)
                if count > 0 {
                    Text(count.formatted())
                        .font(.interDigits(13.5, .semibold))
                        .foregroundStyle(Color.white.opacity(0.54))
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 11.5, weight: .bold, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.30))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func browseIcon(_ destination: BrowseDestination) -> some View {
        switch destination {
        case .league(let league):
            SportsTeamLeagueLogo(league: league, size: 26)
        case .soccerCompetition(let comp):
            SportsMark(league: .soccer, competition: comp, size: 26)
        case .allCompetitions:
            Image(systemName: "list.bullet")
                .font(.system(size: 14, weight: .semibold, design: .rounded))
                .foregroundStyle(Color.white.opacity(0.82))
        case .nationalTeams:
            Image(systemName: "globe")
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .foregroundStyle(Color.white.opacity(0.82))
        }
    }

    private func browseTitle(_ destination: BrowseDestination) -> String {
        switch destination {
        case .league(let league): SportsTeamDirectory.title(league)
        case .soccerCompetition(let comp): comp.name
        case .allCompetitions: "All competitions"
        case .nationalTeams: "National teams"
        }
    }

    /// The row follows and unfollows; tapping the team logo or trailing chevron opens the team's page.
    private func phoneRow(_ team: FollowedTeam, isSuggested: Bool) -> some View {
        HStack(spacing: 6) {
            SportsTeamFollowButton(team: team, showsLeague: true, isNationalSuggestion: isSuggested)
            if !isSuggested, let target = MobileTeamPageTarget(side: team) {
                Button { teamPage = target } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .bold, design: .rounded))
                        .foregroundStyle(Color.white.opacity(0.28))
                        .frame(width: 28, height: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("\(team.name) team page")
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 10)
        .padding(.vertical, 5)
    }
    #endif
}

#if !os(tvOS)
private struct SportsLeagueTeamsView: View {
    let league: SportsLeague
    var initialCompetition: SportsCompetition? = nil
    @State private var query = ""
    @State private var soccerCompetition: String?

    private static let cardFill = Color.white.opacity(0.075)
    private static let cardBorder = Color.white.opacity(0.09)

    private var activeCompetitionID: String? {
        initialCompetition?.id ?? soccerCompetition
    }

    private var teams: [SportsTeamDirectory.Team] {
        SportsTeamDirectory.bundled.teams(in: league, matching: query).filter {
            league != .soccer || activeCompetitionID == nil || ($0.competitions ?? []).contains(activeCompetitionID!)
        }
    }

    private var navTitle: String {
        initialCompetition?.name ?? SportsTeamDirectory.title(league)
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                if league == .soccer && initialCompetition == nil {
                    SoccerCompetitionFilter(selected: $soccerCompetition)
                }
                if teams.isEmpty {
                    Text("No matching teams. Try a name or abbreviation.")
                        .font(.inter(15, .medium))
                        .foregroundStyle(Color.white.opacity(0.55))
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.top, 40)
                } else if league == .ncaaf {
                    ForEach(["FBS", "FCS"], id: \.self) { division in
                        let values = teams.filter { $0.division == division }
                        if !values.isEmpty {
                            teamCard(title: division, values: values)
                        }
                    }
                } else {
                    teamCard(title: navTitle.uppercased(), values: teams)
                }
            }
            .padding(.horizontal, LineupPanelStyle.margin)
            .padding(.top, 10)
            .padding(.bottom, 24)
        }
        .safeAreaInset(edge: .bottom) {
            MobileSettingsFloatingSearchBar(text: $query, placeholder: "Find a team")
        }
        .background { MobileSettingsBackdrop() }
        .lineupPresentation()
        .navigationTitle(navTitle)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func teamCard(title: String, values: [SportsTeamDirectory.Team]) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        return VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.inter(11.5, .heavy)).tracking(0.75)
                .foregroundStyle(Color.white.opacity(0.62))
                .padding(.horizontal, 4)

            VStack(spacing: 0) {
                ForEach(Array(values.enumerated()), id: \.element.id) { index, team in
                    SportsTeamFollowButton(team: team.followedTeam)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                    if index < values.count - 1 {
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

private struct SportsAllCompetitionsBrowseView: View {
    @Environment(SportsLibrary.self) private var library
    @State private var query = ""

    private static let cardFill = Color.white.opacity(0.075)
    private static let cardBorder = Color.white.opacity(0.09)

    private var trimmed: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var competitions: [SportsCompetition] {
        SportsCompetitionCatalog.bundled.competitions.filter {
            trimmed.isEmpty || $0.name.localizedStandardContains(trimmed) || $0.shortName.localizedStandardContains(trimmed)
        }
    }

    private var leagues: [SportsLeague] {
        [SportsLeague.nfl, .nba, .nhl, .mlb, .ncaaf, .ncaab].filter {
            trimmed.isEmpty || SportsTeamDirectory.title($0).localizedStandardContains(trimmed) || $0.fullName.localizedStandardContains(trimmed)
        }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) {
                if !leagues.isEmpty {
                    let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
                    VStack(alignment: .leading, spacing: 8) {
                        Text("LEAGUES")
                            .font(.inter(11.5, .heavy)).tracking(0.75)
                            .foregroundStyle(Color.white.opacity(0.62))
                            .padding(.horizontal, 4)
                        VStack(spacing: 0) {
                            ForEach(Array(leagues.enumerated()), id: \.element.id) { index, league in
                                let count = library.followedTeams.teams.filter { $0.league == league.rawValue.uppercased() }.count
                                NavigationLink {
                                    SportsLeagueTeamsView(league: league)
                                } label: {
                                    HStack(spacing: 12) {
                                        SportsTeamLeagueLogo(league: league, size: 26)
                                        Text(SportsTeamDirectory.title(league))
                                            .font(.inter(15.5, .semibold))
                                            .foregroundStyle(Color.white.opacity(0.94))
                                        Spacer(minLength: 8)
                                        if count > 0 {
                                            Text(count.formatted())
                                                .font(.interDigits(13.5, .semibold))
                                                .foregroundStyle(Color.white.opacity(0.54))
                                        }
                                        Image(systemName: "chevron.right")
                                            .font(.system(size: 11.5, weight: .bold, design: .rounded))
                                            .foregroundStyle(Color.white.opacity(0.30))
                                    }
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 12)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                if index < leagues.count - 1 {
                                    Rectangle().fill(Color.white.opacity(0.065)).frame(height: 1).padding(.leading, 54)
                                }
                            }
                        }
                        .background(Self.cardFill, in: shape)
                        .overlay(shape.strokeBorder(Self.cardBorder, lineWidth: 1))
                        .clipShape(shape)
                    }
                }
                if !competitions.isEmpty {
                    let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
                    VStack(alignment: .leading, spacing: 8) {
                        Text("SOCCER COMPETITIONS")
                            .font(.inter(11.5, .heavy)).tracking(0.75)
                            .foregroundStyle(Color.white.opacity(0.62))
                            .padding(.horizontal, 4)
                        VStack(spacing: 0) {
                            ForEach(Array(competitions.enumerated()), id: \.element.id) { index, comp in
                                let count = library.followedTeams.teams.filter { followed in
                                    guard followed.league == "SOCCER",
                                          let entry = SportsTeamDirectory.soccerByIdentity[followed.team] else { return false }
                                    return (entry.competitions ?? []).contains(comp.id)
                                }.count
                                NavigationLink {
                                    SportsLeagueTeamsView(league: .soccer, initialCompetition: comp)
                                } label: {
                                    HStack(spacing: 12) {
                                        SportsMark(league: .soccer, competition: comp, size: 26)
                                        Text(comp.name)
                                            .font(.inter(15.5, .semibold))
                                            .foregroundStyle(Color.white.opacity(0.94))
                                            .lineLimit(1)
                                        Spacer(minLength: 8)
                                        if count > 0 {
                                            Text(count.formatted())
                                                .font(.interDigits(13.5, .semibold))
                                                .foregroundStyle(Color.white.opacity(0.54))
                                        }
                                        Image(systemName: "chevron.right")
                                            .font(.system(size: 11.5, weight: .bold, design: .rounded))
                                            .foregroundStyle(Color.white.opacity(0.30))
                                    }
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 12)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                if index < competitions.count - 1 {
                                    Rectangle().fill(Color.white.opacity(0.065)).frame(height: 1).padding(.leading, 54)
                                }
                            }
                        }
                        .background(Self.cardFill, in: shape)
                        .overlay(shape.strokeBorder(Self.cardBorder, lineWidth: 1))
                        .clipShape(shape)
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
        .navigationTitle("All competitions")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct SportsNationalTeamsView: View {
    let teams: [SportsTeamDirectory.Team]
    @State private var query = ""

    private static let cardFill = Color.white.opacity(0.075)
    private static let cardBorder = Color.white.opacity(0.09)

    private var filtered: [SportsTeamDirectory.Team] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return teams }
        return teams.filter {
            $0.name.localizedStandardContains(trimmed) || $0.abbreviation.localizedStandardContains(trimmed)
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                if filtered.isEmpty {
                    Text("No matching national teams.")
                        .font(.inter(15, .medium))
                        .foregroundStyle(Color.white.opacity(0.55))
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.top, 40)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(filtered.enumerated()), id: \.element.id) { index, team in
                            SportsTeamFollowButton(team: team.followedTeam, isNationalSuggestion: true)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 6)
                            if index < filtered.count - 1 {
                                Rectangle().fill(Color.white.opacity(0.065)).frame(height: 1).padding(.leading, 58)
                            }
                        }
                    }
                    .background(Self.cardFill, in: shape)
                    .overlay(shape.strokeBorder(Self.cardBorder, lineWidth: 1))
                    .clipShape(shape)
                }
            }
            .padding(.horizontal, LineupPanelStyle.margin)
            .padding(.top, 10)
            .padding(.bottom, 24)
        }
        .safeAreaInset(edge: .bottom) {
            MobileSettingsFloatingSearchBar(text: $query, placeholder: "Search national teams")
        }
        .background { MobileSettingsBackdrop() }
        .lineupPresentation()
        .navigationTitle("National teams")
        .navigationBarTitleDisplayMode(.inline)
    }
}
#endif

private struct SportsTeamLeagueLogo: View {
    let league: SportsLeague
    let size: CGFloat
    var body: some View {
        SportsMark(league: league, size: size).accessibilityHidden(true)
    }
}

private struct SportsTeamFollowButton: View {
    @Environment(SportsLibrary.self) private var library
    let team: FollowedTeam
    var showsLeague = false
    var isNationalSuggestion = false
    private var following: Bool { library.isFollowing(team.key) }
    private var caption: String {
        if isNationalSuggestion { return "National team · Soccer" }
        if team.abbreviation == "TOUR" { return "Tennis tour" }
        if team.abbreviation == "SERIES" { return "Racing series" }
        if team.league == "SOCCER", let entry = SportsTeamDirectory.soccerByIdentity[team.team] {
            let names = (entry.competitions ?? []).compactMap { id in
                SportsCompetitionCatalog.bundled.competitions.first { $0.id == id }?.name
            }
            return names.first ?? team.abbreviation
        }
        return showsLeague ? team.league : team.abbreviation
    }

    var body: some View {
        #if os(tvOS)
        TVSelectable(scale: 1.015, fillRadius: 18, action: { library.toggleFollow(team) }) {
            row.padding(20).frame(maxWidth: .infinity, minHeight: 124)
                .background(LineupPanelStyle.well, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .disabled(library.activeProfile == nil)
        .accessibilityLabel(team.name)
        .accessibilityValue(following ? "Following" : "Not following")
        .accessibilityHint(following ? "Remove from My Teams" : "Add to My Teams")
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("lineup.teams.\(team.id)")
        #else
        Button { library.toggleFollow(team) } label: { row.padding(.vertical, 4) }
            .buttonStyle(MobileCardButtonStyle())
            .disabled(library.activeProfile == nil)
            .accessibilityLabel(team.name)
            .accessibilityValue(following ? "Following" : "Not following")
            .accessibilityHint(following ? "Remove from Your teams" : "Add to Your teams")
            .accessibilityIdentifier("lineup.teams.\(team.id)")
        #endif
    }

    private var row: some View {
        #if os(tvOS)
        let badgeSize: CGFloat = 58
        let nameSize: CGFloat = 23
        let detailSize: CGFloat = 17
        #else
        let badgeSize: CGFloat = 32
        let nameSize: CGFloat = 15.5
        let detailSize: CGFloat = 12.5
        #endif
        return HStack(spacing: 12) {
            if let league = SportsLeague(rawValue: team.league.lowercased()), league.isRacing || team.abbreviation == "TOUR" {
                SportsMark(league: league, size: badgeSize)
            } else {
                TeamBadge(url: team.logo, fallback: team.abbreviation, size: badgeSize, tight: true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(team.name).font(.inter(nameSize, .semibold)).foregroundStyle(LineupStyle.text)
                    .lineLimit(1)
                Text(caption)
                    .font(.inter(detailSize, .medium)).foregroundStyle(LineupPanelStyle.listValue).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            #if os(tvOS)
            Image(systemName: following ? "star.fill" : "star")
                .font(.system(size: nameSize + 3, weight: .semibold))
                .foregroundStyle(following ? LineupStyle.highlight : LineupPanelStyle.listValue)
                .frame(width: 30)
            #else
            if following {
                Image(systemName: "checkmark")
                    .font(.system(size: 14.5, weight: .bold, design: .rounded))
                    .foregroundStyle(LineupStyle.highlight)
                    .frame(width: 26)
            }
            #endif
        }
        .contentShape(Rectangle())
    }
}
