import SwiftUI
import Observation
#if os(tvOS)
import UIKit
#endif

/// One place asked for a title's streams: a media server, or the IPTV
/// provider.
enum StreamLookup {
    case server(MediaServerProfile)
    case provider(id: UUID, name: String)

    var id: UUID {
        switch self {
        case .server(let server): server.id
        case .provider(let id, _): id
        }
    }

    /// The server's logo; the provider, not a media server, has none.
    var brand: MediaServerBrand? {
        switch self {
        case .server(let server): MediaServerBrand.of(server)
        case .provider: nil
        }
    }

    /// The tab it is listed under: a server by its name, the provider as
    /// VOD -- the name its streams are grouped under.
    var name: String {
        switch self {
        case .server(let server): server.name
        case .provider(_, let name): MediaPlaybackSource.vodGroup(name)
        }
    }
}

/// How one server's search for a title's streams went.
struct StreamServerStatus: Identifiable {
    enum Phase {
        case looking
        /// Waiting on what the looking needs first, and saying so: the IPTV
        /// provider's list, read from the device or downloaded.
        case preparing(String)
        case found(Int)
        /// Carries how the title was looked for there.
        case notOnServer(tried: String)
        case failed(String)
    }

    let id: UUID
    let name: String
    /// The server's logo; nil for VOD, which is the IPTV provider's.
    var brand: MediaServerBrand? = nil
    var phase: Phase

    var detail: String {
        switch phase {
        case .looking: "Looking…"
        case .preparing(let note): note
        case .found(let count): count == 0 ? "No streams" : (count == 1 ? "1 stream" : "\(count) streams")
        case .notOnServer: "Doesn't have this title"
        case .failed(let message): "Didn't answer · " + message
        }
    }

    /// How a server that has no copy of the title was asked for one.
    var tried: String? {
        if case .notOnServer(let tried) = phase { return tried }
        return nil
    }

    var symbol: String {
        switch phase {
        case .looking, .preparing: "hourglass"
        case .found(let count): count > 0 ? "checkmark.circle.fill" : "minus.circle"
        case .notOnServer: "minus.circle"
        case .failed: "exclamationmark.triangle.fill"
        }
    }

    var isGood: Bool {
        if case .found(let count) = phase { return count > 0 }
        return false
    }

    /// Still asking, or still getting ready to.
    var isWaiting: Bool {
        switch phase {
        case .looking, .preparing: true
        default: false
        }
    }

    var isPreparing: Bool {
        if case .preparing = phase { return true }
        return false
    }

    /// What went wrong, for a server that did not answer.
    var failure: String? {
        if case .failed(let message) = phase { return message }
        return nil
    }

    /// What its tab says after its name.
    var mark: MediaStreamTab.Mark {
        switch phase {
        case .looking, .preparing: .looking
        case .found(let count): .count(count)
        case .notOnServer: .missing
        case .failed: .failed
        }
    }
}

extension Notification.Name {
    /// An episode ended with nothing after it: the Library goes back to its
    /// front page.
    static let lineupReturnToLibraryFront = Notification.Name("Lineup.returnToLibraryFront")
    /// A title chosen in the player's More Like This: the Library tab opens
    /// its page. The notification's object is the `MediaItem`.
    static let lineupOpenLibraryTitle = Notification.Name("Lineup.openLibraryTitle")
    /// Search Library, chosen in Settings: the Library opens its search.
    static let lineupOpenLibrarySearch = Notification.Name("Lineup.openLibrarySearch")
}

struct MediaSourcePicker: View {
    @Environment(MediaLibrary.self) private var media
    @Environment(\.dismiss) private var dismiss
    /// The title the streams are for. An episode's end can move it on to the
    /// next one, so the list follows the viewer from one to the next.
    @State private var originalItem: MediaItem
    private var item: MediaItem {
        get { media.displayItem(originalItem) }
        nonmutating set { originalItem = newValue.withMetadata(nil) }
    }
    /// Play from the beginning rather than from the saved place.
    @State private var startsOver: Bool
    /// The episode after this one, when there is one to play, for the
    /// player's Next Episode and for where this one's end leads.
    @State private var nextEpisode: MediaItem?
    /// What the player's closing leads to, set as it closes.
    @State private var advance: Advance?
    /// Play the best stream as soon as it is known: Next Episode was chosen.
    @State private var autoPicks = false

    private enum Advance {
        case playNext(MediaItem)
        case reachedEnd
        /// A title chosen in More Like This: its page, in the Library.
        case openTitle(MediaItem)
    }

    /// The one server asked for streams, when the title was opened from that
    /// server's own Library; otherwise every server and IPTV provider.
    private let givenScope: UUID?
    @Environment(\.mediaStreamScope) private var environmentScope
    private var scope: UUID? { givenScope ?? environmentScope }

    init(item: MediaItem, startsOver: Bool = false, scope: UUID? = nil) {
        _originalItem = State(initialValue: item.withMetadata(nil))
        _startsOver = State(initialValue: startsOver)
        givenScope = scope
        #if !os(tvOS)
        _autoPicks = State(initialValue: UserDefaults.standard.bool(forKey: PlaybackSettingsStore.vodChooseAutomaticallyKey))
        #endif
    }
    /// Set when the picker went straight to the only stream there was, so
    /// closing the player closes the picker too, rather than leaving a list
    /// of one to back out of.
    @State private var playedOnlySource = false
    @State private var sources: [MediaPlaybackSource] = []
    @State private var loading = true
    @State private var error: String?
    @State private var selectedSource: MediaPlaybackSource?
    #if os(tvOS)
    @State private var automaticSource: MediaPlaybackSource?
    #endif
    @State private var trackingSessionID = UUID()
    @State private var providerFilter: String?
    /// Servers still being asked. What the others found is listed meanwhile.
    @State private var pendingServers = 0
    /// The stream search running now; see `loadSources`.
    @State private var currentRun: UUID?
    /// How each server's search for this title went, said at the top of the
    /// list so a server that added nothing says why.
    @State private var serverStatus: [StreamServerStatus] = []

    var body: some View {
        #if os(tvOS)
        // No NavigationStack: its bar is what drew the oversized title and the
        // Close button. The remote's Menu button is how a viewer leaves a
        // screen on this platform.
        Group {
            if let source = automaticSource {
                playback(for: source, onClose: {
                    automaticSource = nil
                    playerClosed()
                })
                .id(item.libraryKey)
            } else {
                board.onExitCommand { dismiss() }
            }
        }
            .task(id: media.metadataRequestKey(for: originalItem)) { await media.resolveMetadata(for: originalItem) }
            .task(id: item.libraryKey) { await loadSources() }
            .task(id: item.libraryKey) {
                nextEpisode = nil
                nextEpisode = await media.episodeAfter(item)
            }
            .lineupFullScreenCover(item: $selectedSource, onDismiss: playerClosed) { source in
                playback(for: source)
            }
        #else
        board
        .background(LineupPresentationStyle.ground.ignoresSafeArea())
        .task(id: media.metadataRequestKey(for: originalItem)) { await media.resolveMetadata(for: originalItem) }
        .task(id: item.libraryKey) { await loadSources() }
        .task(id: item.libraryKey) {
            nextEpisode = nil
            nextEpisode = await media.episodeAfter(item)
        }
        .lineupFullScreenCover(item: $selectedSource, onDismiss: playerClosed) { source in playback(for: source) }
        #endif
    }

    /// Where the player's closing leads. Next Episode plays the next one on
    /// its best stream. An episode that ran to its end without it leads to
    /// the next one's streams to choose from, or, with none after it, back to
    /// the Library's front page. Backing out of the player is where it was.
    private func playerClosed() {
        media.endPlaybackSession(trackingSessionID)
        trackingSessionID = UUID()
        let step = advance
        advance = nil
        switch step {
        case .playNext(let next)?:
            lead(to: next, playing: true)
        case .reachedEnd?:
            if let next = nextEpisode {
                lead(to: next, playing: false)
            } else if item.type == "Episode" {
                dismiss()
                // Once this screen has gone, so the pages under it are not
                // taken away while it is still leaving.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    NotificationCenter.default.post(name: .lineupReturnToLibraryFront, object: nil)
                }
            } else if playedOnlySource {
                dismiss()
            }
        case .openTitle(let title)?:
            dismiss()
            // Once this screen has gone, so the page opens where it can be seen.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                NotificationCenter.default.post(name: .lineupOpenLibraryTitle, object: title)
            }
        case nil:
            if playedOnlySource { dismiss() }
        }
    }

    private func lead(to next: MediaItem, playing: Bool) {
        autoPicks = playing
        playedOnlySource = false
        startsOver = false
        nextEpisode = nil
        item = next
    }

    /// The best stream, as soon as it is known: the first place in the list's
    /// order to answer with streams, once every place before it has answered
    /// with none. Waiting for the slowest server would hold Next Episode up
    /// for a stream that would be listed below the one in hand.
    private static func bestSource(found: [Int: [MediaPlaybackSource]], places: Int) -> MediaPlaybackSource? {
        for index in 0..<places {
            guard let streams = found[index] else { return nil }
            if let best = MediaStreamSection.sections(of: streams).first?.sources.first { return best }
        }
        return nil
    }

    private func selectSource(_ source: MediaPlaybackSource) {
        let external = LineupExternalPlayer.current
        guard external != .builtIn else {
            selectedSource = source
            return
        }
        Task {
            let launched = await ExternalPlaybackTracker.shared.launch(
                item: item,
                source: source,
                player: external,
                media: media,
                startsOver: startsOver
            )
            if launched {
                dismiss()
            } else {
                selectedSource = source
            }
        }
    }

    private var board: some View {
        #if os(tvOS)
        MediaStreamBoard(heading: heading, statuses: serverStatus, sources: sources,
                         loading: loading, error: error, filter: $providerFilter,
                         choose: { selectSource($0) },
                         onRefresh: { Task { await loadSources() } })
        #else
        MobileStreamPickerBoard(heading: heading, statuses: serverStatus, sources: sources,
                                loading: loading, error: error, filter: $providerFilter,
                                choose: { selectSource($0) },
                                onRefresh: { Task { await loadSources() } },
                                cancel: dismiss.callAsFunction)
        #endif
    }

    /// What the list is for: an episode as its show, number and name, a film
    /// as its name, year and length. The art behind it is the title's own
    /// wide picture -- an episode's still when it has no other -- and never a
    /// poster stretched across the screen.
    private var heading: MediaStreamHeading {
        let line = { (parts: [String?]) -> String? in
            let text = parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "  ·  ")
            return text.isEmpty ? nil : text
        }
        let backdrop = media.backdropURL(for: item, width: 1920)
            ?? (item.type == "Episode" ? media.imageURL(for: item, width: 1920) : nil)
        if let series = item.seriesName, !series.isEmpty {
            return MediaStreamHeading(title: series, subtitle: line([item.episodeCode, item.name]),
                                      backdrop: backdrop)
        }
        return MediaStreamHeading(title: item.name,
                                  subtitle: line([item.productionYear.map(String.init), item.formattedRuntime]),
                                  backdrop: backdrop)
    }

    /// Every connected server is asked at once: the title's own server about
    /// the title, each other server about its own copy of it. Streams are
    /// listed as they arrive -- the IPTV provider's first, then the title's
    /// own server's, then the others in the order they were added -- rather
    /// than held for the slowest server.
    @MainActor
    private func loadSources() async {
        loading = true
        error = nil
        sources = []
        providerFilter = nil
        let library = media
        let title = item
        // Every server, each about its own copy, and the IPTV provider ahead
        // of them all: its copies are in hand at once and play straight from
        // it. The title's own place -- its server, or the provider for one of
        // the provider's own titles -- failing is the screen's error.
        var lookups = library.streamServers(for: title).map { StreamLookup.server($0) }
        var ownIndex = 0
        // From a server's own Library, that server alone: its copies, and no
        // other server's or IPTV provider's.
        let scope = self.scope
        if let scope {
            lookups = library.profiles.filter { $0.id == scope }.map { .server($0) }
        }
        // Each IPTV provider asked on its own, ahead of the servers, and listed
        // under its own name.
        let providers = scope == nil ? library.streamProviders(for: title) : []
        lookups.insert(contentsOf: providers.map { StreamLookup.provider(id: $0.id, name: $0.name) }, at: 0)
        if !providers.isEmpty, !title.isProviderTitle, lookups.count > providers.count { ownIndex = providers.count }
        pendingServers = lookups.count
        // This search, and no other: one started again over it -- the title
        // changing as its details arrive -- must not have its results written
        // over by the one it replaced.
        let run = UUID()
        currentRun = run
        serverStatus = lookups.map { lookup -> StreamServerStatus in
            var phase = StreamServerStatus.Phase.looking
            // Each provider says what it is waiting on: a list being
            // downloaded is not a search that has stalled.
            if case .provider(let id, _) = lookup, let wait = library.providerVOD.waitNote(for: id) {
                phase = .preparing(wait)
            }
            return StreamServerStatus(id: lookup.id, name: lookup.name, brand: lookup.brand, phase: phase)
        }
        var found: [Int: [MediaPlaybackSource]] = [:]
        var failure: Error?
        if scope != nil && lookups.isEmpty {
            pendingServers = 0
            loading = false
            error = "This media server is no longer connected."
            return
        }
        await withTaskGroup(of: (Int, Result<[MediaPlaybackSource], Error>).self) { group in
            for (index, lookup) in lookups.enumerated() {
                group.addTask {
                    do {
                        switch lookup {
                        case .server(let server):
                            return (index, .success(try await library.playbackSources(for: title, on: server)))
                        case .provider(let id, let name):
                            // Each copy carries the provider that was asked,
                            // so it is listed and counted under that
                            // provider's tab and no other.
                            let streams = try await library.providerSources(for: title, provider: id)
                            return (index, .success(streams.map { stream in
                                var stream = stream
                                stream.serverID = id
                                stream.serverName = name
                                return stream
                            }))
                        }
                    } catch { return (index, .failure(error)) }
                }
            }
            for await (index, answer) in group {
                guard currentRun == run, !Task.isCancelled else { continue }
                pendingServers -= 1
                // The tab is found by the place it is for, not by position:
                // only this run's own tabs are ever written.
                let tab = serverStatus.firstIndex { $0.id == lookups[index].id }
                switch answer {
                case .success(let streams):
                    let playable = scope == nil ? streams : streams.filter {
                        $0.siloFileID != nil || library.playbackURL(for: title, source: $0) != nil
                    }
                    found[index] = playable
                    if let tab { serverStatus[tab].phase = .found(playable.count) }
                // The title's own place failing is the error for the screen.
                // Any server's outcome is said in its tab at the top.
                case .failure(let problem):
                    found[index] = found[index] ?? []
                    if index == ownIndex { failure = problem }
                    guard let tab else { break }
                    if let miss = problem as? MediaLibrary.StreamLookupError {
                        serverStatus[tab].phase = .notOnServer(tried: miss.tried)
                    } else if MediaLibrary.isCancellation(problem) {
                        // Stopped while the list was still open: said, never
                        // left spinning.
                        serverStatus[tab].phase = .failed("It stopped before answering. Open the title again to retry.")
                    } else {
                        serverStatus[tab].phase = .failed(problem.localizedDescription)
                    }
                }
                // Each release once, though two servers offer it.
                let available = found.keys.sorted().flatMap { found[$0] ?? [] }
                sources = scope == nil
                    ? MediaPlaybackSource.withoutDuplicates(available, sameKind: library.sameStreamBackend)
                    : available
                if !sources.isEmpty { loading = false }
                #if os(tvOS)
                // In a server library, Next Episode also offers all versions when there is a choice.
                guard scope == nil else { continue }
                #endif
                if autoPicks, selectedSource == nil,
                   let best = Self.bestSource(found: found, places: lookups.count) {
                    autoPicks = false
                    playedOnlySource = true
                    // After a moment, as below: a cover asked for while this
                    // screen is still arriving is dropped.
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(400))
                        guard !Task.isCancelled, currentRun == run, selectedSource == nil else { return }
                        selectSource(best)
                    }
                }
            }
        }
        // Nothing to play: the list says so, and the viewer chooses from here.
        guard !Task.isCancelled, currentRun == run else { return }
        autoPicks = false
        // Every place has answered by now; a tab still waiting never heard.
        for tab in serverStatus.indices where serverStatus[tab].isWaiting {
            serverStatus[tab].phase = .failed("It stopped before answering. Open the title again to retry.")
        }
        if sources.isEmpty, let failure { error = failure.localizedDescription }
        pendingServers = 0
        loading = false
        #if os(tvOS)
        if let only = sources.first, sources.count == 1, error == nil,
           selectedSource == nil, !playedOnlySource {
            if LineupExternalPlayer.current != .builtIn {
                playedOnlySource = true
                selectSource(only)
            } else if scope != nil {
                // Render the player in this cover so a quick server answer
                // cannot request a second cover during the first transition.
                playedOnlySource = true
                automaticSource = only
            } else {
                // The combined Library keeps its existing picker presentation.
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled, currentRun == run, selectedSource == nil else { return }
                playedOnlySource = true
                selectedSource = only
            }
        }
        #endif
    }

    // The synopsis type and the player that shows it are both iPhone-only;
    // tvOS has its own player and never builds this.
    #if !os(tvOS)
    /// What is playing, for the panel the player shows with its controls. The
    /// player is handed a URL and a name; everything else about the title lives
    /// here, so it is gathered here.
    private var playerSynopsis: MobilePlayerSynopsis {
        let heading: String?
        if let series = item.seriesName, !series.isEmpty {
            heading = [series, item.episodeCode, item.name]
                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        } else {
            heading = item.name
        }
        let detail = [item.formattedAirDate.map { "Aired \($0)" } ?? item.productionYear.map(String.init),
                      item.formattedRuntime,
                      item.officialRating]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        return MobilePlayerSynopsis(heading: heading,
                                    detail: detail.isEmpty ? nil : detail,
                                    overview: item.overview)
    }
    #endif

    #if os(tvOS)
    /// An episode reads as its show, its number and its name; a film as its
    /// name, its year, its length and its rating.
    private var tvPlayerSynopsis: TVPlayerSynopsis {
        let facts = { (parts: [String?]) -> String? in
            let line = parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "  ·  ")
            return line.isEmpty ? nil : line
        }
        let art = media.backdropURL(for: item)?.absoluteString ?? media.imageURL(for: item)?.absoluteString
        let logo = media.displayItem(media.series(of: item) ?? item)
        if let series = item.seriesName, !series.isEmpty {
            return TVPlayerSynopsis(
                title: series,
                subtitle: facts([item.episodeCode, item.name]),
                detail: facts([item.formattedAirDate.map { "Aired \($0)" }, item.formattedRuntime,
                               item.officialRating]),
                artworkURL: art, logoItem: logo)
        }
        return TVPlayerSynopsis(
            title: item.name,
            subtitle: facts([item.productionYear.map(String.init), item.formattedRuntime, item.officialRating]),
            detail: item.overview,
            artworkURL: art, logoItem: logo)
    }

    /// The season playing, for the player's Episodes row: each episode on
    /// its still, with its number, length and name as the series page has
    /// them. Choosing one closes the player and plays it on its best
    /// stream, the way Next Episode does.
    private func seasonEpisodes(around playing: MediaItem) -> TVEpisodeList? {
        guard playing.type == "Episode", !playing.isUpcomingPlaceholder else { return nil }
        let library = media
        return TVEpisodeList(season: playing.parentIndexNumber.map { $0 == 0 ? "Specials" : "Season \($0)" }) {
            await library.seasonEpisodes(of: playing).map { original in
                let episode = library.displayItem(original)
                let playback = library.cardPlayback(for: episode, asShow: false)
                return TVEpisodeChoice(
                    id: episode.libraryKey,
                    code: episode.indexNumber.map { "S\(episode.parentIndexNumber ?? 1): E\($0)" },
                    runtime: episode.runtimeMinutes.map { "\($0) min" },
                    title: episode.name,
                    image: library.imageURL(for: episode, width: 640),
                    isCurrent: original.id == playing.id,
                    watched: playback?.watched == true,
                    progress: playback.flatMap { $0.watched || $0.fraction <= 0 ? nil : $0.fraction },
                    play: { advance = .playNext(original) })
            }
        }
    }
    #endif

    private func playback(for source: MediaPlaybackSource, onClose: (() -> Void)? = nil) -> some View {
        SiloPlaybackPreparation(item: item, source: source, startsOver: startsOver) { prepared, native in
            playback(for: prepared, nativeSilo: native, onClose: onClose)
        }
    }

    @ViewBuilder
    private func playback(for source: MediaPlaybackSource, nativeSilo: SiloPlaybackSession?,
                          onClose: (() -> Void)?) -> some View {
        if let url = media.playbackURL(for: item, source: source) {
            // Capture this presentation's identity. A late callback from the
            // previous episode must not write progress for the next one.
            let trackedItem = item
            let sessionID = trackingSessionID
            let fromBeginning = startsOver
            #if os(tvOS)
            PlayerView(urls: [url], title: item.name, isLive: false,
                       initialPosition: nativeSilo?.asset?.lease.playerStart ?? (startsOver ? nil : media.resumePosition(for: item)),
                       expectedDuration: nativeSilo != nil ? nativeSilo?.asset?.duration : item.runTimeTicks.map { Double($0) / 10_000_000 },
                       nativeSiloPlayback: nativeSilo,
                       onProgress: { position, duration in
                           media.trackPlayback(of: trackedItem, position: position, duration: duration,
                                               sessionID: sessionID)
                       },
                       onTrackingSample: { sample in media.reportTrackingSample(sample, for: trackedItem, sessionID: sessionID) },
                       synopsis: tvPlayerSynopsis,
                       nextEpisode: nextEpisode.map { next in
                           TVNextEpisodeOffer(code: next.episodeCode, title: next.name) {
                               advance = .playNext(next)
                           }
                       },
                       onReachedEnd: {
                           media.completePlayback(of: trackedItem, sessionID: sessionID)
                           if advance == nil { advance = .reachedEnd }
                       },
                       segmentsLookup: ["Episode", "Movie"].contains(item.type) ? {
                           await media.playbackSegments(for: trackedItem)
                       } : nil,
                       // As on the phone: subtitles found online, the
                       // show's kept tracks, and the server's scrubbing
                       // thumbnails for this copy.
                       subtitleIdentityLookup: { await media.onlineSubtitleIdentity(for: trackedItem) },
                       trackMemoryShow: item.type == "Episode"
                           ? MobileTrackMemory.showKey(seriesName: item.seriesName) : nil,
                       seekPreviewLookup: { await media.seekPreview(for: trackedItem, source: source) },
                       sourceChapters: source.chapters,
                       episodes: seasonEpisodes(around: trackedItem),
                       onClose: onClose)
            .environment(media)
            .onAppear { media.beginPlaybackSession(for: trackedItem, id: sessionID, startsOver: fromBeginning,
                                                   nativeSilo: nativeSilo, mediaSourceID: source.sourceID,
                                                   playedOn: source.serverID, serverItemID: source.itemID) }
            // After the player's own last report, which it makes as it goes.
            .onDisappear { DispatchQueue.main.async { media.endPlaybackSession(sessionID) } }
            #else
            let handoffMedia = media.handoffMedia(for: item, source: source, nativeSilo: nativeSilo)
            MobilePlayerView(name: item.name, urls: [url], isLive: false, nativeSiloPlayback: nativeSilo,
                             handoffMedia: handoffMedia,
                             sourceBitrate: source.formattedBitrate,
                             sourceQuality: source.quality,
                             sourceChapters: source.chapters,
                             synopsis: playerSynopsis,
                             titleLogoItem: media.displayItem(media.series(of: item) ?? item),
                             segmentsLookup: ["Episode", "Movie"].contains(item.type) ? {
                                 await media.playbackSegments(for: trackedItem)
                             } : nil,
                             subtitleIdentityLookup: {
                                 await media.onlineSubtitleIdentity(for: trackedItem)
                             },
                             trackMemoryShow: item.type == "Episode"
                                 ? MobileTrackMemory.showKey(seriesName: item.seriesName) : nil,
                             seekPreviewLookup: {
                                 await media.seekPreview(for: trackedItem, source: source)
                             },
                             // Start Over starts over here too; it resumed.
                             initialPosition: nativeSilo?.asset?.lease.playerStart ?? (startsOver ? nil : media.resumePosition(for: item)),
                             onProgress: { position, duration in
                                 media.trackPlayback(of: trackedItem, position: position, duration: duration,
                                                     sessionID: sessionID)
                             },
                             onTrackingSample: { sample in media.reportTrackingSample(sample, for: trackedItem, sessionID: sessionID) },
                             nextEpisode: nextEpisode.map { next in
                                 MobileNextEpisodeOffer(code: next.episodeCode, title: next.name) {
                                     advance = .playNext(next)
                                 }
                             },
                             onReachedEnd: {
                                 media.completePlayback(of: trackedItem, sessionID: sessionID)
                                 if advance == nil { advance = .reachedEnd }
                             },
                             // More Like This, for a film or an episode: a
                             // title chosen there plays next, as Next Episode
                             // does.
                             discoveryItem: ["Movie", "Episode"].contains(item.type) ? trackedItem : nil,
                             playOther: { other in advance = .playNext(other) },
                             openTitle: { other in advance = .openTitle(other) })
            .environment(media)
            .onAppear { media.beginPlaybackSession(for: trackedItem, id: sessionID, startsOver: fromBeginning,
                                                   nativeSilo: nativeSilo, mediaSourceID: source.sourceID,
                                                   playedOn: source.serverID, serverItemID: source.itemID) }
            .onDisappear { DispatchQueue.main.async { media.endPlaybackSession(sessionID) } }
            #endif
        } else {
            LineupUnavailableView("Playback Unavailable", systemImage: "play.slash")
        }
    }

}

/// The chip draws its own selection and its own focus, so a remote moving across
/// the row reads the same as a finger tapping one.
/// tvOS lights whatever has focus by drawing a white plate behind it, sized to
/// the whole control. On a poster that plate covers the title under the art as
/// well, and white belongs to no part of this palette. Every focusable thing in
/// these screens turns that effect off and draws its own focus instead: the
/// cards and rows already did, and this is what the chrome around them uses.
/// Something for the remote to hold on to while a screen has nothing else.
///
/// tvOS cannot leave focus nowhere. A pushed screen that is still loading -- or
/// one showing "nothing here" -- contains no focusable view at all, so the
/// engine hands focus back to the tab bar: the bar the viewer cannot see
/// appears to have swallowed their press, and the next press moves them to
/// another tab entirely. That is the whole of the bug where browsing the media
/// tab would suddenly land somewhere else.
///
/// This draws nothing and does nothing. It exists so focus has a home on a
/// screen that is between states, and it goes away with the state that needed
/// it, by which time there is real content to take focus.
extension View {
    func mediaFocusAnchor() -> some View {
        #if os(tvOS)
        overlay(alignment: .center) {
            Color.clear.frame(width: 1, height: 1).focusable()
        }
        #else
        self
        #endif
    }
}

struct MediaChromeSurface: ViewModifier {
    var focused = false
    var prominent = false
    /// A field the viewer types into. It marks focus with its edge only: filling
    /// it would put dark text on a light field mid-sentence, which is the same
    /// jarring inversion this is all here to remove.
    var outline = false
    var radius: CGFloat = 12
    #if os(tvOS)
    /// Inside a `TVSelectable`, which leaves the light to this surface.
    @Environment(\.lineupTVSelectableFocused) private var heldFocused
    private var lit: Bool { focused || heldFocused }
    #else
    private var lit: Bool { focused }
    #endif

    // The search field and the rest of the media chrome sit on the same glass
    // as the player's controls and the Account tab. A prominent control is the
    // exception: it is a call to action and stays filled, because glass is a
    // surface to read through and that one is meant to be looked at.
    @ViewBuilder
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        if filled {
            content
                .foregroundStyle(LineupPresentationStyle.ground)
                .background(LineupPresentationStyle.text, in: shape)
                #if os(tvOS)
                // White already, so it comes up to full white with the remote.
                .brightness(lit ? 0.18 : 0)
                #endif
                .animation(.spring(response: 0.22, dampingFraction: 0.8), value: lit)
        } else {
            content
                .foregroundStyle(LineupPresentationStyle.text)
                .lineupLiquidGlass(shape, fallback: LineupPresentationStyle.card, border: border)
                .lineupFocusLayer(lit, in: shape)
                .animation(.spring(response: 0.22, dampingFraction: 0.8), value: lit)
        }
    }

    // Focus lights the glass. Only a deliberate call to action fills, and it
    // fills whether or not it happens to be focused, so focus never turns a
    // control into a pale slab.
    private var filled: Bool { !outline && prominent }

    // Constant: a control must look the same whether or not it holds focus.
    private var border: Color { prominent ? .clear : LineupStyle.line }
}

/// The same surface, reading focus from the button wrapped around it rather
/// than being told. A Menu's label cannot read focus this way, so the two menus
/// carry their own focus binding instead.
struct MediaChromeFocus: ViewModifier {
    @Environment(\.isFocused) private var focused
    var prominent = false

    func body(content: Content) -> some View {
        content
            .modifier(MediaChromeSurface(focused: focused, prominent: prominent))
            .scaleEffect(focused ? LineupStyle.controlLift : 1)
            .animation(.spring(response: 0.22, dampingFraction: 0.8), value: focused)
    }
}

/// Padded chrome -- Add Shelf, See All, remove -- around a focusable button.
struct MediaChromeLabel<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(.horizontal, 12).padding(.vertical, 7)
            .modifier(MediaChromeFocus())
    }
}

// MARK: - The stream list
