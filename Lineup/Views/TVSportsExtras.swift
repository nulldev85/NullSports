#if os(tvOS)
import SwiftUI

/// What a game's hold menu can open beyond the game itself: the channels
/// verified to carry it, the game from its start on one that keeps a
/// recording, and either side's page. The Sports tab hands these down and
/// presents each one, as it presents the channel picker.
struct LiveGameActions {
    var channels: (SportsGame) -> Void
    var catchUp: (SportsGame) -> Void
    var teamPage: (MobileTeamPageTarget) -> Void
    /// My Teams' NFL games, recorded.
    var replays: () -> Void

    /// Channels and Catch Up, while the game is on. Catch Up is offered
    /// wherever the provider can keep recordings; whether a channel carrying
    /// this game keeps one is found out when it is chosen.
    @MainActor
    func liveItems(for game: SportsGame, library: SportsLibrary) -> [TVChoice] {
        guard game.isLive else { return [] }
        var items = [TVChoice("Channels", symbol: "tv") { channels(game) }]
        if let profile = library.activeProfile, !profile.isPlaylist {
            items.append(TVChoice("Catch Up", symbol: "clock.arrow.circlepath") { catchUp(game) })
        }
        return items
    }

    /// Each side's page: its schedule, standing, roster, injuries, news.
    @MainActor
    func teamItems(for game: SportsGame, library: SportsLibrary) -> [TVChoice] {
        library.followableSides(of: game).compactMap { side in
            MobileTeamPageTarget(side: side, competition: game.competition?.id).map { target in
                TVChoice(side.name, symbol: "person.2", id: "team-\(side.id)") { teamPage(target) }
            }
        }
    }
}

private struct LiveGameActionsKey: EnvironmentKey {
    static let defaultValue: LiveGameActions? = nil
}

extension EnvironmentValues {
    var liveGameActions: LiveGameActions? {
        get { self[LiveGameActionsKey.self] }
        set { self[LiveGameActionsKey.self] = newValue }
    }
}

// MARK: - Channels

struct TVEventChannelsPage: Identifiable {
    let game: SportsGame
    let pregame: Bool
    var id: String { game.id }
}

/// Pregame and the live Channels action share the same Where to Watch results.
struct TVEventChannelsScreen: View {
    @Environment(SportsLibrary.self) private var library
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var reminders: GameReminders
    let page: TVEventChannelsPage
    let onPick: (MobileProviderPlaybackSource, SportsGame) -> Void
    let onSearch: () -> Void

    @AppStorage(SportsSpoilerSettings.hideAllKey) private var hideAllSpoilers = false
    @AppStorage(SportsSpoilerSettings.teamsKey) private var spoilerTeamsRaw = ""
    @State private var results = MobileGameChannelResults()
    @State private var reload = 0
    @State private var selected: MobileProviderChannel.ID?
    @State private var pickTask: Task<Void, Never>?
    @State private var pickFailed = false

    private var current: SportsGame {
        library.gamesByLeague[page.game.league]?.first { $0.id == page.game.id } ?? page.game
    }

    private var hidesScore: Bool {
        SportsSpoilerSettings.hidesScore(for: current, hideAll: hideAllSpoilers, teamRaw: spoilerTeamsRaw)
    }

    private var relativeDayLabel: String {
        let calendar = Calendar.current
        if calendar.isDateInToday(current.start) { return "Today" }
        if calendar.isDateInTomorrow(current.start) { return "Tomorrow" }
        if calendar.isDateInYesterday(current.start) { return "Yesterday" }
        return current.start.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())
    }

    var body: some View {
        let inputs = library.tvEventChannelsInputs(for: current)
        ZStack {
            TVSportsDynamicBackdrop(game: current, active: true)
                .ignoresSafeArea()

            VStack(alignment: .leading, spacing: 30) {
                matchupHero
                    .frame(maxWidth: .infinity)
                    .padding(.top, 38)

                HStack(alignment: .top, spacing: 56) {
                    whereToWatchColumn
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

                    eventMetadataColumn
                        .frame(width: 470, alignment: .leading)
                        .padding(.top, 52)
                        .lineupFocusRegion()
                }
            }
            .padding(.horizontal, 90)
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task(id: inputs + [AnyHashable(reload)]) {
            if results.confirmed.isEmpty && results.network.isEmpty { results.finished = false }
            await MobileGameChannels.find(in: library, game: current) { found in
                guard !Task.isCancelled, inputs == library.tvEventChannelsInputs(for: current) else { return }
                results = found
            }
        }
        .onExitCommand { dismiss() }
        .onDisappear { pickTask?.cancel() }
    }

    private var matchupHero: some View {
        let showsScore = (current.isLive || current.state == "post") && !hidesScore
        return VStack(spacing: 16) {
            HStack(spacing: 10) {
                SportsMark(league: current.isNFLRedZone ? .nfl : current.league,
                           competition: current.league == .soccer ? current.competition : nil, size: 32)
                Text(current.competition?.name ?? liveLeagueName(current.league))
                    .font(.inter(22, .bold))
                    .foregroundStyle(Color.white.opacity(0.92))
            }
            .shadow(color: .black.opacity(0.35), radius: 6, y: 1)

            if current.isEvent {
                VStack(spacing: 10) {
                    LeagueLogo(league: current.isNFLRedZone ? .nfl : current.league, size: 84)
                    Text(current.eventName ?? current.matchupLine)
                        .font(.inter(42, .black))
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                    Text("\(current.start.formatted(.dateTime.hour().minute())) · \(relativeDayLabel)")
                        .font(.inter(22, .semibold))
                        .foregroundStyle(Color.white.opacity(0.84))
                }
            } else {
                HStack(alignment: .center, spacing: 48) {
                    heroSide(
                        name: current.awayTeam,
                        logo: current.awayLogo,
                        abbreviation: current.awayAbbreviation,
                        rank: current.awayRank,
                        record: current.awayRecord
                    )

                    VStack(spacing: 10) {
                        if showsScore {
                            HStack(spacing: 18) {
                                Text(current.awayScore.isEmpty ? "0" : current.awayScore)
                                    .font(.interDigits(66, .black))
                                Text("–")
                                    .font(.inter(40, .bold))
                                    .foregroundStyle(Color.white.opacity(0.70))
                                Text(current.homeScore.isEmpty ? "0" : current.homeScore)
                                    .font(.interDigits(66, .black))
                            }
                            .shadow(color: .black.opacity(0.38), radius: 10, y: 3)

                            if current.isLive {
                                HStack(spacing: 8) {
                                    Circle().fill(LineupStyle.liveDot).frame(width: 9, height: 9)
                                    Text(current.status.isEmpty ? "Live" : current.status)
                                        .font(.inter(18, .heavy))
                                }
                                .padding(.horizontal, 16).padding(.vertical, 6)
                                .background(Color.black.opacity(0.42), in: Capsule())
                            } else {
                                Text(current.status.isEmpty || current.status.lowercased() == "final" ? "Full time" : current.status)
                                    .font(.inter(18, .bold))
                                    .foregroundStyle(Color.white.opacity(0.90))
                                    .padding(.horizontal, 16).padding(.vertical, 6)
                                    .background(Color.black.opacity(0.36), in: Capsule())
                            }
                        } else {
                            Text(current.start.formatted(.dateTime.hour().minute()))
                                .font(.interDigits(68, .black))
                                .shadow(color: .black.opacity(0.38), radius: 10, y: 3)
                            Text(relativeDayLabel)
                                .font(.inter(22, .semibold))
                                .foregroundStyle(Color.white.opacity(0.86))
                        }
                    }
                    .frame(minWidth: 280)

                    heroSide(
                        name: current.homeTeam,
                        logo: current.homeLogo,
                        abbreviation: current.homeAbbreviation,
                        rank: current.homeRank,
                        record: current.homeRecord
                    )
                }
            }
        }
    }

    private func heroSide(name: String, logo: String, abbreviation: String, rank: Int?, record: String?) -> some View {
        VStack(spacing: 12) {
            TeamBadge(url: logo, fallback: abbreviation, size: 108, tight: true)
                .shadow(color: .black.opacity(0.30), radius: 12, y: 4)
            Text(rank.map { $0 <= 25 ? "#\($0) \(name)" : name } ?? name)
                .font(.inter(28, .bold))
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .shadow(color: .black.opacity(0.45), radius: 8, y: 2)
            if let record, !record.isEmpty {
                Text(record)
                    .font(.interDigits(18, .medium))
                    .foregroundStyle(Color.white.opacity(0.72))
            }
        }
        .frame(width: 340)
    }

    private var whereToWatchColumn: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Where to watch")
                .font(.inter(32, .heavy))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.35), radius: 6, y: 1)
                .accessibilityAddTraits(.isHeader)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if !results.confirmed.isEmpty {
                        rows(results.confirmed, confirmed: true)
                    }
                    if !results.network.isEmpty {
                        rows(results.network, confirmed: false)
                    }
                    if !results.finished {
                        HStack(spacing: 12) {
                            ProgressView().tint(.white)
                            Text(results.confirmed.isEmpty && results.network.isEmpty
                                 ? "Looking through your playlists…" : "Checking your other playlists…")
                                .font(.inter(21, .medium))
                                .foregroundStyle(Color.white.opacity(0.82))
                        }
                        .padding(.vertical, 12)
                    } else if results.confirmed.isEmpty && results.network.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("No matching channels")
                                .font(.inter(26, .bold))
                            Text(current.isLive ? "Search your provider with Choose Another Channel."
                                                : "Channels usually show up closer to the start.")
                                .font(.inter(20, .medium))
                                .foregroundStyle(Color.white.opacity(0.78))
                        }
                        .padding(.vertical, 14)
                    }
                    ForEach(results.issues) { issue in
                        Label(issue.message, systemImage: "exclamationmark.triangle")
                            .font(.inter(19, .medium))
                            .foregroundStyle(Color.white.opacity(0.82))
                    }
                    if pickFailed {
                        Text("This feed is unavailable. Try another channel.")
                            .font(.inter(19, .semibold))
                            .foregroundStyle(Color.white.opacity(0.90))
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .padding(.bottom, 60)
            }
            .scrollIndicators(.hidden)
            .scrollClipDisabled()
            .lineupFocusRegion()
        }
    }

    private var eventMetadataColumn: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                Image(systemName: "calendar")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.90))
                    .frame(width: 28)
                Text("\(current.start.formatted(.dateTime.weekday(.wide).month(.wide).day())) · \(current.start.formatted(.dateTime.hour().minute()))")
                    .font(.inter(22, .bold))
                    .foregroundStyle(.white)
            }
            .shadow(color: .black.opacity(0.35), radius: 6, y: 1)

            let place = [current.venue, current.location].compactMap { $0 }.filter { !$0.isEmpty }
            if !place.isEmpty {
                HStack(alignment: .top, spacing: 14) {
                    Image(systemName: "mappin.and.ellipse")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.90))
                        .frame(width: 28)
                    Text(place.joined(separator: ", "))
                        .font(.inter(22, .bold))
                        .foregroundStyle(.white)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .shadow(color: .black.opacity(0.35), radius: 6, y: 1)
            }

            if !current.broadcast.isEmpty {
                HStack(spacing: 14) {
                    Image(systemName: "tv")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.84))
                        .frame(width: 28)
                    Text(current.broadcast)
                        .font(.inter(20, .semibold))
                        .foregroundStyle(Color.white.opacity(0.88))
                }
                .shadow(color: .black.opacity(0.35), radius: 6, y: 1)
            }

            VStack(alignment: .leading, spacing: 12) {
                if current.isUpcoming {
                    let on = reminders.reminds(current)
                    TVSelectable(scale: 1.03, fillRadius: 16, drawsFocusChrome: false, action: {
                        reminders.toggleGame(current)
                    }) {
                        TVPregameActionRow(
                            title: on ? "Reminder Set" : "Remind Me",
                            symbol: on ? "bell.fill" : "bell",
                            active: on
                        )
                    }
                }

                TVSelectable(scale: 1.03, fillRadius: 16, drawsFocusChrome: false, action: onSearch) {
                    TVPregameActionRow(
                        title: "Choose Another Channel",
                        symbol: "magnifyingglass",
                        active: false
                    )
                }
            }
            .padding(.top, 14)
        }
    }

    private func rows(_ entries: [MobileProviderChannel], confirmed: Bool) -> some View {
        ForEach(entries) { entry in
            TVSelectable(scale: 1.025, fillRadius: 18, drawsFocusChrome: false,
                         action: { pick(entry, confirmed: confirmed) }) {
                TVEventChannelRow(
                    channel: entry.channel,
                    provider: entry.profile.name,
                    serverURL: entry.profile.serverURL,
                    opening: selected == entry.id,
                    confirmed: confirmed,
                    fallback: confirmed
                        ? "Match channel"
                        : "Probably here · According to TV listings"
                )
            }
        }
    }

    private func pick(_ entry: MobileProviderChannel, confirmed: Bool) {
        guard selected == nil else { return }
        selected = entry.id
        pickFailed = false
        pickTask = Task { @MainActor in
            let source = await library.prepareEventChannel(entry, for: current, confirmed: confirmed)
            guard !Task.isCancelled else { return }
            selected = nil
            if let source {
                onPick(source, current)
            } else {
                pickFailed = true
                reload += 1
            }
        }
    }
}

private struct TVPregameActionRow: View {
    @Environment(\.lineupTVSelectableFocused) private var focused
    let title: String
    let symbol: String
    let active: Bool

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 20, weight: .bold))
            Text(title)
                .font(.inter(21, .bold))
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .foregroundStyle(focused ? Color.black.opacity(0.92) : Color.white)
        .padding(.horizontal, 22)
        .frame(height: 64)
        .background(
            focused
                ? Color.white
                : (active ? Color.white.opacity(0.24) : Color.white.opacity(0.14)),
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.white.opacity(focused ? 1.0 : 0.22), lineWidth: 1.2)
        )
        .shadow(color: focused ? Color.black.opacity(0.35) : .clear, radius: 14, y: 6)
        .animation(.easeOut(duration: 0.14), value: focused)
    }
}

private struct TVEventChannelRow: View {
    @Environment(\.lineupTVSelectableFocused) private var focused
    let channel: LiveEventChannel
    let provider: String
    let serverURL: String
    let opening: Bool
    let confirmed: Bool
    let fallback: String

    private var subtitle: String {
        if confirmed, let programTitle = channel.program?.title, !programTitle.isEmpty {
            return "Match channel · \(programTitle)"
        }
        return fallback
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        let primaryColor: Color = focused ? Color(white: 0.10) : .white
        let secondaryColor: Color = focused ? Color(white: 0.36) : Color.white.opacity(0.76)

        HStack(spacing: 20) {
            TeamBadge(url: channel.stream.streamIcon ?? "", fallback: "TV", size: 54, tight: true)
                .frame(width: 82, height: 58)
                .background(
                    focused ? Color.black.opacity(0.06) : Color.black.opacity(0.22),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                )

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    Text(channel.stream.name)
                        .font(.inter(23, .bold))
                        .foregroundStyle(primaryColor)
                        .lineLimit(1)

                    if let verified = ChannelQualityStore.shared.quality(
                        for: channel.stream, serverURL: serverURL
                    ) {
                        ChannelQualityBadges(quality: verified, limit: 2)
                    } else if let label = channel.quality.label {
                        Text(label)
                            .font(.inter(13, .heavy))
                            .foregroundStyle(focused ? Color.red : Color(red: 1.0, green: 0.35, blue: 0.35))
                            .padding(.horizontal, 9).padding(.vertical, 3)
                            .background(Color.black.opacity(focused ? 0.08 : 0.36), in: Capsule())
                            .overlay(Capsule().strokeBorder(Color(red: 1.0, green: 0.35, blue: 0.35).opacity(0.7), lineWidth: 1))
                    }
                }

                Text(subtitle)
                    .font(.inter(18, .medium))
                    .foregroundStyle(secondaryColor)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if opening {
                ProgressView()
                    .tint(primaryColor)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, minHeight: 96, alignment: .leading)
        .background(
            focused ? Color.white : Color.white.opacity(0.14),
            in: shape
        )
        .overlay(
            shape.strokeBorder(
                focused ? Color.white : Color.white.opacity(0.22),
                lineWidth: focused ? 2 : 1
            )
        )
        .shadow(
            color: focused ? Color.black.opacity(0.38) : .clear,
            radius: focused ? 18 : 0,
            y: focused ? 8 : 0
        )
        .animation(.easeOut(duration: 0.14), value: focused)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Play this event on this channel")
    }
}

// MARK: - Game Replays

/// My Teams' NFL games the provider recorded, newest first, as the phone's
/// Game Replays lists them: only archive-enabled NFL channels are asked,
/// and only a listing that names both sides of a matchup with a followed
/// team counts. The same game on several channels is one row, which asks
/// for the channel.
struct TVGameReplaysScreen: View {
    @Environment(SportsLibrary.self) private var library
    @StateObject private var store = MobileGameReplayStore()
    let onSelect: (MobileGameReplayRecording) -> Void
    @State private var refresh = 0
    @State private var choosing: MobileGameReplay?

    private static let teams = SportsTeamDirectory.bundled.teams.filter { $0.league == .nfl }
        .map { MobileGameReplayPolicy.Team($0.followedTeam) }

    private var request: MobileGameReplayStore.Request {
        .init(profileID: library.activeProfile?.id, playlist: library.activeProfile?.isPlaylist ?? false,
              refreshed: library.lastRefreshedAt, channelCount: library.streams.count,
              followedIDs: library.followedTeams.teams.filter { $0.league == "NFL" }.map(\.id).sorted(),
              enabled: true, refresh: refresh)
    }

    var body: some View {
        let request = request
        HStack(alignment: .top, spacing: 64) {
            VStack(alignment: .leading, spacing: 0) {
                LineupIconTile(symbol: "clock.arrow.circlepath", size: 72)
                Text("Game Replays").font(.inter(44, .bold)).padding(.top, 26)
                Text("Your NFL teams' games your provider recorded, from kickoff.")
                    .font(.inter(21)).foregroundStyle(LineupPresentationStyle.secondary)
                    .fixedSize(horizontal: false, vertical: true).padding(.top, 10)
                TVSelectable(scale: LineupStyle.controlLift, drawsFocusChrome: false, action: {
                    store.clearCache()
                    refresh += 1
                }) {
                    TVReplayRefreshLabel(loading: store.loading)
                }
                .padding(.top, 30)
                .accessibilityLabel("Refresh game replays")
            }
            .frame(width: 520, alignment: .leading)
            TimelineView(.periodic(from: .now, by: 60)) { clock in
                content(replays(at: clock.date, request: request), request: request)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .padding(.horizontal, 90).padding(.top, 70)
        .foregroundStyle(LineupPresentationStyle.text)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(LineupPresentationStyle.ground.ignoresSafeArea())
        .task(id: request) {
            await store.load(request, streams: library.streams, categories: library.categories, teams: Self.teams) { stream in
                guard let profileID = request.profileID else { throw CancellationError() }
                return try await library.gameReplayProgrammes(for: stream, profileID: profileID)
            }
        }
        .onDisappear { store.cancel() }
        .tvChoices("Replay Channels", symbol: "tv",
                   isPresented: Binding(get: { choosing != nil }, set: { if !$0 { choosing = nil } }),
                   message: choosing?.title) {
            guard let replay = choosing else { return [] }
            return replay.recordings.map { recording in
                TVChoice(recording.stream.name, symbol: "play.fill", id: recording.id) { onSelect(recording) }
            }
        }
    }

    /// The replays as of now: a recording past the provider's keeping goes
    /// on the minute, without asking again.
    private func replays(at now: Date, request: MobileGameReplayStore.Request) -> [MobileGameReplay] {
        guard store.request == request else { return [] }
        return store.replays.compactMap { replay in
            let recordings = replay.recordings.filter {
                MobileGameReplayPolicy.available($0.program, stream: $0.stream, now: now)
            }
            return recordings.isEmpty ? nil : MobileGameReplay(teams: replay.teams, recordings: recordings)
        }
    }

    @ViewBuilder
    private func content(_ replays: [MobileGameReplay], request: MobileGameReplayStore.Request) -> some View {
        if !replays.isEmpty {
            ScrollView {
                LazyVStack(spacing: 14) {
                    ForEach(replays) { replay in
                        TVSelectable(scale: LineupStyle.cardLift, fillRadius: LineupPanelStyle.radius,
                                     action: { select(replay, request: request) },
                                     requestInitialFocus: replay.id == replays.first?.id) {
                            TVReplayRow(replay: replay)
                        }
                        .accessibilityLabel("Replay: \(replay.title), recorded \(replay.start.formatted(date: .abbreviated, time: .shortened))")
                    }
                    if store.loading {
                        HStack(spacing: 14) {
                            ProgressView().tint(LineupPresentationStyle.text)
                            Text("Checking more channels…").font(.inter(19)).foregroundStyle(LineupPresentationStyle.secondary)
                        }
                        .padding(.vertical, 18)
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 10).padding(.bottom, 70)
            }
            .scrollIndicators(.hidden)
        } else if request.followedIDs.isEmpty {
            message("Follow an NFL team to see its game replays here.", symbol: "star")
        } else if request.profileID == nil || request.playlist {
            message("Game replays need a provider connection with Xtream catch-up.", symbol: "tv.slash")
        } else if store.request != request || store.loading {
            VStack(spacing: 18) {
                ProgressView().tint(LineupPresentationStyle.text)
                Text("Checking recorded games…").font(.inter(21)).foregroundStyle(LineupPresentationStyle.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if store.failedChannels > 0 {
            message("Some replay channels couldn't be checked. Select Refresh to try again.", symbol: "wifi.exclamationmark")
        } else {
            message("No recorded NFL games are available for your teams right now.", symbol: "clock.arrow.circlepath")
        }
    }

    private func select(_ replay: MobileGameReplay, request: MobileGameReplayStore.Request) {
        guard store.request == request else { return }
        if replay.recordings.count == 1, let recording = replay.recordings.first {
            onSelect(recording)
        } else {
            choosing = replay
        }
    }

    private func message(_ text: String, symbol: String) -> some View {
        VStack(spacing: 16) {
            Image(systemName: symbol).font(.system(size: 44)).foregroundStyle(LineupPresentationStyle.secondary)
            Text(text).font(.inter(22)).foregroundStyle(LineupPresentationStyle.secondary)
                .multilineTextAlignment(.center).frame(maxWidth: 640)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct TVReplayRow: View {
    let replay: MobileGameReplay

    var body: some View {
        HStack(spacing: 24) {
            SportsMark(league: .nfl, size: 54)
            VStack(alignment: .leading, spacing: 10) {
                ForEach(replay.teams) { team in
                    HStack(spacing: 14) {
                        TeamBadge(url: team.logo, fallback: team.abbreviation, size: 40, tight: true)
                        Text(team.name).font(.inter(23, .semibold))
                    }
                }
                Text(replay.start, format: .dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute())
                    .font(.inter(17, .medium)).foregroundStyle(LineupPresentationStyle.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(spacing: 8) {
                Image(systemName: "play.fill")
                    .font(.system(size: 22, weight: .bold)).foregroundStyle(LineupStyle.onHighlight)
                    .frame(width: 58, height: 58).background(LineupStyle.highlight, in: Circle())
                if replay.recordings.count > 1 {
                    Text("\(replay.recordings.count) channels").font(.inter(16, .medium))
                        .foregroundStyle(LineupPresentationStyle.secondary)
                }
            }
        }
        .padding(22).frame(maxWidth: .infinity, alignment: .leading)
        .background(LineupPresentationStyle.card, in: LineupPanelStyle.shape)
    }
}

private struct TVReplayRefreshLabel: View {
    @Environment(\.lineupTVSelectableFocused) private var focused
    let loading: Bool

    var body: some View {
        let shape = Capsule()
        HStack(spacing: 12) {
            Image(systemName: "arrow.clockwise").font(.system(size: 20, weight: .bold))
            Text(loading ? "Checking…" : "Refresh").font(.inter(21, .semibold))
        }
        .padding(.horizontal, 24).frame(height: 58)
        .background(LineupPresentationStyle.row, in: shape)
        .lineupFocusLayer(focused, in: shape)
        .animation(.easeOut(duration: 0.16), value: focused)
    }
}

/// In My Teams, while an NFL team is followed: the way to Game Replays.
struct TVGameReplaysEntry: View {
    let action: () -> Void

    var body: some View {
        TVSelectable(scale: LineupStyle.cardLift, drawsFocusChrome: false, action: action) {
            TVGameReplaysEntryLabel()
        }
        .accessibilityLabel("Game Replays")
    }
}

private struct TVGameReplaysEntryLabel: View {
    @Environment(\.lineupTVSelectableFocused) private var focused

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        HStack(spacing: 14) {
            LineupIconTile(symbol: "clock.arrow.circlepath", size: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text("Game Replays").font(.inter(19, .semibold))
                Text("Your NFL teams' recorded games").font(.inter(15)).foregroundStyle(LineupPresentationStyle.secondary)
            }
            Spacer(minLength: 6)
            Image(systemName: "chevron.right").font(.system(size: 16, weight: .bold))
                .foregroundStyle(LineupPresentationStyle.secondary)
        }
        .padding(.horizontal, 18).padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(LineupPresentationStyle.row, in: shape)
        .lineupFocusLayer(focused, in: shape)
        .animation(.easeOut(duration: 0.16), value: focused)
    }
}
#endif
