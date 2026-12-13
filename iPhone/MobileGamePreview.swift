import SwiftUI

/// A game that has not started, opened from Sports: who is playing, when and
/// where, where it is on in your guide, a reminder, and how each side has
/// been doing -- in place of a note that it has not started yet.
struct MobileGamePreview: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var reminders: GameReminders
    let library: SportsLibrary
    let game: SportsGame
    /// A channel chosen from Where to Watch: played as any channel picked for
    /// a game is, once this page has gone.
    let onPick: (MobileProviderChannel) -> Void

    @State private var channels: [MobileProviderChannel] = []
    /// Each playlist's feeds of the network the game is on, for when the
    /// guide does not name it yet.
    @State private var networkChannels: [MobileProviderChannel] = []
    @State private var channelIssues: [MobileProviderIssue] = []
    @State private var findingChannels = true
    @State private var awayForm: [TeamPageGame.Outcome]?
    @State private var homeForm: [TeamPageGame.Outcome]?
    @AppStorage(SportsSpoilerSettings.hideAllKey) private var hideAllSpoilers = false
    @AppStorage(SportsSpoilerSettings.teamsKey) private var spoilerTeamsRaw = ""

    /// The widest the page's column grows.
    static let columnWidth: CGFloat = 620

    /// The game as the schedule has it now: a start time moved, a rank added.
    private var current: SportsGame {
        library.providerRoot.gamesByLeague[game.league]?.first { $0.id == game.id } ?? game
    }

    private var awayColor: Color {
        MobileTeamColor.readable(current.awayColor) ?? LineupStyle.leagueColor(current.league)
    }
    private var homeColor: Color { MobileTeamColor.readable(current.homeColor) ?? awayColor }

    private var hidesScore: Bool {
        SportsSpoilerSettings.hidesScore(for: current, hideAll: hideAllSpoilers, teamRaw: spoilerTeamsRaw)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                header
                detailsCard
                if current.isUpcoming {
                    remindButton
                }
                whereToWatch
                if !current.isEvent { form }
            }
            // A column as wide as a phone's, centred: on the unfolded Duo or
            // a phone on its side the page reads as it does upright, rather
            // than its rows and the two sides stretched across the screen.
            // The teams' colours behind it still run edge to edge.
            .frame(maxWidth: Self.columnWidth)
            .frame(maxWidth: .infinity)
            .padding(.bottom, 40)
        }
        .scrollIndicators(.hidden)
        .background {
            ZStack(alignment: .top) {
                LineupPresentationStyle.ground
                // Rich dual team-color gradient wash + ghosted team watermark crests
                // bleeding off the left and right edges, matching the remodeled tvOS screen.
                ZStack {
                    LinearGradient(
                        colors: [
                            awayColor.opacity(0.72),
                            awayColor.opacity(0.42),
                            homeColor.opacity(0.52),
                            homeColor.opacity(0.76)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    if !current.isEvent {
                        HStack {
                            TeamBadge(url: current.awayLogo, fallback: "", size: 84, tight: true)
                                .scaleEffect(2.4)
                                .opacity(0.11)
                                .offset(x: -24, y: -12)
                            Spacer()
                            TeamBadge(url: current.homeLogo, fallback: "", size: 84, tight: true)
                                .scaleEffect(2.4)
                                .opacity(0.11)
                                .offset(x: 24, y: -12)
                        }
                        .clipped()
                        .allowsHitTesting(false)
                    }
                }
                .frame(height: 460)
                .mask(LinearGradient(colors: [.black, .black.opacity(0.78), .black.opacity(0.25), .clear],
                                     startPoint: .top, endPoint: .bottom))
            }
            .ignoresSafeArea()
        }
        .overlay(alignment: .topLeading) {
            Button { dismiss() } label: {
                Image(systemName: "chevron.left").font(.system(size: 19, weight: .bold))
                    .foregroundStyle(LineupPresentationStyle.text)
                    .frame(width: 46, height: 46)
                    .background(.ultraThinMaterial, in: Circle())
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.08), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Back")
            .padding(.leading, 16).padding(.top, 6)
        }
        .foregroundStyle(LineupPresentationStyle.text)
        .task(id: library.eventChannelsInputs) { await findChannels() }
        .task { await loadForm() }
    }

    // MARK: Header

    private var header: some View {
        VStack(spacing: 20) {
            HStack(spacing: 8) {
                SportsMark(league: current.isNFLRedZone ? .nfl : current.league,
                           competition: current.league == .soccer ? current.competition : nil, size: 22)
                Text(competitionName)
                    .font(.inter(13.5, .heavy))
                    .foregroundStyle(.white.opacity(0.94))
                    .lineLimit(1)
            }
            .padding(.horizontal, 14).padding(.vertical, 7)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.9))
            .accessibilityLabel(competitionName)

            if current.isEvent {
                VStack(spacing: 10) {
                    MobileLeagueLogo(league: current.isNFLRedZone ? .nfl : current.league, size: 68)
                    Text(current.matchupLine).font(.inter(26, .heavy)).multilineTextAlignment(.center)
                    centerStage
                }
                .frame(maxWidth: .infinity)
            } else {
                HStack(alignment: .top, spacing: 8) {
                    side(name: current.awayTeam, logo: current.awayLogo, abbreviation: current.awayAbbreviation,
                         rank: current.awayRank, record: current.awayRecord, tint: awayColor)
                    centerStage.padding(.top, 14)
                    side(name: current.homeTeam, logo: current.homeLogo, abbreviation: current.homeAbbreviation,
                         rank: current.homeRank, record: current.homeRecord, tint: homeColor)
                }
            }
        }
        .padding(.horizontal, 16).padding(.top, 58)
    }

    private var competitionName: String {
        current.competition?.name ?? current.league.fullName
    }

    private func side(name: String, logo: String, abbreviation: String, rank: Int?, record: String?, tint: Color) -> some View {
        VStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(RadialGradient(colors: [tint.opacity(0.38), .clear], center: .center, startRadius: 6, endRadius: 46))
                    .frame(width: 92, height: 92)
                TeamBadge(url: logo, fallback: abbreviation, size: 84, tight: true)
                    .shadow(color: .black.opacity(0.32), radius: 10, y: 4)
            }
            VStack(spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    if let rank, rank <= 25 {
                        Text("#\(rank)").font(.inter(12, .heavy)).foregroundStyle(Color.white.opacity(0.76))
                    }
                    Text(name).font(.inter(16.5, .heavy)).lineLimit(2).multilineTextAlignment(.center)
                        .minimumScaleFactor(0.82)
                        .shadow(color: .black.opacity(0.40), radius: 6, y: 1)
                }
                if let record, !record.isEmpty {
                    Text(record).font(.interDigits(12.5, .semibold)).foregroundStyle(Color.white.opacity(0.70))
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private var centerStage: some View {
        let showsScore = (current.isLive || current.state == "post") && !hidesScore
        VStack(spacing: 6) {
            if showsScore {
                HStack(spacing: 8) {
                    Text(current.awayScore.isEmpty ? "0" : current.awayScore)
                        .font(.interDigits(36, .black))
                    Text("–")
                        .font(.inter(22, .bold))
                        .foregroundStyle(Color.white.opacity(0.60))
                    Text(current.homeScore.isEmpty ? "0" : current.homeScore)
                        .font(.interDigits(36, .black))
                }
                .shadow(color: .black.opacity(0.36), radius: 8, y: 2)

                if current.isLive {
                    HStack(spacing: 5) {
                        Circle().fill(LineupStyle.liveDot).frame(width: 6, height: 6)
                        Text(current.status.isEmpty ? "Live" : current.status)
                            .font(.inter(12, .heavy))
                    }
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(Color.black.opacity(0.42), in: Capsule())
                } else {
                    Text(current.status.isEmpty || current.status.lowercased() == "final" ? "Full time" : current.status)
                        .font(.inter(12, .bold))
                        .foregroundStyle(Color.white.opacity(0.90))
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background(Color.black.opacity(0.36), in: Capsule())
                }
            } else {
                Text(current.start.formatted(date: .omitted, time: .shortened))
                    .font(.interDigits(34, .black)).lineLimit(1).minimumScaleFactor(0.65)
                    .shadow(color: .black.opacity(0.36), radius: 8, y: 2)
                Text(Self.day(of: current.start))
                    .font(.inter(13, .bold))
                    .foregroundStyle(Color.white.opacity(0.82))
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    /// "Today", "Tomorrow", or the day: "Friday", "Nov 28".
    static func day(of date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "Today" }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(date, inSameDayAs: tomorrow) {
            return "Tomorrow"
        }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
        return days > 0 && days < 7 ? date.formatted(.dateTime.weekday(.wide))
            : date.formatted(.dateTime.month(.abbreviated).day())
    }

    // MARK: Details

    private var detailsCard: some View {
        VStack(alignment: .leading, spacing: 11) {
            detail("calendar", current.start.formatted(.dateTime.weekday(.wide).month(.wide).day())
                    + " · " + current.start.formatted(date: .omitted, time: .shortened))
            if let venue = place { detail("mappin.and.ellipse", venue) }
            if !current.broadcast.isEmpty { detail("tv", current.broadcast) }
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.white.opacity(0.11), lineWidth: 0.9))
        .padding(.horizontal, 16)
    }

    /// The venue, and its city when the feed gives one.
    private var place: String? {
        let parts = [current.venue, current.location].compactMap { $0?.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    private func detail(_ symbol: String, _ text: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 16, weight: .semibold))
                .foregroundStyle(LineupPresentationStyle.secondary).frame(width: 22)
            Text(text).font(.inter(16)).lineLimit(2)
        }
    }

    // MARK: Where to watch

    private var whereToWatch: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Where to Watch").font(.inter(24, .heavy)).padding(.horizontal, 20)
            MobileWhereToWatch(game: current, channels: channels, networkChannels: networkChannels,
                               issues: channelIssues, finding: findingChannels) { channel in
                onPick(channel)
                dismiss()
            }
        }
    }

    // MARK: Reminder

    private var remindButton: some View {
        let on = reminders.reminds(current)
        return Button {
            reminders.toggleGame(current)
        } label: {
            Label(on ? "Reminder Set" : "Remind Me", systemImage: on ? "bell.fill" : "bell")
                .font(.inter(17, .bold))
                .foregroundStyle(on ? LineupStyle.onHighlight : LineupPresentationStyle.text)
                .frame(maxWidth: .infinity, minHeight: 54)
                .background {
                    if on { Capsule().fill(LineupStyle.highlight) }
                    else { Capsule().fill(LineupPresentationStyle.card) }
                }
                .overlay(Capsule().strokeBorder(Color.white.opacity(on ? 0 : 0.08), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
        .animation(.easeOut(duration: 0.18), value: on)
        .accessibilityHint(on ? "Removes the reminder" : "Notifies you when the game starts")
    }

    // MARK: Form

    @ViewBuilder
    private var form: some View {
        if awayForm?.isEmpty == false || homeForm?.isEmpty == false {
            VStack(alignment: .leading, spacing: 12) {
                Text("Form").font(.inter(24, .heavy)).padding(.horizontal, 20)
                VStack(spacing: 10) {
                    formRow(current.awayTeam, logo: current.awayLogo, abbreviation: current.awayAbbreviation,
                            color: awayColor, results: awayForm)
                    formRow(current.homeTeam, logo: current.homeLogo, abbreviation: current.homeAbbreviation,
                            color: homeColor, results: homeForm)
                }
                .padding(.horizontal, 16)
            }
        }
    }

    private func formRow(_ name: String, logo: String, abbreviation: String, color: Color,
                         results: [TeamPageGame.Outcome]?) -> some View {
        HStack(spacing: 12) {
            TeamBadge(url: logo, fallback: abbreviation, size: 36)
            Text(name).font(.inter(16, .bold)).lineLimit(1)
            Spacer(minLength: 8)
            HStack(spacing: 5) {
                ForEach(Array((results ?? []).enumerated()), id: \.offset) { _, outcome in
                    Text(outcome.rawValue)
                        .font(.inter(13, .heavy))
                        .foregroundStyle(.white)
                        .frame(width: 28, height: 28)
                        .background(Self.color(of: outcome).opacity(0.85),
                                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Last \(results?.count ?? 0): "
                + (results ?? []).map(\.rawValue).joined(separator: ", "))
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        // As a game's card: the team's colour faint across the app's card.
        .background(LinearGradient(colors: [color.opacity(0.19), color.opacity(0.06)],
                                   startPoint: .leading, endPoint: .trailing), in: LineupPanelStyle.shape)
        .background(LineupPresentationStyle.card, in: LineupPanelStyle.shape)
        .overlay(LineupPanelStyle.shape.strokeBorder(Color.white.opacity(0.045), lineWidth: 1))
    }

    private static func color(of outcome: TeamPageGame.Outcome) -> Color {
        switch outcome {
        case .win: LineupStyle.positive
        case .loss: LineupStyle.live
        case .tie: Color.gray
        }
    }

    // MARK: Loading

    /// The game's channels in every enabled playlist, the playing one's
    /// first: those its guide confirms, and apart from those, each
    /// playlist's feeds of the network it is on.
    private func findChannels() async {
        findingChannels = true
        await MobileGameChannels.find(in: library, game: current) { results in
            channels = results.confirmed
            networkChannels = results.network
            channelIssues = results.issues
            if results.finished { findingChannels = false }
        }
    }

    /// Each side's last five results, oldest first, from its ESPN schedule.
    private func loadForm() async {
        guard !current.isEvent else { return }
        async let away = Self.form(path: formPath(away: true))
        async let home = Self.form(path: formPath(away: false))
        let (a, h) = await (away, home)
        awayForm = a
        homeForm = h
    }

    /// A side's ESPN page: by the id the game carries, or else by the team
    /// directory, as the side's own team page is found.
    private func formPath(away: Bool) -> TeamPagePath? {
        let game = current
        if let path = MobileTeamPageTarget.path(league: game.league, teamID: away ? game.awayTeamID : game.homeTeamID,
                                                competition: game.competition?.id) {
            return path
        }
        let abbreviation = (away ? game.awayAbbreviation : game.homeAbbreviation).uppercased()
        return library.followableSides(of: game).first { $0.team.uppercased() == abbreviation }
            .flatMap { MobileTeamPageTarget(side: $0, competition: game.competition?.id)?.path }
    }

    private static func form(path: TeamPagePath?) async -> [TeamPageGame.Outcome]? {
        guard let path, let games = await MobileTeamPageClient.shared.schedule(path) else { return nil }
        return Self.lastResults(games)
    }

    /// The last five games played, oldest first.
    static func lastResults(_ games: [TeamPageGame], count: Int = 5) -> [TeamPageGame.Outcome] {
        Array(games.filter(\.isFinished).sorted { $0.date < $1.date }.compactMap(\.outcome).suffix(count))
    }
}
