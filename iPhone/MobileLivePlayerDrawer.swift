import SwiftUI

/// Bottom-left quick-drawer tabs for the iOS Live TV player:
/// Info, Matches, Favorites, Recent, and Replay.
enum MobileLiveDrawerTab: String, CaseIterable, Identifiable {
    case info = "Info"
    case matches = "Matches"
    case favorites = "Favorites"
    case recent = "Recent"
    case replay = "Replay"

    var id: Self { self }

    var symbol: String {
        switch self {
        case .info: "info.circle"
        case .matches: "sportscourt"
        case .favorites: "heart"
        case .recent: "clock"
        case .replay: "clock.arrow.circlepath"
        }
    }
}

/// Horizontal row of glass capsule pills anchored at the bottom-left when idle;
/// when a tab is selected, transforms into Lineup's native icon-over-label
/// segmented tab bar with sliding accent plate and trailing close button.
struct MobileLiveDrawerPillBar: View {
    @Binding var activeTab: MobileLiveDrawerTab?
    let onInteraction: () -> Void
    @Namespace private var tabSelection

    var body: some View {
        if activeTab != nil {
            HStack(spacing: 8) {
                HStack(spacing: 2) {
                    ForEach(MobileLiveDrawerTab.allCases) { tab in
                        let selected = activeTab == tab
                        Button {
                            UISelectionFeedbackGenerator().selectionChanged()
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                                activeTab = tab
                            }
                            onInteraction()
                        } label: {
                            VStack(spacing: 4) {
                                Image(systemName: tab.symbol)
                                    .font(.system(size: 14.5, weight: .semibold, design: .rounded))
                                    .foregroundStyle(selected ? LineupStyle.highlight : Color.white.opacity(0.58))
                                Text(tab.rawValue)
                                    .font(.inter(10, selected ? .bold : .semibold))
                                    .foregroundStyle(selected ? .white : Color.white.opacity(0.62))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.72)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .padding(.horizontal, 2)
                            .background {
                                if selected {
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(LineupStyle.highlight.opacity(0.18))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                .strokeBorder(LineupStyle.highlight.opacity(0.45), lineWidth: 1)
                                        )
                                        .matchedGeometryEffect(id: "liveDrawerTab", in: tabSelection)
                                }
                            }
                            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                .padding(3.5)
                .background(Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 15, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.85)
                )

                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    withAnimation(.spring(response: 0.26, dampingFraction: 0.88)) {
                        activeTab = nil
                    }
                    onInteraction()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(Color.white.opacity(0.12), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
            }
            .fixedSize(horizontal: false, vertical: true)
        } else {
            HStack(spacing: 6) {
                ForEach(MobileLiveDrawerTab.allCases) { tab in
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                            activeTab = tab
                        }
                        onInteraction()
                    } label: {
                        Text(tab.rawValue)
                            .font(.inter(12.5, .semibold))
                            .foregroundStyle(LineupStyle.mediaText)
                            .lineLimit(1)
                            .minimumScaleFactor(0.82)
                            .padding(.horizontal, 10)
                            .frame(maxWidth: .infinity)
                            .frame(height: 34)
                            .lineupPlayerControlGlass(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 2)
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Expandable bottom drawer content shown directly beneath the pill bar when
/// one of the 5 bottom-left tabs (`Info`, `Matches`, `Favorites`, `Recent`, `Replay`)
/// is active. The live video continues playing cleanly behind a soft gradient scrim.
struct MobileLiveDrawerContent: View {
    @Environment(SportsLibrary.self) private var library
    @ObservedObject var controller: MobilePlaybackController
    let tab: MobileLiveDrawerTab
    let stream: XtreamStream
    let program: CurrentProgram?
    let onSelectChannel: ((XtreamStream) -> Void)?
    let onWatchGame: ((SportsGame) -> Void)?
    let onClose: () -> Void

    @State private var replayProgrammes: [CatchUpProgramme] = []
    @State private var loadingReplay = false
    @State private var replayLoadedForStreamID: Int?
    @State private var selectedReplayDay: Date?
    @AppStorage(SportsVisibility.storageKey) private var hiddenLeaguesRaw = ""
    @AppStorage(SportsCompetitionVisibility.storageKey) private var hiddenCompetitionsRaw = ""
    @AppStorage(SportsSpoilerSettings.hideAllKey) private var noSpoilers = false
    @AppStorage(SportsSpoilerSettings.teamsKey) private var noSpoilerTeamsRaw = ""

    var body: some View {
        Group {
            switch tab {
            case .info:
                infoContent
            case .matches:
                matchesContent
            case .favorites:
                channelShelfContent(
                    channels: library.favoriteStreams,
                    emptySymbol: "heart",
                    emptyMessage: "No favorite channels"
                )
            case .recent:
                channelShelfContent(
                    channels: library.recentStreams,
                    emptySymbol: "clock",
                    emptyMessage: "No recent channels yet"
                )
            case .replay:
                replayContent
            }
        }
        .task(id: "\(tab.rawValue)-\(stream.id)") {
            guard tab == .replay, replayLoadedForStreamID != stream.id else { return }
            await loadReplays()
        }
    }

    // MARK: - 1. Info Tab

    private var infoContent: some View {
        let now = Date()
        let activeTitle = controller.catchUp?.title ?? program?.title
        let activeStart = controller.catchUp?.programmeStart ?? program?.start
        let activeEnd = controller.catchUp?.programmeEnd ?? program?.end
        let activeDetail = program?.detail.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let progress: Double? = {
            guard let start = activeStart, let end = activeEnd, end > start else { return nil }
            let elapsed = now.timeIntervalSince(start)
            return min(1, max(0, elapsed / end.timeIntervalSince(start)))
        }()

        return VStack(alignment: .leading, spacing: 10) {
            // Channel logo + name + technical badges
            HStack(spacing: 10) {
                if let icon = stream.streamIcon, let url = URL(string: icon) {
                    LineupArtView(url: url, width: 42) { loaded in
                        if let image = loaded {
                            image.resizable().scaledToFit()
                        } else {
                            Image(systemName: "tv")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.6))
                        }
                    }
                    .frame(width: 42, height: 24)
                }

                Text(stream.name)
                    .font(.inter(16, .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(MobileGuidePlayer.formatBadges(videoHeight: controller.videoHeight, mediaInfo: controller.mediaInfo), id: \.self) { badge in
                            Text(badge)
                                .font(.interDigits(11, .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 3.5)
                                .background(Color.black.opacity(0.45), in: Capsule())
                                .overlay(Capsule().strokeBorder(Color.white.opacity(0.28), lineWidth: 0.9))
                        }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }

            // NOW badge + Program title
            if let activeTitle, !activeTitle.isEmpty {
                HStack(spacing: 8) {
                    Text(controller.catchUp != nil ? "REPLAY" : "NOW")
                        .font(.inter(10.5, .bold))
                        .tracking(0.5)
                        .foregroundStyle(LineupStyle.mediaText)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3.5)
                        .background {
                            Capsule()
                                .fill(Color.black.opacity(0.48))
                                .overlay(Capsule().fill(LineupStyle.highlight.opacity(0.24)))
                        }
                        .overlay(
                            Capsule()
                                .strokeBorder(LineupStyle.highlight.opacity(0.72), lineWidth: 1)
                        )

                    Text(activeTitle)
                        .font(.inter(16, .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)

                    if program?.isNew == true && controller.catchUp == nil {
                        Text("N e w")
                            .font(.inter(11, .semibold))
                            .foregroundStyle(.white.opacity(0.68))
                    }
                }

                if let start = activeStart, let end = activeEnd {
                    Text("\(start.formatted(.dateTime.month(.abbreviated).day())), \(start.formatted(date: .omitted, time: .shortened)) - \(end.formatted(date: .omitted, time: .shortened))")
                        .font(.interDigits(12.5, .medium))
                        .foregroundStyle(.white.opacity(0.66))
                }

                if let progress {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(Color.black.opacity(0.45))
                                .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.9))
                            Capsule()
                                .fill(Color.black.opacity(0.35))
                                .overlay(Capsule().fill(LineupStyle.highlight.opacity(0.28)))
                                .overlay(Capsule().strokeBorder(LineupStyle.highlight.opacity(0.75), lineWidth: 1))
                                .frame(width: max(8, geo.size.width * progress))
                        }
                    }
                    .frame(height: 7)
                }

                if !activeDetail.isEmpty {
                    Text(activeDetail)
                        .font(.inter(13.5, .regular))
                        .foregroundStyle(.white.opacity(0.84))
                        .lineLimit(3)
                        .padding(.top, 2)
                }
            } else {
                Text("No program guide details available for this channel.")
                    .font(.inter(13.5, .medium))
                    .foregroundStyle(.white.opacity(0.62))
                    .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 6)
        .padding(.bottom, 4)
    }

    // MARK: - 2. Matches Tab

    private var matchedGames: [(game: SportsGame, channel: XtreamStream)] {
        let hidden = SportsVisibility.hidden(hiddenLeaguesRaw)
        let hiddenComps = SportsCompetitionVisibility.hidden(hiddenCompetitionsRaw)
        let all = library.gamesByLeague.values.flatMap { $0 }
        let liveOrUpcoming = all.filter {
            ($0.isLive || $0.isUpcoming)
                && !hidden.contains($0.league)
                && !($0.league == .soccer && $0.competition.map { hiddenComps.contains($0.id) } == true)
        }
        var seen: Set<String> = []
        var items: [(game: SportsGame, channel: XtreamStream)] = []
        for game in liveOrUpcoming {
            guard seen.insert(game.id).inserted else { continue }
            if let ch = library.stream(for: game) {
                items.append((game, ch))
            }
        }
        return items.sorted { lhs, rhs in
            if lhs.game.isLive != rhs.game.isLive { return lhs.game.isLive }
            return lhs.game.start < rhs.game.start
        }
    }

    @ViewBuilder
    private var matchesContent: some View {
        let games = matchedGames
        if games.isEmpty {
            emptyDrawerState(symbol: "sportscourt", message: "No live or upcoming matches right now")
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(games.prefix(24), id: \.game.id) { entry in
                        matchCard(game: entry.game, channel: entry.channel)
                    }
                }
                .padding(.vertical, 2)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func matchCard(game: SportsGame, channel: XtreamStream) -> some View {
        let isLive = game.isLive
        let awayCode = SportsGame.code(game.awayAbbreviation, game.awayTeam)
        let homeCode = SportsGame.code(game.homeAbbreviation, game.homeTeam)
        let awayTint = MobileTeamColor.vivid(game.awayColor) ?? Color(red: 0.18, green: 0.16, blue: 0.20)
        let homeTint = MobileTeamColor.vivid(game.homeColor) ?? Color(red: 0.14, green: 0.15, blue: 0.19)
        let hasScore = isLive && !game.awayScore.isEmpty && !game.homeScore.isEmpty
            && !SportsSpoilerSettings.hidesScore(for: game, hideAll: noSpoilers, teamRaw: noSpoilerTeamsRaw)

        return Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            onClose()
            if let onWatchGame {
                onWatchGame(game)
            } else {
                onSelectChannel?(channel)
            }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                // Matchup tile
                ZStack(alignment: .bottom) {
                    VStack(alignment: .leading, spacing: 0) {
                        // Top-left live/time pill
                        Text(isLive ? liveStatusBadge(for: game) : game.start.formatted(date: .omitted, time: .shortened))
                            .font(.interDigits(10.5, .heavy))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(
                                isLive ? LineupStyle.highlight : Color.black.opacity(0.45),
                                in: Capsule()
                            )
                            .padding(.top, 9)
                            .padding(.leading, 9)

                        Spacer(minLength: 4)

                        // Teams + Score center row
                        HStack(spacing: 8) {
                            Spacer(minLength: 0)
                            TeamBadge(url: game.awayLogo, fallback: awayCode, size: 28)
                            if hasScore {
                                Text("\(game.awayScore) – \(game.homeScore)")
                                    .font(.interDigits(16, .heavy))
                                    .foregroundStyle(.white)
                            } else {
                                Text("–")
                                    .font(.interDigits(15, .bold))
                                    .foregroundStyle(.white.opacity(0.6))
                            }
                            TeamBadge(url: game.homeLogo, fallback: homeCode, size: 28)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 8)

                        Spacer(minLength: 10)
                    }

                    // Subtle bottom progress bar
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Rectangle().fill(Color.white.opacity(0.14))
                            if isLive {
                                Rectangle()
                                    .fill(LineupStyle.highlight)
                                    .frame(width: geo.size.width * 0.45)
                            }
                        }
                    }
                    .frame(height: 2.5)
                }
                .frame(width: 172, height: 88)
                .background {
                    ZStack {
                        Color(red: 0.08, green: 0.09, blue: 0.11)
                        LinearGradient(
                            colors: [awayTint.opacity(0.36), homeTint.opacity(0.36)],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.15), lineWidth: 0.8)
                )

                VStack(alignment: .leading, spacing: 1.5) {
                    Text(channel.name)
                        .font(.inter(11, .medium))
                        .foregroundStyle(.white.opacity(0.60))
                        .lineLimit(1)
                    Text("\(game.awayTeam) – \(game.homeTeam)")
                        .font(.inter(12, .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                }
                .frame(width: 172, alignment: .leading)
            }
        }
        .buttonStyle(.plain)
    }

    private func liveStatusBadge(for game: SportsGame) -> String {
        let detail = game.status.trimmingCharacters(in: .whitespacesAndNewlines)
        if detail.isEmpty { return "LIVE" }
        return "LIVE \(detail)"
    }

    // MARK: - 3 & 4. Favorites / Recent Channel Shelf

    @ViewBuilder
    private func channelShelfContent(channels: [XtreamStream], emptySymbol: String, emptyMessage: String) -> some View {
        if channels.isEmpty {
            emptyDrawerState(symbol: emptySymbol, message: emptyMessage)
        } else {
            let now = Date()
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(channels.prefix(30)) { ch in
                        let prog = library.guidePrograms(for: ch).first { $0.start <= now && now < $0.end }
                        channelCard(channel: ch, program: prog, now: now)
                    }
                }
                .padding(.vertical, 2)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func channelCard(channel: XtreamStream, program: CurrentProgram?, now: Date) -> some View {
        let isCurrent = channel.id == stream.id
        let progress: Double = {
            guard let p = program, p.end > p.start else { return 0 }
            return min(1, max(0, now.timeIntervalSince(p.start) / p.end.timeIntervalSince(p.start)))
        }()

        return Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            onClose()
            if !isCurrent {
                onSelectChannel?(channel)
            }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                ZStack(alignment: .bottom) {
                    ZStack {
                        LinearGradient(
                            colors: [
                                Color(red: 0.14, green: 0.17, blue: 0.21).opacity(0.92),
                                Color(red: 0.09, green: 0.10, blue: 0.13).opacity(0.94)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )

                        if let icon = channel.streamIcon, let url = URL(string: icon) {
                            LineupArtView(url: url, width: 120) { loaded in
                                if let image = loaded {
                                    image.resizable().scaledToFit()
                                        .padding(.horizontal, 18)
                                        .padding(.vertical, 16)
                                } else {
                                    Text(channel.name)
                                        .font(.inter(13, .bold))
                                        .foregroundStyle(.white.opacity(0.82))
                                        .multilineTextAlignment(.center)
                                        .lineLimit(2)
                                        .padding(.horizontal, 12)
                                }
                            }
                        } else {
                            Text(channel.name)
                                .font(.inter(13, .bold))
                                .foregroundStyle(.white.opacity(0.82))
                                .multilineTextAlignment(.center)
                                .lineLimit(2)
                                .padding(.horizontal, 12)
                        }
                    }
                    .overlay(alignment: .topTrailing) {
                        if channel.hasCatchUp {
                            Image(systemName: "clock.arrow.circlepath")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(LineupStyle.highlight.opacity(0.85))
                                .padding(7)
                        }
                    }

                    // Bottom EPG progress track
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Rectangle().fill(Color.white.opacity(0.16))
                            if progress > 0 {
                                Rectangle()
                                    .fill(LineupStyle.highlight)
                                    .frame(width: max(3, geo.size.width * progress))
                            }
                        }
                    }
                    .frame(height: 2.5)
                }
                .frame(width: 164, height: 84)
                .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .strokeBorder(
                            isCurrent ? LineupStyle.highlight.opacity(0.85) : Color.white.opacity(0.14),
                            lineWidth: isCurrent ? 1.4 : 0.8
                        )
                )

                VStack(alignment: .leading, spacing: 1.5) {
                    Text(channel.name)
                        .font(.inter(11, .medium))
                        .foregroundStyle(.white.opacity(0.60))
                        .lineLimit(1)
                    HStack(spacing: 5) {
                        Text(program?.title ?? "Live")
                            .font(.inter(12, .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        if program?.isNew == true {
                            Text("N e w")
                                .font(.inter(9.5, .semibold))
                                .foregroundStyle(.white.opacity(0.58))
                        }
                    }
                }
                .frame(width: 164, alignment: .leading)
            }
        }
        .buttonStyle(.plain)
    }

    // MARK: - 5. Replay (Catch-Up) Tab

    private struct ReplayDay: Identifiable {
        let day: Date
        let programmes: [CatchUpProgramme]
        var id: Date { day }
    }

    private var replayDays: [ReplayDay] {
        let cal = Calendar.current
        let grouped = Dictionary(grouping: replayProgrammes) { cal.startOfDay(for: $0.start) }
        return grouped.keys.sorted(by: >).map { day in
            ReplayDay(day: day, programmes: (grouped[day] ?? []).sorted { $0.start > $1.start })
        }
    }

    @ViewBuilder
    private var replayContent: some View {
        if loadingReplay {
            HStack(spacing: 10) {
                ProgressView().tint(LineupStyle.highlight)
                Text("Loading replays…")
                    .font(.inter(13.5, .medium))
                    .foregroundStyle(.white.opacity(0.68))
            }
            .frame(maxWidth: .infinity, minHeight: 110)
        } else if replayDays.isEmpty {
            emptyDrawerState(
                symbol: "clock.arrow.circlepath",
                message: stream.hasCatchUp ? "No replays kept for this channel yet" : "Replay isn’t available on this channel"
            )
        } else {
            let days = replayDays
            let activeDay = selectedReplayDay.flatMap { d in days.first { $0.day == d } } ?? days[0]

            VStack(alignment: .leading, spacing: 10) {
                // Day filter pills (Today, Yesterday, etc.)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(days) { group in
                            let chosen = group.day == activeDay.day
                            Button {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                withAnimation(.easeOut(duration: 0.16)) {
                                    selectedReplayDay = group.day
                                }
                            } label: {
                                Text(replayDayLabel(group.day))
                                    .font(.inter(12.5, chosen ? .bold : .semibold))
                                    .foregroundStyle(chosen ? LineupStyle.onHighlight : .white.opacity(0.84))
                                    .padding(.horizontal, 14)
                                    .frame(height: 30)
                                    .background(
                                        chosen ? LineupStyle.highlight : Color.white.opacity(0.10),
                                        in: Capsule()
                                    )
                                    .overlay(
                                        Capsule().strokeBorder(chosen ? Color.clear : Color.white.opacity(0.16), lineWidth: 0.75)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)

                // Replay programme cards for the selected day
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(activeDay.programmes) { prog in
                            replayCard(prog)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func replayCard(_ prog: CatchUpProgramme) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            onClose()
            Task {
                await controller.openRecording(of: stream, programme: prog, from: library)
            }
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                Text(prog.start.formatted(date: .omitted, time: .shortened))
                    .font(.interDigits(12, .bold))
                    .foregroundStyle(.white.opacity(0.82))

                Text(formatDuration(prog.duration))
                    .font(.interDigits(11, .medium))
                    .foregroundStyle(.white.opacity(0.50))

                Text(prog.title)
                    .font(.inter(13.5, .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .padding(.top, 2)

                if !prog.detail.isEmpty {
                    Text(prog.detail)
                        .font(.inter(11.5, .regular))
                        .foregroundStyle(.white.opacity(0.62))
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .frame(width: 176, height: 118, alignment: .topLeading)
            .background {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(.ultraThinMaterial)
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(Color.black.opacity(0.46))
                    )
            }
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.85)
            )
        }
        .buttonStyle(.plain)
    }

    private func loadReplays() async {
        guard stream.hasCatchUp else {
            replayProgrammes = []
            replayLoadedForStreamID = stream.id
            return
        }
        loadingReplay = true
        let found = (try? await library.catchUpProgrammes(for: stream)) ?? []
        replayProgrammes = found
        replayLoadedForStreamID = stream.id
        selectedReplayDay = nil
        loadingReplay = false
    }

    private func replayDayLabel(_ day: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(day) { return "Today" }
        if cal.isDateInYesterday(day) { return "Yesterday" }
        return day.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
    }

    private func formatDuration(_ seconds: TimeInterval) -> String {
        let mins = max(1, Int((seconds / 60).rounded()))
        if mins >= 60 {
            let h = mins / 60
            let rem = mins % 60
            return rem == 0 ? "\(h)h" : "\(h)h \(rem)m"
        }
        return "\(mins)m"
    }

    // MARK: - Empty State

    private func emptyDrawerState(symbol: String, message: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(.white.opacity(0.55))
            Text(message)
                .font(.inter(13.5, .medium))
                .foregroundStyle(.white.opacity(0.68))
        }
        .frame(maxWidth: .infinity, minHeight: 108)
    }
}
