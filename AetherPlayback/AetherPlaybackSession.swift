import UIKit
import AVFoundation
import CoreMedia
import Combine
import AetherEngine

public enum AetherPlaybackPhase: Equatable { case idle, loading, buffering, playing, paused, ended, failed }

public struct AetherPlaybackTrack {
    public let id: Int
    public let title: String
    /// The track's language code, where the file says.
    public let language: String?

    public init(id: Int, title: String, language: String? = nil) {
        self.id = id
        self.title = title
        self.language = language
    }
}

/// A dynamic-framework boundary keeps Aether's FFmpeg references bound to its
/// own dylibs when Lineup also links the FFmpeg bundled inside TVVLCKit.
/// No Aether or FFmpeg types cross this public interface.
@MainActor
public final class AetherPlaybackSession {
    let engine: AetherEngine
    private let canvas: AetherPlaybackCanvas
    private var subscriptions = Set<AnyCancellable>()
    private var loadTask: Task<Void, Never>?
    private var seekTask: Task<Void, Never>?
    private var pendingSeek: Double?
    private var generation = UUID()
    private var loading = false
    private var wantsToPlay = false
    private var playbackSpeed = 1.0
    private var failure: String?
    private var level: Float = 1
    private var muted = false
    private var initialPosition: Double = 0
    private var sourceSeekableAtLoad: Bool?
    private var liveSource = false
    private var subtitleDelay: Double = 0
    private var soundWatch: AetherSoundWatch?
    private var soundTask: Task<Void, Never>?
    private var soundRepair: Task<Void, Never>?
    private var startTask: Task<Void, Never>?
    private var notes: [String] = []
    public private(set) var isOpen = false
    /// A User-Agent for every request the engine makes for the next load --
    /// its own fetches and, on native HLS, the AVURLAsset's. Nil or empty is
    /// the engine's own.
    public var userAgent: String?
    private var probedVideoSize: CGSize = .zero
    public var videoSize: CGSize {
        let current = engine.softwareDisplaySize ?? engine.currentAVPlayerItem?.presentationSize ?? .zero
        return current.width > 0 && current.height > 0 ? current : probedVideoSize
    }
    public var displayedPictureSize: CGSize {
        if let layer = engine.nativePlayerLayer { return layer.videoRect.size }
        return engine.softwareDisplaySize ?? .zero
    }
    public var surface: UIView { canvas }
    public var isNativeVideo: Bool { engine.nativePlayerLayer != nil }
    public var chapters: [(start: Double, title: String?)] {
        guard isOpen, !liveSource else { return [] }
        return engine.mediaChapters.map { ($0.startSeconds, $0.name) }
    }
    public var forwardBufferSeconds: Double? {
        if let software = engine.liveTelemetry?.forwardBufferSeconds { return software }
        guard let item = engine.currentAVPlayerItem else { return nil }
        let current = item.currentTime().seconds
        guard current.isFinite else { return nil }
        for value in item.loadedTimeRanges {
            let range = value.timeRangeValue
            let start = range.start.seconds
            let end = start + range.duration.seconds
            if start.isFinite, end.isFinite, current >= start - 0.5, current <= end {
                return max(0, end - current)
            }
        }
        return nil
    }
    public var droppedFrames: Int? { engine.liveTelemetry?.droppedFrameCount }
    public var networkMbps: Double? { engine.liveTelemetry?.networkThroughputMbps }

    public func setPlaybackSpeed(_ rate: Double) {
        playbackSpeed = rate
        if isOpen, !loading { engine.setRate(Float(rate)) }
    }
    public func setVideoFill(_ fills: Bool) { engine.videoGravity = fills ? .resizeAspectFill : .resizeAspect }
    public func setVideoGravity(_ gravity: AVLayerVideoGravity) { engine.videoGravity = gravity }
    public func setSubtitlesAtTop(_ top: Bool) {
        canvas.subtitlesAtTop = top
        canvas.setNeedsLayout()
    }
    public var mediaInfo: PlaybackMediaInfo {
        guard isOpen, !loading, hasPicture else { return PlaybackMediaInfo() }
        let range: String?
        switch engine.sourceVideoFormat {
        case .sdr: range = nil
        case .hdr10: range = "HDR10"
        case .hdr10Plus: range = "HDR10+"
        case .hlg: range = "HLG"
        case .dolbyVision: range = "Dolby Vision"
        @unknown default: range = nil
        }
        let audio = engine.audioTracks.first { $0.id == engine.activeAudioTrackIndex }
        return PlaybackMediaInfo(dynamicRange: range, videoCodec: engine.sourceVideoCodecName,
            frameRate: engine.sourceVideoFrameRate, audioCodec: audio?.codec, audioProfile: audio?.profile,
            audioChannels: audio?.channels, audioLayout: audio?.channelLayout,
            isDolbyAtmos: audio?.isAtmos == true)
    }
    #if os(iOS)
    private lazy var pip = AetherPictureInPicture(session: self)
    private var restoringForeground = false
    public var onPictureInPictureChange: ((Bool) -> Void)?
    public var onPictureInPictureClosed: (() -> Void)?
    public var onPictureInPictureTransportChange: ((Bool) -> Void)?
    public var pictureInPicturePossible: Bool { pip.isPossible }
    public var pictureInPictureActive: Bool { pip.isActuallyActive }
    public var pictureInPictureRoute: String? {
        if engine.nativePlayerLayer != nil { return "Native" }
        if engine.softwarePiPSource != nil { return "Sample buffer" }
        return nil
    }
    public func togglePictureInPicture() { pip.toggle() }
    /// Whether leaving the app hands this picture to the system window.
    public var startsPictureInPictureAutomatically: Bool {
        get { pip.automatic }
        set { pip.automatic = newValue }
    }
    public func refreshPictureInPicture() { pip.refresh() }
    public func stopPictureInPicture() { pip.stop() }
    func pictureInPictureTransportChanged(playing: Bool) {
        wantsToPlay = playing
        onPictureInPictureTransportChange?(playing)
    }
    public func restoreForegroundVideo() {
        guard engine.needsForegroundVideoRestore, isOpen, !loading, !restoringForeground else { return }
        restoringForeground = true
        let token = generation
        loadTask?.cancel()
        loadTask = Task { [weak self] in
            guard let self, self.generation == token else { return }
            defer { if self.generation == token { self.restoringForeground = false } }
            do {
                try await self.engine.reloadAtCurrentPosition()
                guard self.generation == token, !Task.isCancelled else { return }
                self.applyNativeTextStyleRules()
                if self.wantsToPlay { self.engine.play() } else { self.engine.pause() }
            } catch is CancellationError {} catch {
                guard self.generation == token, !Task.isCancelled else { return }
                self.failure = error.localizedDescription
            }
        }
    }
    #endif

    public init() throws {
        engine = try AetherEngine()
        canvas = AetherPlaybackCanvas(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080))
        canvas.backgroundColor = .black
        engine.bind(view: canvas.picture)
        engine.videoGravity = .resizeAspect
        #if os(iOS)
        engine.backgroundPlaybackEnabled = true
        #endif
        // A custom transport owns Now Playing through the engine's session,
        // never by writing MPNowPlayingInfoCenter directly on tvOS 26.
        // A live source reset (HLS discontinuity, ad splice, or upstream
        // timestamp wrap) is not a fatal disconnect: clear stale subtitle cues
        // and let AetherEngine recover in place without tearing down playback.
        engine.liveSourceReset.receive(on: DispatchQueue.main).sink { [weak self] in
            guard let self, self.isOpen else { return }
            self.canvas.display(cues: [], at: 0, videoSize: self.videoSize)
        }.store(in: &subscriptions)
        Publishers.CombineLatest(engine.clock.$sourceTime, engine.$subtitleCues)
            .filter { _, cues in !cues.isEmpty }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _, _ in
                guard let self, self.isOpen, !self.loading else { return }
                // Read the current session after the queue hop; queued cues
                // from a stopped/replaced source must not reappear.
                let subtitleTime = self.engine.sourceTime - self.subtitleDelay
                self.canvas.display(cues: self.engine.subtitleCues, at: subtitleTime,
                                    videoSize: self.videoSize)
            }.store(in: &subscriptions)
        engine.$subtitleCues
            .filter(\.isEmpty)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.canvas.display(cues: [], at: 0, videoSize: self.videoSize)
            }.store(in: &subscriptions)
    }

    deinit {
        loadTask?.cancel()
        seekTask?.cancel()
        startTask?.cancel()
        soundTask?.cancel()
        soundRepair?.cancel()
        // Aether's stop tears down its decode work asynchronously. Keep that
        // operation on its main actor without blocking a tab transition.
        let retained = engine
        Task { @MainActor in retained.stop() }
    }

    public var phase: AetherPlaybackPhase {
        if failure != nil { return .failed }
        guard isOpen else { return .idle }
        if loading { return .loading }
        switch engine.state {
        case .idle: return .idle
        case .loading: return .loading
        case .playing: return engine.isBuffering ? .buffering : .playing
        case .paused: return .paused
        case .seeking: return wantsToPlay ? .buffering : .paused
        case .ended: return .ended
        case .error: return .failed
        }
    }
    public var errorMessage: String? {
        if let failure { return failure }
        if case .error(let message) = engine.state { return message }
        return nil
    }
    public var isPlaying: Bool { wantsToPlay && (phase == .playing || phase == .buffering) }
    public var hasPicture: Bool { isOpen && !loading && engine.hasFirstFrameReadyForDisplay }
    public var duration: Double { engine.duration.isFinite ? max(0, engine.duration) : 0 }
    public var position: Double {
        if loading { return initialPosition }
        let time = engine.seekTarget ?? engine.currentTime
        return time.isFinite ? max(0, time) : 0
    }
    public var canSeek: Bool {
        if engine.canSeek { return true }
        // Aether's software audio-track rebuild can clear isSourceSeekable
        // without probing the same source again. Retain the measured capability
        // for this load, while honoring readiness, failures and forward-only/live
        // sources. The engine's seek implementation accepts the retained source.
        return isOpen && !liveSource && sourceSeekableAtLoad == true
            && engine.isSourceSeekable == nil && engine.videoRoute == .software
            && engine.isSessionReady && duration > 0
            && (phase == .playing || phase == .paused || phase == .buffering)
    }
    public var bytesReceived: Int? {
        if let value = engine.liveTelemetry?.demuxerBytesFetched {
            return Int(clamping: value)
        }
        if let events = engine.currentAVPlayerItem?.accessLog()?.events, !events.isEmpty {
            let total = events.reduce(Int64(0)) { $0 &+ max(0, $1.numberOfBytesTransferred) }
            if total > 0 { return Int(clamping: total) }
        }
        return nil
    }
    public var volume: Float {
        get { level }
        set { level = min(max(newValue, 0), 1); applyVolume() }
    }
    public var isMuted: Bool {
        get { muted }
        set { muted = newValue; applyVolume() }
    }
    private func applyVolume() { engine.volume = muted ? 0 : level }

    public var subtitles: [AetherPlaybackTrack] {
        engine.subtitleTracks.map { .init(id: $0.id, title: Self.title($0, fallback: "Subtitle"), language: $0.language) }
    }
    public var selectedSubtitleIndex: Int? { engine.activeSubtitleTrackIndex }
    public var audioTracks: [AetherPlaybackTrack] {
        engine.audioTracks.map { .init(id: $0.id, title: Self.title($0, fallback: "Audio"), language: $0.language) }
    }
    public var selectedAudioIndex: Int? { engine.activeAudioTrackIndex }
    private static func title(_ track: TrackInfo, fallback: String) -> String {
        let name = track.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let language = track.language.flatMap { Locale.current.localizedString(forLanguageCode: $0) ?? $0 }
        let title = [name.isEmpty ? nil : name, language, track.codec.uppercased()]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        return title.isEmpty ? "\(fallback) \(track.id)" : title
    }

    public func load(url: URL, startPosition: Double?, isLive: Bool, expectedDuration: Double?, primary: Bool, matchContent: Bool,
                     preferredSubtitleLanguages: [String] = [],
                     preferredAudioLanguages: [String] = ["en", "eng"], requireNativeVideo: Bool = false,
                     steadyStart: Bool = true) {
        stop()
        let token = generation
        isOpen = true
        loading = true
        liveSource = isLive
        initialPosition = startPosition ?? 0
        wantsToPlay = true
        #if os(iOS)
        engine.ownsVideoNowPlayingSession = primary
        #else
        engine.ownsVideoNowPlayingSession = primary && matchContent
        #endif
        var options = LoadOptions()
        options.isLive = isLive
        options.autoplay = false
        // A channel's first two seconds are enough to start on. The engine
        // otherwise waits for a second keyframe, several seconds away on
        // many channels. A steady start keeps that wait.
        if isLive, !steadyStart { options.liveStartupSingleSegmentMinimumSeconds = 2 }
        if requireNativeVideo { options.escalatesToSoftwarePath = false }
        #if targetEnvironment(simulator)
        // The simulator lacks the hardware decoder used on an Apple device.
        // Live H.264 otherwise stays on a native path that cannot show frames.
        options.preferredDecodePath = .software
        #endif
        options.preferredAudioLanguages = preferredAudioLanguages
        options.preferredSubtitleLanguages = preferredSubtitleLanguages
        if let agent = userAgent?.trimmingCharacters(in: .whitespacesAndNewlines), !agent.isEmpty {
            options.httpHeaders["User-Agent"] = agent
        }
        options.declaredDurationSeconds = expectedDuration
        options.suppressDisplayCriteria = !matchContent
        options.matchContentEnabled = matchContent
        options.sharedOutputRole = primary ? .primary : .secondary
        #if os(iOS)
        // Native PiP cannot see the host overlay; prepare subtitle renditions.
        options.prepareNativeSubtitles = true
        #endif
        // Lineup's provider-backed catch-up is shared by both players. Do not
        // silently enable a second DVR window with different pause semantics.
        options.dvrWindowSeconds = nil
        if isLive { watchStart(token, patient: steadyStart) }
        loadTask = Task { [weak self] in
            guard let self else { return }
            do {
                guard !Task.isCancelled, self.generation == token else { return }
                let probe = try await self.engine.load(url: url, startPosition: startPosition, options: options)
                guard !Task.isCancelled, self.generation == token else { return }
                if requireNativeVideo, !self.isNativeVideo {
                    self.isOpen = false
                    self.engine.stop()
                    throw NSError(domain: "Lineup.NativeCompatibility", code: 1, userInfo: [NSLocalizedDescriptionKey:
                        "This source needs a decoder Apple’s native player cannot use. Enable compatibility fallback or choose AetherEngine."])
                }
                // load() awaits the engine's audio-category declaration. Bare
                // AVPlayerLayer hosts activate it before starting transport.
                try await AetherAudioActivation.shared.activate()
                guard !Task.isCancelled, self.generation == token else { return }
                self.probedVideoSize = probe.map { CGSize(width: Int($0.videoWidth), height: Int($0.videoHeight)) }
                    ?? self.engine.softwareDisplaySize ?? self.engine.currentAVPlayerItem?.presentationSize ?? .zero
                self.loading = false
                self.sourceSeekableAtLoad = self.engine.isSourceSeekable
                self.applyVolume()
                self.applyNativeTextStyleRules()
                if self.wantsToPlay { self.engine.play() } else { self.engine.pause() }
                self.engine.setRate(Float(self.playbackSpeed))
                #if os(iOS)
                self.pip.refresh()
                #endif
                if isLive { self.watchSound(token) }
            } catch is CancellationError {
                // A newer tune or stop owns the session now.
            } catch {
                guard self.generation == token, !Task.isCancelled else { return }
                self.loading = false
                self.failure = error.localizedDescription
            }
        }
    }

    public func play() { wantsToPlay = true; if !loading { engine.play() } }
    public func pause() { wantsToPlay = false; engine.pause() }
    public func stop() {
        #if os(iOS)
        pip.stop()
        restoringForeground = false
        #endif
        generation = UUID()
        loadTask?.cancel(); loadTask = nil
        seekTask?.cancel(); seekTask = nil
        startTask?.cancel(); startTask = nil
        soundTask?.cancel(); soundTask = nil
        soundRepair?.cancel(); soundRepair = nil
        if let summary = soundWatch?.summary { notes.append(summary) }
        soundWatch = nil
        pendingSeek = nil
        isOpen = false
        loading = false
        wantsToPlay = false
        failure = nil
        sourceSeekableAtLoad = nil
        liveSource = false
        probedVideoSize = .zero
        engine.stop()
        canvas.display(cues: [], at: 0, videoSize: .zero)
    }
    /// What was done about a channel's start and its sound since this was last
    /// asked, for the playback log.
    public func takeNotes() -> [String] {
        defer { notes = [] }
        return notes
    }

    /// Whether the picture is running, rather than held on its first frame.
    public var isMoving: Bool { engine.playbackPhase == .playing }

    /// Sees a channel from its first frame to moving. A minute is longer than
    /// any channel is waited for.
    private func watchStart(_ token: UUID, patient: Bool) {
        let start = AetherLiveStart(engine: engine, patient: patient)
        startTask = Task { [weak self] in
            for _ in 0..<600 {
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                guard let self, self.generation == token else { return }
                // Paused before it moved: how long it stands still is up to the viewer.
                guard self.loading || self.wantsToPlay else { return }
                let done = await start.look(ready: !self.loading)
                guard self.generation == token else { return }
                if done {
                    if let note = start.note { self.notes.append(note) }
                    return
                }
            }
        }
    }

    /// Checks a channel's sound against its picture for as long as it is open.
    private func watchSound(_ token: UUID) {
        soundWatch = AetherSoundWatch(engine: engine)
        soundTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
                guard let self, self.generation == token else { return }
                self.checkSound(token)
            }
        }
    }

    private func checkSound(_ token: UUID) {
        guard let soundWatch, isOpen, !loading, soundRepair == nil else { return }
        if soundWatch.uncheckable() {
            notes.append("This channel's sound is converted as it plays, so its timing can't be checked")
        }
        guard let repair = soundWatch.check(audible: soundCanBeRepaired) else { return }
        soundRepair = Task { [weak self] in
            defer { if let self, self.generation == token { self.soundRepair = nil } }
            switch repair {
            case .realign(let lead):
                guard await soundWatch.realign(), let self, self.generation == token else { return }
                self.notes.append(String(format: "The sound had got %.2f s ahead of the picture. Put back in step", lead))
            case .reopen:
                self?.notes.append("The channel's clock broke and took the sound with it. Opening it again")
                do {
                    try await soundWatch.reopen()
                } catch is CancellationError { return } catch {
                    guard let self, self.generation == token, !Task.isCancelled else { return }
                    // The player reconnects from here, as for any lost channel.
                    self.failure = error.localizedDescription
                    return
                }
            }
            guard let self, self.generation == token, !Task.isCancelled else { return }
            if self.wantsToPlay { self.engine.play() } else { self.engine.pause() }
        }
    }

    /// A repair costs a flicker, so it waits until the channel is playing
    /// where someone can see and hear it.
    private var soundCanBeRepaired: Bool {
        guard phase == .playing, wantsToPlay, !muted, level > 0, seekTask == nil else { return false }
        #if os(iOS)
        guard !restoringForeground, engine.currentAVPlayer?.isExternalPlaybackActive != true else { return false }
        if pip.isActuallyActive { return true }
        #endif
        return UIApplication.shared.applicationState == .active
    }

    /// An already-running seek can accept its final replacement target even
    /// while the decoder temporarily reports that it is repositioning.
    public var canAcceptSeek: Bool { canSeek || (isOpen && seekTask != nil) }

    public func seek(to seconds: Double) {
        guard seconds.isFinite, canAcceptSeek else { return }
        pendingSeek = seconds
        guard seekTask == nil else { return }
        let token = generation
        seekTask = Task { [weak self] in
            guard let self, self.generation == token, !Task.isCancelled else { return }
            // Keep one seek in flight and replace queued previews with the
            // newest target. Cancelling a Task does not guarantee that an
            // already-running decoder seek stops before the next one starts.
            while let target = self.pendingSeek {
                self.pendingSeek = nil
                await self.engine.seek(to: target)
                guard self.generation == token, !Task.isCancelled else { return }
                if !self.wantsToPlay { self.engine.pause() }
                else if self.pendingSeek == nil { self.engine.play() }
            }
            self.seekTask = nil
        }
    }
    public func selectSubtitle(index: Int?) {
        if let index { engine.selectSubtitleTrack(index: index) } else { engine.clearSubtitle() }
        applyNativeTextStyleRules()
    }
    /// Full custom subtitle styling passed from Playback Settings.
    public struct SubtitleAppearance: Equatable, Sendable {
        public var scale: Double
        public var font: String
        public var color: String
        public var backgroundStyle: String
        public var edge: String
        public var bold: Bool
        public var position: String
        public var customStyle: Bool
        public var delay: Double

        public init(scale: Double = 1.0,
                    font: String = "default",
                    color: String = "white",
                    backgroundStyle: String = "none",
                    edge: String = "outline",
                    bold: Bool = false,
                    position: String = "bottom",
                    customStyle: Bool = false,
                    delay: Double = 0) {
            self.scale = scale
            self.font = font
            self.color = color
            self.backgroundStyle = backgroundStyle
            self.edge = edge
            self.bold = bold
            self.position = position
            self.customStyle = customStyle
            self.delay = delay
        }
    }

    /// Host text appearance changes in place. Bitmap subtitles retain their art.
    /// Native PiP renditions keep their original appearance and timing.
    public func configureSubtitles(scale: Double, background: Bool, delay: Double) {
        configureSubtitles(SubtitleAppearance(
            scale: scale,
            backgroundStyle: background ? "semiTransparent" : "none",
            edge: "outline",
            position: canvas.subtitlesAtTop ? "top" : "bottom",
            customStyle: background || abs(scale - 1.0) > 0.01,
            delay: delay
        ))
    }

    public func configureSubtitles(_ appearance: SubtitleAppearance) {
        subtitleDelay = appearance.delay.isFinite ? min(30, max(-30, appearance.delay)) : 0
        var clamped = appearance
        clamped.scale = appearance.scale.isFinite ? min(1.5, max(0.8, appearance.scale)) : 1
        clamped.delay = subtitleDelay
        canvas.subtitleAppearance = clamped
        canvas.subtitleScale = CGFloat(clamped.scale)
        canvas.subtitleBackground = clamped.backgroundStyle != "none"
        canvas.subtitlesAtTop = clamped.position == "top"
        engine.setSoftwareSubtitleDelay(subtitleDelay)
        applyNativeTextStyleRules()
        canvas.applyShadowToLabels()
        canvas.display(cues: engine.subtitleCues, at: engine.sourceTime - subtitleDelay, videoSize: videoSize)
        canvas.setNeedsLayout()
        canvas.layoutIfNeeded()
    }

    /// Applies custom subtitle styling to AVPlayer's native caption renderer
    /// whenever AetherEngine plays through an AVPlayerItem (HLS / MP4 / native
    /// subtitle renditions). When `customStyle` is false, clears rules so iOS
    /// System Caption Settings apply.
    private func applyNativeTextStyleRules() {
        guard let item = engine.currentAVPlayerItem else { return }
        let appearance = canvas.subtitleAppearance
        guard appearance.customStyle else {
            item.textStyleRules = nil
            return
        }
        let fg: [NSNumber]
        switch appearance.color {
        case "yellow": fg = [1.0, 1.0, 0.90, 0.25]
        case "cyan": fg = [1.0, 0.25, 0.92, 1.0]
        case "green": fg = [1.0, 0.35, 0.96, 0.45]
        default: fg = [1.0, 1.0, 1.0, 1.0]
        }
        let bg: [NSNumber]
        switch appearance.backgroundStyle {
        case "solid": bg = [1.0, 0.0, 0.0, 0.0]
        case "semiTransparent": bg = [0.72, 0.0, 0.0, 0.0]
        default: bg = [0.0, 0.0, 0.0, 0.0]
        }
        let edge: CFString
        switch appearance.edge {
        case "none": edge = kCMTextMarkupCharacterEdgeStyle_None
        case "shadow": edge = kCMTextMarkupCharacterEdgeStyle_DropShadow
        default: edge = kCMTextMarkupCharacterEdgeStyle_Uniform
        }
        var attrs: [String: Any] = [
            kCMTextMarkupAttribute_ForegroundColorARGB as String: fg,
            kCMTextMarkupAttribute_BackgroundColorARGB as String: bg,
            kCMTextMarkupAttribute_CharacterBackgroundColorARGB as String: bg,
            kCMTextMarkupAttribute_RelativeFontSize as String: NSNumber(value: 100.0 * appearance.scale),
            kCMTextMarkupAttribute_BoldStyle as String: NSNumber(value: appearance.bold),
            kCMTextMarkupAttribute_CharacterEdgeStyle as String: edge as String
        ]
        switch appearance.font {
        case "rounded":
            attrs[kCMTextMarkupAttribute_GenericFontFamilyName as String] = kCMTextMarkupGenericFontName_ProportionalSansSerif as String
            attrs[kCMTextMarkupAttribute_FontFamilyName as String] = "SF Pro Rounded"
        case "serif":
            attrs[kCMTextMarkupAttribute_GenericFontFamilyName as String] = kCMTextMarkupGenericFontName_ProportionalSerif as String
        case "monospaced":
            attrs[kCMTextMarkupAttribute_GenericFontFamilyName as String] = kCMTextMarkupGenericFontName_Monospace as String
        default:
            attrs[kCMTextMarkupAttribute_GenericFontFamilyName as String] = kCMTextMarkupGenericFontName_ProportionalSansSerif as String
        }
        let positionPercent: Double
        switch appearance.position {
        case "top": positionPercent = 10.0
        case "lower": positionPercent = 96.0
        default: positionPercent = 85.0
        }
        attrs[kCMTextMarkupAttribute_OrthogonalLinePositionPercentageRelativeToWritingDirection as String] = NSNumber(value: positionPercent)
        if let rule = AVTextStyleRule(textMarkupAttributes: attrs) {
            item.textStyleRules = [rule]
        }
    }
    /// Mid-session sidecars are foreground tracks in the pinned engine. This
    /// does not reload the video or change native PiP's subtitle renditions.
    public func addSubtitle(url: URL, title: String, language: String) -> Int {
        let info = engine.addExternalSubtitleTrack(.init(url: url, name: title, language: language, formatHint: "srt"))
        engine.selectSubtitleTrack(index: info.id)
        return info.id
    }
    public func selectAudio(index: Int) { engine.selectAudioTrack(index: index) }

    /// The picture on screen now, for reading what it shows (Auto Sync's
    /// scoreboard): the software renderer's own frame. Nil on a route
    /// AVPlayer draws, whose item `currentPlayerItem` reads instead.
    public func displayedFrame() -> CVPixelBuffer? {
        guard engine.videoRoute == .software, let layer = engine.softwarePiPSource?.layer else { return nil }
        return layer.sampleBufferRenderer.displayedPixelBuffer()
    }

    /// The item AVPlayer is drawing, on the routes it draws.
    public var currentPlayerItem: AVPlayerItem? { engine.currentAVPlayerItem }

    public static func openSourceNotices() -> String {
        guard let directory = Bundle(for: AetherPlaybackSession.self).resourceURL?
            .appendingPathComponent("AetherLicenses"),
              let files = try? FileManager.default.contentsOfDirectory(at: directory,
                  includingPropertiesForKeys: nil) else { return "Playback acknowledgements are unavailable." }
        let ordered = files.filter { $0.pathExtension == "txt" }.sorted {
            if $0.lastPathComponent == "README.txt" { return true }
            if $1.lastPathComponent == "README.txt" { return false }
            return $0.lastPathComponent < $1.lastPathComponent
        }
        return ordered.compactMap { file -> String? in
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { return nil }
            return file.lastPathComponent + "\n\n" + text
        }.joined(separator: "\n\n────────────────────────\n\n")
    }
}

private actor AetherAudioActivation {
    static let shared = AetherAudioActivation()
    func activate() throws {
        let session = AVAudioSession.sharedInstance()
        if session.category != .playback || session.mode != .moviePlayback {
            try session.setCategory(.playback, mode: .moviePlayback)
        }
        try session.setActive(true)
    }
}

/// Text and bitmap subtitles ride inside the retained video surface, so they
/// follow preview/full-screen handoffs and Multiview transforms with the video.
@MainActor
private final class AetherPlaybackCanvas: UIView {
    let picture = AetherPlayerView(frame: .zero)
    private var cues: [SubtitleCue] = []
    private var videoSize: CGSize = .zero
    var subtitlesAtTop = false
    var subtitleScale: CGFloat = 1
    var subtitleBackground = false
    var subtitleAppearance = AetherPlaybackSession.SubtitleAppearance()

    func applyShadowToLabels() {
        let usesShadow = subtitleAppearance.edge == "shadow"
        for view in subviews where view !== picture {
            guard let label = view as? UILabel else { continue }
            label.layer.shadowColor = UIColor.black.cgColor
            label.layer.shadowOpacity = usesShadow ? 1 : 0
            label.layer.shadowRadius = usesShadow ? 3 : 0
            label.layer.shadowOffset = usesShadow ? CGSize(width: 0, height: 2) : .zero
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        addSubview(picture)
    }
    required init?(coder: NSCoder) { nil }

    func display(cues: [SubtitleCue], at time: Double, videoSize: CGSize) {
        let active = cues.filter { $0.startTime <= time && time < $0.endTime }
        guard !Self.sameCues(active, self.cues) || self.videoSize != videoSize else { return }
        self.cues = active
        self.videoSize = videoSize
        subviews.filter { $0 !== picture }.forEach { $0.removeFromSuperview() }
        for cue in active {
            if case .image(let image) = cue.body {
                let view = UIImageView(image: UIImage(cgImage: image.cgImage))
                view.contentMode = .scaleToFill
                addSubview(view)
            } else {
                let label = UILabel()
                label.numberOfLines = 0
                let column = ((cue.placement?.alignment ?? 2) - 1) % 3
                label.textAlignment = column == 0 ? .left : column == 2 ? .right : .center
                label.attributedText = Self.styledText(cue, appearance: subtitleAppearance)
                let usesShadow = subtitleAppearance.edge == "shadow"
                label.layer.shadowColor = UIColor.black.cgColor
                label.layer.shadowOpacity = usesShadow ? 1 : 0
                label.layer.shadowRadius = usesShadow ? 3 : 0
                label.layer.shadowOffset = usesShadow ? CGSize(width: 0, height: 2) : .zero
                addSubview(label)
            }
        }
        setNeedsLayout()
    }

    private static func sameCues(_ lhs: [SubtitleCue], _ rhs: [SubtitleCue]) -> Bool {
        guard lhs.count == rhs.count else { return false }
        return zip(lhs, rhs).allSatisfy { a, b in
            guard a == b, a.placement == b.placement else { return false }
            switch (a.body, b.body) {
            case (.text(let x), .text(let y)): return x == y
            case (.richText(let x), .richText(let y)): return x == y
            case (.image(let x), .image(let y)):
                return x.cgImage === y.cgImage && x.position == y.position && x.canvasSize == y.canvasSize
            default: return false
            }
        }
    }

    private static func subtitleFont(size: CGFloat, appearance: AetherPlaybackSession.SubtitleAppearance) -> UIFont {
        let weight: UIFont.Weight = appearance.bold ? .bold : .semibold
        switch appearance.font {
        case "rounded":
            let base = UIFont.systemFont(ofSize: size, weight: weight)
            if let descriptor = base.fontDescriptor.withDesign(.rounded) {
                return UIFont(descriptor: descriptor, size: size)
            }
            return base
        case "serif":
            let base = UIFont.systemFont(ofSize: size, weight: weight)
            if let descriptor = base.fontDescriptor.withDesign(.serif) {
                return UIFont(descriptor: descriptor, size: size)
            }
            return base
        case "monospaced":
            return UIFont.monospacedSystemFont(ofSize: size, weight: weight)
        default:
            return UIFont.systemFont(ofSize: size, weight: weight)
        }
    }

    private static func subtitleTextColor(for name: String) -> UIColor {
        switch name {
        case "yellow": return UIColor(red: 1.0, green: 0.90, blue: 0.25, alpha: 1.0)
        case "cyan": return UIColor(red: 0.25, green: 0.92, blue: 1.0, alpha: 1.0)
        case "green": return UIColor(red: 0.35, green: 0.96, blue: 0.45, alpha: 1.0)
        default: return .white
        }
    }

    private static func subtitleBackgroundColor(for style: String) -> UIColor? {
        switch style {
        case "solid": return .black
        case "semiTransparent": return UIColor.black.withAlphaComponent(0.72)
        default: return nil
        }
    }

    private static func styledText(_ cue: SubtitleCue, scale: CGFloat = 1,
                                   appearance: AetherPlaybackSession.SubtitleAppearance = .init()) -> NSAttributedString {
        let textColor = subtitleTextColor(for: appearance.color)
        var base: [NSAttributedString.Key: Any] = [
            .font: subtitleFont(size: 42 * scale, appearance: appearance),
            .foregroundColor: textColor
        ]
        if appearance.edge == "outline" {
            base[.strokeColor] = UIColor.black
            base[.strokeWidth] = -3.5
        }
        guard case .richText(let runs) = cue.body else {
            return NSAttributedString(string: cue.text ?? "", attributes: base)
        }
        let hasCustomColor = appearance.color != "white"
        let hasCustomFont = appearance.font != "default"
        let text = NSMutableAttributedString(string: "")
        for run in runs {
            var attributes = base
            let size = CGFloat(min(max(run.fontSize ?? 42, 20), 84)) * scale
            let font: UIFont
            if hasCustomFont {
                font = subtitleFont(size: size, appearance: appearance)
            } else {
                font = run.fontName.flatMap { UIFont(name: $0, size: size) }
                    ?? subtitleFont(size: size, appearance: appearance)
            }
            var traits = font.fontDescriptor.symbolicTraits
            if run.isBold || appearance.bold { traits.insert(.traitBold) }
            if run.isItalic { traits.insert(.traitItalic) }
            attributes[.font] = font.fontDescriptor.withSymbolicTraits(traits).map { UIFont(descriptor: $0, size: size) } ?? font
            if hasCustomColor {
                attributes[.foregroundColor] = textColor
            } else if let color = run.color {
                attributes[.foregroundColor] = UIColor(red: CGFloat(color.r) / 255, green: CGFloat(color.g) / 255,
                                                       blue: CGFloat(color.b) / 255, alpha: 1)
            }
            if run.isUnderlined { attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue }
            if run.isStruckThrough { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            text.append(NSAttributedString(string: run.text, attributes: attributes))
        }
        return text
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        picture.frame = bounds
        let video = videoSize.width > 0 && videoSize.height > 0
            ? AVMakeRect(aspectRatio: videoSize, insideRect: bounds) : bounds
        let bottomInset: CGFloat = subtitleAppearance.position == "lower" ? 14 : 46
        var bottom = video.maxY - bottomInset
        var top = video.minY + 42
        for (cue, view) in zip(cues.reversed(), subviews.dropFirst().reversed()) {
            if let label = view as? UILabel {
                let text = NSMutableAttributedString(attributedString:
                    Self.styledText(cue, scale: max(12.0 / 42.0, bounds.width / 1920) * subtitleScale,
                                    appearance: subtitleAppearance))
                if let bg = Self.subtitleBackgroundColor(for: subtitleAppearance.backgroundStyle) {
                    text.addAttribute(.backgroundColor, value: bg,
                                      range: NSRange(location: 0, length: text.length))
                }
                label.attributedText = text
            }
            if case .image(let image) = cue.body {
                let canvas = image.canvasSize.width > 0 ? image.canvasSize : video.size
                let scale = canvas.width > 0 ? video.width / canvas.width : 1
                let canvasFrame = CGRect(x: video.minX, y: video.midY - canvas.height * scale / 2,
                                         width: canvas.width * scale, height: canvas.height * scale)
                view.frame = CGRect(x: canvasFrame.minX + image.position.minX * canvasFrame.width,
                    y: canvasFrame.minY + image.position.minY * canvasFrame.height,
                    width: image.position.width * canvasFrame.width, height: image.position.height * canvasFrame.height)
            } else {
                let size = view.sizeThatFits(CGSize(width: video.width * 0.9, height: video.height))
                let alignment = cue.placement?.alignment ?? (subtitlesAtTop ? 8 : 2)
                let column = (alignment - 1) % 3
                let row = (alignment - 1) / 3
                let anchor = cue.placement?.position.map {
                    CGPoint(x: video.minX + $0.x * video.width, y: video.minY + $0.y * video.height)
                } ?? CGPoint(x: column == 0 ? video.minX + 42 : column == 2 ? video.maxX - 42 : video.midX,
                             y: row == 2 ? (cue.placement == nil ? top : video.minY + 42) : row == 1 ? video.midY : bottom)
                let x = anchor.x - (column == 0 ? 0 : column == 2 ? size.width : size.width / 2)
                let y = anchor.y - (row == 2 ? 0 : row == 1 ? size.height / 2 : size.height)
                view.frame = CGRect(origin: CGPoint(x: x, y: y), size: size)
                if cue.placement == nil {
                    if subtitlesAtTop { top = y + size.height + 8 }
                    else { bottom = y - 8 }
                }
            }
        }
    }
}
