import SwiftUI

// MARK: - Playback Hub Root

struct MobilePlaybackHubPage: View {
    @Environment(MediaLibrary.self) private var media
    @AppStorage(MediaStreamRow.serverFormatKey) private var serverStreamFormat = true
    @AppStorage(MediaStreamRow.badgesAboveKey) private var badgesAbove = false
    @AppStorage(LineupExternalPlayer.storageKey) private var externalPlayerRaw = LineupExternalPlayer.builtIn.rawValue

    private static let cardFill = Color.white.opacity(0.075)
    private static let cardBorder = Color.white.opacity(0.09)

    var body: some View {
        let badges = StreamBadgeStore.shared.count
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                hubGroup
                streamsGroup(badges: badges)
            }
            .padding(.horizontal, LineupPanelStyle.margin)
            .padding(.top, 8)
            .padding(.bottom, 32)
        }
        .background { MobileSettingsBackdrop() }
        .lineupPresentation()
        .navigationTitle("Playback")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .mobileHideScrollEdges()
    }

    private var hubGroup: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        return VStack(spacing: 0) {
            NavigationLink {
                MobilePlayerEnginesSettingsView()
            } label: {
                hubRow(
                    title: "Player & engines",
                    subtitle: "VOD and Live TV engines, advanced options",
                    symbol: "cpu",
                    tint: LineupStyle.highlight
                )
            }
            .buttonStyle(.plain)

            hubDivider
            let activeExternal = LineupExternalPlayer(rawValue: externalPlayerRaw) ?? .builtIn
            NavigationLink {
                MobileExternalPlayerSettingsView()
            } label: {
                hubRow(
                    title: "External player",
                    subtitle: activeExternal == .builtIn
                        ? "Built-in · Open streams in Infuse, VLC, VidHub, or Outplayer"
                        : "\(activeExternal.title) · Picks up watch history on return",
                    symbol: "arrow.up.forward.app.fill",
                    tint: Color(red: 0.96, green: 0.56, blue: 0.22)
                )
            }
            .buttonStyle(.plain)

            hubDivider
            NavigationLink {
                MobileSubtitlesAudioSettingsView()
            } label: {
                hubRow(
                    title: "Subtitles & audio",
                    subtitle: "Default languages, subtitle style, OpenSubtitles",
                    symbol: "captions.bubble",
                    tint: Color(red: 0.24, green: 0.78, blue: 0.74)
                )
            }
            .buttonStyle(.plain)

            hubDivider
            NavigationLink {
                MobileWhileWatchingSettingsView().environment(media)
            } label: {
                hubRow(
                    title: "While watching",
                    subtitle: "Autoplay, Skip Intro, Continue Watching",
                    symbol: "forward.end",
                    tint: Color(red: 0.36, green: 0.64, blue: 1.0)
                )
            }
            .buttonStyle(.plain)

            hubDivider
            NavigationLink {
                MobileMultipleVersionsSettingsView()
            } label: {
                hubRow(
                    title: "Multiple versions",
                    subtitle: "Channel grouping, automatic version choice, shared progress",
                    symbol: "square.stack.3d.up",
                    tint: Color(red: 0.68, green: 0.46, blue: 0.98)
                )
            }
            .buttonStyle(.plain)
        }
        .background(Self.cardFill, in: shape)
        .overlay(shape.strokeBorder(Self.cardBorder, lineWidth: 1))
        .clipShape(shape)
    }

    private func streamsGroup(badges: Int) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        return VStack(alignment: .leading, spacing: 8) {
            Text("STREAMS")
                .font(.inter(11.5, .heavy)).tracking(0.75)
                .foregroundStyle(Color.white.opacity(0.62))
                .padding(.horizontal, 4)

            VStack(spacing: 0) {
                PlaybackToggleRow(
                    title: "Server's Stream Format",
                    symbol: "text.alignleft",
                    tint: Color(red: 0.24, green: 0.78, blue: 0.74),
                    isOn: $serverStreamFormat
                )
                PlaybackCardDivider(leading: 56)
                PlaybackToggleRow(
                    title: "Badges Above Stream Text",
                    symbol: "arrow.up.to.line",
                    tint: Color(red: 0.36, green: 0.64, blue: 1.0),
                    isOn: $badgesAbove
                )
                PlaybackCardDivider(leading: 56)
                NavigationLink {
                    StreamBadgeSettingsView()
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "tag.fill")
                            .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                            .foregroundStyle(Color(red: 0.96, green: 0.56, blue: 0.22))
                            .frame(width: 32, height: 32)
                            .background(Color(red: 0.96, green: 0.56, blue: 0.22).opacity(0.16),
                                        in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        Text("Stream Badges")
                            .font(.inter(15, .semibold))
                            .foregroundStyle(Color.white.opacity(0.94))
                        Spacer(minLength: 8)
                        if badges > 0 {
                            Text(badges.formatted())
                                .font(.inter(12.5, .semibold))
                                .foregroundStyle(Color.white.opacity(0.62))
                                .padding(.horizontal, 9).padding(.vertical, 4)
                                .background(Color.white.opacity(0.07), in: Capsule())
                        }
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11.5, weight: .bold, design: .rounded))
                            .foregroundStyle(Color.white.opacity(0.28))
                    }
                    .padding(.horizontal, 13).padding(.vertical, 11)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .background(Self.cardFill, in: shape)
            .overlay(shape.strokeBorder(Self.cardBorder, lineWidth: 1))
            .clipShape(shape)

            Text("Server's Stream Format uses the text from your AIOStreams formatter. Add packs in Stream Badges to show matching badges on each stream.")
                .font(.inter(12, .medium))
                .foregroundStyle(Color.white.opacity(0.46))
                .padding(.horizontal, 6)
        }
    }

    private func hubRow(title: String, subtitle: String, symbol: String, tint: Color) -> some View {
        HStack(spacing: 13) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .semibold, design: .rounded))
                .foregroundStyle(tint)
                .frame(width: 34, height: 34)
                .background(tint.opacity(0.15), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.inter(16, .semibold))
                    .foregroundStyle(Color.white.opacity(0.95))
                Text(subtitle)
                    .font(.inter(12.5, .medium))
                    .foregroundStyle(Color.white.opacity(0.50))
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .bold, design: .rounded))
                .foregroundStyle(Color.white.opacity(0.28))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 14)
        .contentShape(Rectangle())
    }

    private var hubDivider: some View {
        PlaybackCardDivider(leading: 60)
    }
}

// MARK: - Player & Engines

struct MobilePlayerEnginesSettingsView: View {
    @AppStorage(PlaybackSettingsStore.profileKey) private var profileRaw = PlaybackSettingsStore.Profile.quality.rawValue
    @AppStorage(PlaybackSettingsStore.vodEngineKey) private var vodEngineRaw = PlaybackSettingsStore.EngineChoice.auto.rawValue
    @AppStorage(PlaybackSettingsStore.liveEngineKey) private var liveEngineRaw = PlaybackSettingsStore.EngineChoice.auto.rawValue
    @AppStorage(PlaybackSettingsStore.liveStreamFormatKey) private var liveFormatRaw = PlaybackSettingsStore.LiveStreamFormat.auto.rawValue
    @AppStorage(PlaybackSettingsStore.customUserAgentKey) private var customUserAgent = ""
    @AppStorage(MobilePlaybackPreference.storageKey) private var legacyEngineRaw = MobilePlaybackPreference.aether.rawValue
    @State private var editingUserAgent = false
    @State private var draftUserAgent = ""

    private var profileLabel: String {
        PlaybackSettingsStore.effectiveProfileLabel(profileRaw: profileRaw, vodRaw: vodEngineRaw, liveRaw: liveEngineRaw)
    }

    private var vodEngine: PlaybackSettingsStore.EngineChoice {
        PlaybackSettingsStore.EngineChoice(rawValue: vodEngineRaw) ?? .auto
    }

    private var liveEngine: PlaybackSettingsStore.EngineChoice {
        PlaybackSettingsStore.EngineChoice(rawValue: liveEngineRaw) ?? .auto
    }

    private var liveFormat: PlaybackSettingsStore.LiveStreamFormat {
        PlaybackSettingsStore.LiveStreamFormat(rawValue: liveFormatRaw) ?? .auto
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                PlaybackCard {
                    Menu {
                        ForEach(PlaybackSettingsStore.Profile.allCases) { option in
                            Button {
                                applyProfile(option)
                            } label: {
                                if profileLabel == option.title {
                                    Label(option.title, systemImage: "checkmark")
                                } else {
                                    Text(option.title)
                                }
                            }
                        }
                    } label: {
                        PlaybackMenuRow(
                            title: "Playback profile",
                            value: profileLabel,
                            detail: "Quality uses the automatic engine, Stability uses MPVKit with backup. Changing the engines by hand sets Custom on this device only."
                        )
                    }
                    .buttonStyle(.plain)
                }

                PlaybackSection(title: "MOVIES & SERIES", footer: "AetherEngine \(PlaybackEngineVersions.aether) supports Picture in Picture. If it cannot play a source, Lineup tries MPVKit \(PlaybackEngineVersions.mpv).") {
                    Menu {
                        ForEach(PlaybackSettingsStore.EngineChoice.allCases) { choice in
                            Button {
                                vodEngineRaw = choice.rawValue
                                syncLegacyEngine(from: choice)
                            } label: {
                                if vodEngine == choice {
                                    Label(choice.title, systemImage: "checkmark")
                                } else {
                                    Text(choice.title)
                                }
                            }
                        }
                    } label: {
                        PlaybackMenuRow(title: "Player", value: vodEngine.title)
                    }
                    .buttonStyle(.plain)
                }

                PlaybackSection(title: "LIVE") {
                    Menu {
                        ForEach(PlaybackSettingsStore.EngineChoice.allCases) { choice in
                            Button {
                                liveEngineRaw = choice.rawValue
                                syncLegacyEngine(from: choice)
                            } label: {
                                if liveEngine == choice {
                                    Label(choice.title, systemImage: "checkmark")
                                } else {
                                    Text(choice.title)
                                }
                            }
                        }
                    } label: {
                        PlaybackMenuRow(title: "Player", value: liveEngine.title)
                    }
                    .buttonStyle(.plain)

                    PlaybackCardDivider(leading: 16)
                    Menu {
                        ForEach(PlaybackSettingsStore.LiveStreamFormat.allCases) { format in
                            Button {
                                liveFormatRaw = format.rawValue
                            } label: {
                                if liveFormat == format {
                                    Label(format.title, systemImage: "checkmark")
                                } else {
                                    Text(format.title)
                                }
                            }
                        }
                    } label: {
                        PlaybackMenuRow(
                            title: "Live stream format",
                            value: liveFormat.title,
                            detail: "Auto selects the best format based on the player engine: HLS or MPEG-TS for AetherEngine and MPVKit."
                        )
                    }
                    .buttonStyle(.plain)
                }

                PlaybackSection(title: "ADVANCED") {
                    Button {
                        draftUserAgent = customUserAgent
                        editingUserAgent = true
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Text("User agent")
                                    .font(.inter(15.5, .semibold))
                                    .foregroundStyle(Color.white.opacity(0.94))
                                Spacer(minLength: 8)
                                Text(customUserAgent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Default" : customUserAgent)
                                    .font(.inter(13.5, .semibold))
                                    .foregroundStyle(Color.white.opacity(0.55))
                                    .lineLimit(1)
                            }
                            Text("Custom HTTP user agent for stream requests. Leave empty for default.")
                                .font(.inter(12, .medium))
                                .foregroundStyle(Color.white.opacity(0.48))
                                .multilineTextAlignment(.leading)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 13)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, LineupPanelStyle.margin)
            .padding(.top, 8)
            .padding(.bottom, 32)
        }
        .background { MobileSettingsBackdrop() }
        .lineupPresentation()
        .navigationTitle("Player & engines")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .mobileHideScrollEdges()
        .alert("Custom User Agent", isPresented: $editingUserAgent) {
            TextField("Default", text: $draftUserAgent)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Save") {
                customUserAgent = draftUserAgent.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if !customUserAgent.isEmpty {
                Button("Reset to Default", role: .destructive) {
                    customUserAgent = ""
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Enter a custom HTTP User-Agent header for stream requests, or leave empty for Lineup’s default.")
        }
    }

    private func applyProfile(_ profile: PlaybackSettingsStore.Profile) {
        profileRaw = profile.rawValue
        switch profile {
        case .quality:
            vodEngineRaw = PlaybackSettingsStore.EngineChoice.auto.rawValue
            liveEngineRaw = PlaybackSettingsStore.EngineChoice.auto.rawValue
            legacyEngineRaw = MobilePlaybackPreference.aether.rawValue
        case .stability:
            vodEngineRaw = PlaybackSettingsStore.EngineChoice.mpv.rawValue
            liveEngineRaw = PlaybackSettingsStore.EngineChoice.mpv.rawValue
            legacyEngineRaw = MobilePlaybackPreference.mpv.rawValue
        }
    }

    private func syncLegacyEngine(from choice: PlaybackSettingsStore.EngineChoice) {
        switch choice {
        case .auto, .aether:
            legacyEngineRaw = MobilePlaybackPreference.aether.rawValue
        case .mpv:
            legacyEngineRaw = MobilePlaybackPreference.mpv.rawValue
        }
    }
}

// MARK: - Subtitles & Audio

struct MobileSubtitlesAudioSettingsView: View {
    @AppStorage(MobileSubtitlePreferences.languageKey) private var subtitleLanguage = ""
    @AppStorage(PlaybackAudioPreference.key) private var audioLanguage = ""
    @AppStorage(MobileSubtitlePreferences.sizeKey) private var subtitleScale = 1.0
    @AppStorage(MobileSubtitlePreferences.backgroundKey) private var legacySubtitleBackground = false
    @AppStorage(PlaybackSettingsStore.subtitleStyleModeKey) private var styleModeRaw = PlaybackSettingsStore.SubtitleStyleMode.system.rawValue
    @AppStorage(PlaybackSettingsStore.subtitleFontKey) private var fontRaw = PlaybackSettingsStore.SubtitleFont.default.rawValue
    @AppStorage(PlaybackSettingsStore.subtitleTextColorKey) private var colorRaw = PlaybackSettingsStore.SubtitleColor.white.rawValue
    @AppStorage(PlaybackSettingsStore.subtitleBackgroundStyleKey) private var backgroundRaw = PlaybackSettingsStore.SubtitleBackground.semiTransparent.rawValue
    @AppStorage(PlaybackSettingsStore.subtitleEdgeKey) private var edgeRaw = PlaybackSettingsStore.SubtitleEdge.shadow.rawValue
    @AppStorage(PlaybackSettingsStore.subtitleBoldKey) private var subtitleBold = false
    @AppStorage(PlaybackSettingsStore.subtitlePositionKey) private var positionRaw = PlaybackSettingsStore.SubtitlePosition.bottom.rawValue

    private var styleMode: PlaybackSettingsStore.SubtitleStyleMode {
        PlaybackSettingsStore.SubtitleStyleMode(rawValue: styleModeRaw) ?? .system
    }

    private var subtitleLanguageName: String {
        if subtitleLanguage.isEmpty { return "Off" }
        return MobileSubtitlePreferences.languages.first { $0.0 == subtitleLanguage }?.1 ?? "Off"
    }

    private var sizeName: String {
        MobileSubtitlePreferences.sizes.first { $0.0 == subtitleScale }?.1 ?? "Standard"
    }

    private var fontChoice: PlaybackSettingsStore.SubtitleFont {
        PlaybackSettingsStore.SubtitleFont(rawValue: fontRaw) ?? .default
    }

    private var colorChoice: PlaybackSettingsStore.SubtitleColor {
        PlaybackSettingsStore.SubtitleColor(rawValue: colorRaw) ?? .white
    }

    private var backgroundChoice: PlaybackSettingsStore.SubtitleBackground {
        PlaybackSettingsStore.SubtitleBackground(rawValue: backgroundRaw) ?? .semiTransparent
    }

    private var edgeChoice: PlaybackSettingsStore.SubtitleEdge {
        PlaybackSettingsStore.SubtitleEdge(rawValue: edgeRaw) ?? .shadow
    }

    private var positionChoice: PlaybackSettingsStore.SubtitlePosition {
        PlaybackSettingsStore.SubtitlePosition(rawValue: positionRaw) ?? .bottom
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                PlaybackSection(
                    title: "DEFAULT LANGUAGES",
                    footer: "What a movie or episode starts with. A show remembers the audio and subtitles you pick while watching it."
                ) {
                    Menu {
                        ForEach(MobileSubtitlePreferences.languages, id: \.0) { code, name in
                            Button {
                                var prefs = MobileSubtitlePreferences()
                                prefs.language = code
                                prefs.save(to: .standard)
                                subtitleLanguage = code
                            } label: {
                                let label = code.isEmpty ? "Off" : name
                                if subtitleLanguage == code {
                                    Label(label, systemImage: "checkmark")
                                } else {
                                    Text(label)
                                }
                            }
                        }
                    } label: {
                        PlaybackMenuRow(title: "Subtitle language", value: subtitleLanguageName)
                    }
                    .buttonStyle(.plain)

                    PlaybackCardDivider(leading: 16)
                    Menu {
                        ForEach(PlaybackAudioPreference.languages, id: \.0) { code, name in
                            Button {
                                audioLanguage = code
                            } label: {
                                if audioLanguage == code {
                                    Label(name, systemImage: "checkmark")
                                } else {
                                    Text(name)
                                }
                            }
                        }
                    } label: {
                        PlaybackMenuRow(title: "Audio language", value: PlaybackAudioPreference.name(for: audioLanguage))
                    }
                    .buttonStyle(.plain)
                }

                PlaybackSection(title: "SUBTITLE STYLE") {
                    Menu {
                        ForEach(PlaybackSettingsStore.SubtitleStyleMode.allCases) { mode in
                            Button {
                                withAnimation(.easeInOut(duration: 0.2)) {
                                    styleModeRaw = mode.rawValue
                                }
                            } label: {
                                if styleMode == mode {
                                    Label(mode.title, systemImage: "checkmark")
                                } else {
                                    Text(mode.title)
                                }
                            }
                        }
                    } label: {
                        PlaybackMenuRow(title: "Subtitle style", value: styleMode.title)
                    }
                    .buttonStyle(.plain)

                    if styleMode == .system {
                        PlaybackCardDivider(leading: 16)
                        Text("Using your device’s system caption settings")
                            .font(.inter(13, .medium))
                            .foregroundStyle(Color.white.opacity(0.48))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 12)
                    } else {
                        PlaybackCardDivider(leading: 16)
                        Menu {
                            ForEach(MobileSubtitlePreferences.sizes, id: \.0) { scale, name in
                                Button {
                                    subtitleScale = scale
                                } label: {
                                    if subtitleScale == scale {
                                        Label(name, systemImage: "checkmark")
                                    } else {
                                        Text(name)
                                    }
                                }
                            }
                        } label: {
                            PlaybackMenuRow(title: "Font size", value: sizeName)
                        }
                        .buttonStyle(.plain)

                        PlaybackCardDivider(leading: 16)
                        Menu {
                            ForEach(PlaybackSettingsStore.SubtitleFont.allCases) { font in
                                Button { fontRaw = font.rawValue } label: {
                                    if fontChoice == font { Label(font.title, systemImage: "checkmark") }
                                    else { Text(font.title) }
                                }
                            }
                        } label: {
                            PlaybackMenuRow(title: "Font", value: fontChoice.title)
                        }
                        .buttonStyle(.plain)

                        PlaybackCardDivider(leading: 16)
                        Menu {
                            ForEach(PlaybackSettingsStore.SubtitleColor.allCases) { color in
                                Button { colorRaw = color.rawValue } label: {
                                    if colorChoice == color { Label(color.title, systemImage: "checkmark") }
                                    else { Text(color.title) }
                                }
                            }
                        } label: {
                            PlaybackMenuRow(title: "Text color", value: colorChoice.title)
                        }
                        .buttonStyle(.plain)

                        PlaybackCardDivider(leading: 16)
                        Menu {
                            ForEach(PlaybackSettingsStore.SubtitleBackground.allCases) { bg in
                                Button {
                                    backgroundRaw = bg.rawValue
                                    legacySubtitleBackground = (bg != .none)
                                } label: {
                                    if backgroundChoice == bg { Label(bg.title, systemImage: "checkmark") }
                                    else { Text(bg.title) }
                                }
                            }
                        } label: {
                            PlaybackMenuRow(title: "Background", value: backgroundChoice.title)
                        }
                        .buttonStyle(.plain)

                        PlaybackCardDivider(leading: 16)
                        Menu {
                            ForEach(PlaybackSettingsStore.SubtitleEdge.allCases) { edge in
                                Button { edgeRaw = edge.rawValue } label: {
                                    if edgeChoice == edge { Label(edge.title, systemImage: "checkmark") }
                                    else { Text(edge.title) }
                                }
                            }
                        } label: {
                            PlaybackMenuRow(title: "Edge", value: edgeChoice.title)
                        }
                        .buttonStyle(.plain)

                        PlaybackCardDivider(leading: 16)
                        PlaybackPlainToggleRow(title: "Bold", isOn: $subtitleBold)

                        PlaybackCardDivider(leading: 16)
                        Menu {
                            ForEach(PlaybackSettingsStore.SubtitlePosition.allCases) { pos in
                                Button { positionRaw = pos.rawValue } label: {
                                    if positionChoice == pos { Label(pos.title, systemImage: "checkmark") }
                                    else { Text(pos.title) }
                                }
                            }
                        } label: {
                            PlaybackMenuRow(title: "Position", value: positionChoice.title)
                        }
                        .buttonStyle(.plain)
                    }
                }

                PlaybackCard {
                    NavigationLink {
                        MobileOpenSubtitlesInfoView(preferredLanguage: subtitleLanguageName)
                    } label: {
                        HStack {
                            Text("OpenSubtitles")
                                .font(.inter(15.5, .semibold))
                                .foregroundStyle(Color.white.opacity(0.94))
                            Spacer()
                            Text(MobileOpenSubtitles.configured ? "Ready" : "Unavailable")
                                .font(.inter(13, .semibold))
                                .foregroundStyle(Color.white.opacity(0.50))
                            Image(systemName: "chevron.right")
                                .font(.system(size: 11.5, weight: .bold, design: .rounded))
                                .foregroundStyle(Color.white.opacity(0.28))
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 14)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, LineupPanelStyle.margin)
            .padding(.top, 8)
            .padding(.bottom, 32)
        }
        .background { MobileSettingsBackdrop() }
        .lineupPresentation()
        .navigationTitle("Subtitles & audio")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .mobileHideScrollEdges()
    }
}

private struct MobileOpenSubtitlesInfoView: View {
    let preferredLanguage: String

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                PlaybackSection(
                    title: "OPENSUBTITLES",
                    footer: "OpenSubtitles search is available from the Subtitles menu while watching any movie or episode. Your Subtitle language above sets the default search language."
                ) {
                    HStack {
                        Text("Status")
                            .font(.inter(15.5, .semibold))
                            .foregroundStyle(Color.white.opacity(0.94))
                        Spacer()
                        Text(MobileOpenSubtitles.configured ? "Connected" : "Not configured")
                            .font(.inter(13.5, .semibold))
                            .foregroundStyle(MobileOpenSubtitles.configured ? Color(red: 0.22, green: 0.80, blue: 0.48) : Color.white.opacity(0.50))
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 13)

                    PlaybackCardDivider(leading: 16)
                    HStack {
                        Text("Default search language")
                            .font(.inter(15.5, .semibold))
                            .foregroundStyle(Color.white.opacity(0.94))
                        Spacer()
                        Text(preferredLanguage == "Off" ? "English" : preferredLanguage)
                            .font(.inter(13.5, .semibold))
                            .foregroundStyle(Color.white.opacity(0.55))
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 13)
                }
            }
            .padding(.horizontal, LineupPanelStyle.margin)
            .padding(.top, 8)
            .padding(.bottom, 32)
        }
        .background { MobileSettingsBackdrop() }
        .lineupPresentation()
        .navigationTitle("OpenSubtitles")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .mobileHideScrollEdges()
    }
}

// MARK: - While Watching

struct MobileWhileWatchingSettingsView: View {
    @Environment(MediaLibrary.self) private var media
    @AppStorage(PlaybackSettingsStore.playWithOneTapKey) private var playWithOneTap = true
    @AppStorage(PlaybackSettingsStore.showAgeRatingKey) private var showAgeRating = true
    @AppStorage(PlaybackSettingsStore.defaultAspectRatioKey) private var defaultAspectRaw = PlaybackSettingsStore.AspectRatioChoice.original.rawValue
    @AppStorage(PlaybackSettingsStore.autoSkipKey) private var autoSkip = false
    @AppStorage("Lineup.player.ambient.v1") private var ambientMode = true

    private var defaultAspect: PlaybackSettingsStore.AspectRatioChoice {
        PlaybackSettingsStore.AspectRatioChoice(rawValue: defaultAspectRaw) ?? .original
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                PlaybackCard {
                    PlaybackPlainToggleRow(
                        title: "Play with one tap",
                        detail: "Tap on “Continue Watching” plays directly. When off, opens the detail screen.",
                        isOn: $playWithOneTap
                    )
                    PlaybackCardDivider(leading: 16)
                    PlaybackPlainToggleRow(
                        title: "Autoplay next episode",
                        detail: "Show Next Episode during credits so the next episode starts smoothly.",
                        isOn: Bindable(media).creditsPromptEnabled
                    )
                    PlaybackCardDivider(leading: 16)
                    PlaybackPlainToggleRow(
                        title: "Show age rating at start",
                        detail: "When a movie or episode starts, its age rating appears in the top corner for a few seconds.",
                        isOn: $showAgeRating
                    )
                    PlaybackCardDivider(leading: 16)
                    Menu {
                        ForEach(PlaybackSettingsStore.AspectRatioChoice.allCases) { option in
                            Button {
                                defaultAspectRaw = option.rawValue
                            } label: {
                                if defaultAspect == option {
                                    Label(option.title, systemImage: "checkmark")
                                } else {
                                    Text(option.title)
                                }
                            }
                        }
                    } label: {
                        PlaybackMenuRow(
                            title: "Default aspect ratio",
                            value: defaultAspect.title,
                            detail: "How movies, episodes and channels start. You can change it anytime from the player."
                        )
                    }
                    .buttonStyle(.plain)
                    PlaybackCardDivider(leading: 16)
                    PlaybackPlainToggleRow(
                        title: "Skip Intro",
                        detail: "Show a Skip Intro button during episode intros.",
                        isOn: Bindable(media).introDBEnabled
                    )
                    PlaybackCardDivider(leading: 16)
                    PlaybackPlainToggleRow(
                        title: "Skip Recap",
                        detail: "Show a Skip Recap button during episode recaps.",
                        isOn: Bindable(media).recapSkippingEnabled
                    )
                    PlaybackCardDivider(leading: 16)
                    PlaybackPlainToggleRow(
                        title: "Auto-skip",
                        detail: "Skips recap and intro automatically, without tapping.",
                        isOn: $autoSkip
                    )
                }

                PlaybackSection(
                    title: "EXTRAS",
                    footer: "Skip Intro and Skip Recap use matching community timestamps from IntroDB. Ambient Mode spreads the picture’s colours softly into the black around it."
                ) {
                    PlaybackPlainToggleRow(
                        title: "Post-Credit Scene Notices",
                        detail: "Appear only when a movie has matching scene data.",
                        isOn: Bindable(media).postCreditsNoticeEnabled
                    )
                    PlaybackCardDivider(leading: 16)
                    PlaybackPlainToggleRow(
                        title: "Ambient Mode",
                        isOn: $ambientMode
                    )
                    PlaybackCardDivider(leading: 16)
                    Link(destination: URL(string: "https://introdb.app")!) {
                        HStack {
                            Text("Timestamps by IntroDB")
                                .font(.inter(15.5, .semibold))
                                .foregroundStyle(Color.white.opacity(0.94))
                            Spacer()
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 12, weight: .bold, design: .rounded))
                                .foregroundStyle(Color.white.opacity(0.32))
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 13)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, LineupPanelStyle.margin)
            .padding(.top, 8)
            .padding(.bottom, 32)
        }
        .background { MobileSettingsBackdrop() }
        .lineupPresentation()
        .navigationTitle("While watching")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .mobileHideScrollEdges()
    }
}

// MARK: - Multiple Versions

struct MobileMultipleVersionsSettingsView: View {
    @AppStorage(PlaybackSettingsStore.vodChooseAutomaticallyKey) private var vodChooseAuto = false
    @AppStorage(PlaybackSettingsStore.channelsGroupSimilarKey) private var groupSimilarChannels = true
    @AppStorage(PlaybackSettingsStore.channelsChooseAutomaticallyKey) private var channelsChooseAuto = false
    @AppStorage(PlaybackSettingsStore.channelsSwitchOnFreezeKey) private var switchOnFreeze = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                PlaybackSection(
                    title: "MOVIES AND SERIES",
                    footer: "“Other versions” on the detail page and the player’s quality menu are always available."
                ) {
                    PlaybackPlainToggleRow(
                        title: "Choose automatically",
                        detail: "When a movie or series has several versions, the one you prefer starts right away. If none is in your language, you’ll be asked.",
                        isOn: $vodChooseAuto
                    )
                }

                PlaybackSection(title: "CHANNELS") {
                    PlaybackPlainToggleRow(
                        title: "Group similar channels",
                        detail: "Combine HD, 4K, FHD variants of the same channel into one entry.",
                        isOn: $groupSimilarChannels
                    )
                    PlaybackCardDivider(leading: 16)
                    PlaybackPlainToggleRow(
                        title: "Choose automatically",
                        detail: "When a channel comes in several qualities, the one you prefer starts, chosen by the real quality of each version. The first time, it may take a couple of seconds longer to start.",
                        isOn: $channelsChooseAuto
                    )
                    PlaybackCardDivider(leading: 16)
                    PlaybackPlainToggleRow(
                        title: "Switch version if it freezes",
                        detail: "While watching, if the channel keeps freezing, it moves to a lighter version by itself. Each switch reloads the channel, so the screen may go black for a moment.",
                        isOn: $switchOnFreeze
                    )
                }
            }
            .padding(.horizontal, LineupPanelStyle.margin)
            .padding(.top, 8)
            .padding(.bottom, 32)
        }
        .background { MobileSettingsBackdrop() }
        .lineupPresentation()
        .navigationTitle("Multiple versions")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .mobileHideScrollEdges()
    }
}

// MARK: - Shared Lineup Playback Card Primitives

private struct PlaybackCard<Content: View>: View {
    @ViewBuilder var content: () -> Content
    private static var fill: Color { Color.white.opacity(0.075) }
    private static var border: Color { Color.white.opacity(0.09) }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        VStack(spacing: 0) { content() }
            .background(Self.fill, in: shape)
            .overlay(shape.strokeBorder(Self.border, lineWidth: 1))
            .clipShape(shape)
    }
}

private struct PlaybackSection<Content: View>: View {
    let title: String
    var footer: String? = nil
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.inter(11.5, .heavy)).tracking(0.75)
                .foregroundStyle(Color.white.opacity(0.62))
                .padding(.horizontal, 4)

            PlaybackCard { content() }

            if let footer {
                Text(footer)
                    .font(.inter(12, .medium))
                    .foregroundStyle(Color.white.opacity(0.46))
                    .padding(.horizontal, 6)
            }
        }
    }
}

private struct PlaybackCardDivider: View {
    var leading: CGFloat = 16
    var body: some View {
        Rectangle()
            .fill(Color.white.opacity(0.065))
            .frame(height: 1)
            .padding(.leading, leading)
    }
}

private struct PlaybackMenuRow: View {
    let title: String
    let value: String
    var detail: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Text(title)
                    .font(.inter(15.5, .semibold))
                    .foregroundStyle(Color.white.opacity(0.94))
                Spacer(minLength: 8)
                HStack(spacing: 4) {
                    Text(value)
                        .font(.inter(13.5, .semibold))
                        .foregroundStyle(LineupStyle.highlight)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 10.5, weight: .bold, design: .rounded))
                        .foregroundStyle(LineupStyle.highlight.opacity(0.85))
                }
            }
            if let detail {
                Text(detail)
                    .font(.inter(12, .medium))
                    .foregroundStyle(Color.white.opacity(0.48))
                    .multilineTextAlignment(.leading)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
        .contentShape(Rectangle())
    }
}

private struct PlaybackPlainToggleRow: View {
    let title: String
    var detail: String? = nil
    @Binding var isOn: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Toggle(isOn: $isOn) {
                Text(title)
                    .font(.inter(15.5, .semibold))
                    .foregroundStyle(Color.white.opacity(0.94))
            }
            .tint(LineupStyle.highlight)
            if let detail {
                Text(detail)
                    .font(.inter(12, .medium))
                    .foregroundStyle(Color.white.opacity(0.48))
                    .multilineTextAlignment(.leading)
                    .padding(.trailing, 52)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
    }
}

private struct PlaybackToggleRow: View {
    let title: String
    let symbol: String
    let tint: Color
    @Binding var isOn: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                .foregroundStyle(tint)
                .frame(width: 32, height: 32)
                .background(tint.opacity(0.16), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .accessibilityHidden(true)
            Toggle(isOn: $isOn) {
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

// MARK: - External Player

struct MobileExternalPlayerSettingsView: View {
    @AppStorage(LineupExternalPlayer.storageKey) private var externalPlayerRaw = LineupExternalPlayer.builtIn.rawValue

    private var selectedPlayer: LineupExternalPlayer {
        LineupExternalPlayer(rawValue: externalPlayerRaw) ?? .builtIn
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                PlaybackSection(
                    title: "DEFAULT PLAYER",
                    footer: "When you pick an external player like Infuse, Lineup hands the stream off automatically and picks up your watch progress when you return. If the selected app isn't installed, Lineup falls back to its built-in player."
                ) {
                    ForEach(Array(LineupExternalPlayer.allCases.enumerated()), id: \.element.id) { index, player in
                        if index > 0 {
                            PlaybackCardDivider(leading: 16)
                        }
                        let isSelected = selectedPlayer == player
                        let installed = player.isInstalled
                        Button {
                            LineupExternalPlayer.setCurrent(player)
                        } label: {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 7) {
                                        Text(player.title)
                                            .font(.inter(15.5, .semibold))
                                            .foregroundStyle(Color.white.opacity(0.94))
                                        if player != .builtIn {
                                            Text(installed ? "Installed" : "Not installed")
                                                .font(.inter(10.5, .bold))
                                                .foregroundStyle(installed ? Color(red: 0.22, green: 0.80, blue: 0.48) : Color.white.opacity(0.42))
                                                .padding(.horizontal, 7)
                                                .padding(.vertical, 2)
                                                .background(
                                                    (installed ? Color(red: 0.22, green: 0.80, blue: 0.48) : Color.white).opacity(0.12),
                                                    in: Capsule()
                                                )
                                        }
                                    }
                                    Text(player.subtitle)
                                        .font(.inter(12, .medium))
                                        .foregroundStyle(Color.white.opacity(0.48))
                                        .multilineTextAlignment(.leading)
                                }
                                Spacer(minLength: 10)
                                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                    .font(.system(size: 19, weight: .semibold))
                                    .foregroundStyle(isSelected ? LineupStyle.highlight : Color.white.opacity(0.24))
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 13)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal, LineupPanelStyle.margin)
            .padding(.top, 8)
            .padding(.bottom, 32)
        }
        .background { MobileSettingsBackdrop() }
        .lineupPresentation()
        .navigationTitle("External player")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .mobileHideScrollEdges()
    }
}
