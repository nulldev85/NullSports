import SwiftUI
import UIKit

/// Redesigned "Tracking services" hub in Lineup's dark glass Settings style:
/// Local Tracking, MDBList, and Simkl (no Trakt).
struct MobileTrackingServicesView: View {
    @Environment(MediaLibrary.self) private var media
    @State private var simkl = SimklTrackingStore.shared

    private var localStatus: String {
        if media.localTrackingEnabled && media.serverTrackingEnabled {
            return "On · Server sync"
        }
        if media.localTrackingEnabled { return "On" }
        if media.serverTrackingEnabled { return "Server only" }
        return "Off"
    }

    private var mdbListStatus: String {
        if media.mdbListTrackingEnabled, let account = media.mdbListAccount {
            return "@\(account.username)"
        }
        if media.mdbListTrackingEnabled { return "Linked" }
        if let account = media.mdbListAccount { return "@\(account.username) · Tracking off" }
        return "Not linked"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 8) {
                    TrackingCard {
                        NavigationLink {
                            MobileLocalTrackingDetailView().environment(media)
                        } label: {
                            TrackingServiceRow(
                                title: "Local Tracking",
                                subtitle: localStatus,
                                icon: {
                                    TrackingBadgeIcon(
                                        symbol: "iphone",
                                        tint: Color(red: 0.20, green: 0.80, blue: 0.48)
                                    )
                                }
                            )
                        }
                        .buttonStyle(.plain)

                        TrackingCardDivider(leading: 60)

                        NavigationLink {
                            MobileMDBListTrackingDetailView().environment(media)
                        } label: {
                            TrackingServiceRow(
                                title: "MDBList",
                                subtitle: mdbListStatus,
                                icon: {
                                    TrackingBadgeIcon(
                                        symbol: "checklist",
                                        tint: Color(red: 0.34, green: 0.64, blue: 0.98)
                                    )
                                }
                            )
                        }
                        .buttonStyle(.plain)

                        TrackingCardDivider(leading: 60)

                        NavigationLink {
                            MobileSimklDetailView()
                        } label: {
                            TrackingServiceRow(
                                title: "Simkl",
                                subtitle: simkl.statusSummary,
                                icon: {
                                    SimklLogoBadge(size: 32, tinted: true)
                                }
                            )
                        }
                        .buttonStyle(.plain)
                    }

                    Text("Local Tracking keeps progress on this device. MDBList and Simkl keep a diary of what you watch across every device.")
                        .font(.inter(12.5, .medium))
                        .foregroundStyle(Color.white.opacity(0.48))
                        .padding(.horizontal, 6)
                }
            }
            .padding(.horizontal, LineupPanelStyle.margin)
            .padding(.top, 12)
            .padding(.bottom, 32)
        }
        .background { MobileSettingsBackdrop() }
        .lineupPresentation()
        .navigationTitle("Tracking services")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .mobileHideScrollEdges()
        .onAppear {
            media.loadMDBListIntegrationIfNeeded()
            media.refreshTracking()
            simkl.restore()
        }
    }
}

// MARK: - Local Tracking Detail

private struct MobileLocalTrackingDetailView: View {
    @Environment(MediaLibrary.self) private var media

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 8) {
                    TrackingCard {
                        TrackingToggleRow(
                            title: "Local Tracking",
                            detail: "Save resume points, Continue Watching, and watched history on this device.",
                            isOn: Binding(
                                get: { media.localTrackingEnabled },
                                set: { media.setLocalTrackingEnabled($0) }
                            )
                        )
                        TrackingCardDivider(leading: 16)
                        TrackingToggleRow(
                            title: "Server Tracking",
                            detail: "Sync watch progress with Jellyfin, Emby, and AIOStreams so other apps pick up where you left off.",
                            isOn: Binding(
                                get: { media.serverTrackingEnabled },
                                set: { media.setServerTrackingEnabled($0) }
                            )
                        )
                    }

                    Text("Silo manages its own profile’s watch state independently.")
                        .font(.inter(12.5, .medium))
                        .foregroundStyle(Color.white.opacity(0.48))
                        .padding(.horizontal, 6)
                }
            }
            .padding(.horizontal, LineupPanelStyle.margin)
            .padding(.top, 12)
            .padding(.bottom, 32)
        }
        .background { MobileSettingsBackdrop() }
        .lineupPresentation()
        .navigationTitle("Local Tracking")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .mobileHideScrollEdges()
    }
}

// MARK: - MDBList Detail

private struct MobileMDBListTrackingDetailView: View {
    @Environment(MediaLibrary.self) private var media
    @State private var connecting = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 8) {
                    TrackingCard {
                        HStack(alignment: .top, spacing: 14) {
                            TrackingBadgeIcon(
                                symbol: "checklist",
                                tint: Color(red: 0.34, green: 0.64, blue: 0.98),
                                size: 38
                            )
                            Text("Link your MDBList account to share resume points, watched history, and Up Next across devices using the same account.")
                                .font(.inter(14.5, .medium))
                                .foregroundStyle(Color.white.opacity(0.88))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(16)

                        if let account = media.mdbListAccount {
                            TrackingCardDivider(leading: 16)
                            TrackingValueRow(title: "Account", value: "@\(account.username)")
                            TrackingCardDivider(leading: 16)
                            TrackingToggleRow(
                                title: "MDBList Tracking",
                                detail: nil,
                                isOn: Binding(
                                    get: { media.mdbListTrackingEnabled },
                                    set: { media.setMDBListTrackingEnabled($0) }
                                )
                            )
                            if media.mdbListTrackingEnabled {
                                TrackingCardDivider(leading: 16)
                                TrackingValueRow(title: "Status", value: media.mdbListTracking.status)
                                if let date = media.mdbListTracking.lastSynced {
                                    TrackingCardDivider(leading: 16)
                                    TrackingValueRow(
                                        title: "Last synced",
                                        value: date.formatted(date: .abbreviated, time: .shortened)
                                    )
                                }
                                if media.mdbListTracking.pendingCount > 0 {
                                    TrackingCardDivider(leading: 16)
                                    TrackingValueRow(
                                        title: "Pending updates",
                                        value: "\(media.mdbListTracking.pendingCount)"
                                    )
                                }
                                TrackingCardDivider(leading: 16)
                                Button {
                                    media.refreshTracking(force: true)
                                } label: {
                                    TrackingActionRow(title: "Sync now", symbol: "arrow.clockwise", tint: LineupStyle.highlight)
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        TrackingCardDivider(leading: 16)
                        Button { connecting = true } label: {
                            TrackingActionRow(
                                title: media.isMDBListConnected ? "Configure MDBList" : "Link MDBList",
                                symbol: "link",
                                tint: LineupStyle.highlight
                            )
                        }
                        .buttonStyle(.plain)
                    }

                    Text("Opt-in: nothing changes until you connect an account. MDBList catalogs and ratings work independently of tracking.")
                        .font(.inter(12.5, .medium))
                        .foregroundStyle(Color.white.opacity(0.48))
                        .padding(.horizontal, 6)
                }
            }
            .padding(.horizontal, LineupPanelStyle.margin)
            .padding(.top, 12)
            .padding(.bottom, 32)
        }
        .background { MobileSettingsBackdrop() }
        .lineupPresentation()
        .navigationTitle("MDBList")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .mobileHideScrollEdges()
        .lineupSheet(isPresented: $connecting) { MDBListIntegrationView().environment(media) }
    }
}

// MARK: - Simkl Detail

struct MobileSimklDetailView: View {
    @State private var simkl = SimklTrackingStore.shared
    @State private var confirmingUnlink = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 8) {
                    TrackingCard {
                        HStack(alignment: .top, spacing: 14) {
                            SimklLogoBadge(size: 38, tinted: false)
                            Text("Link your Simkl account to keep your watch history in one place: what you watch in Lineup goes to Simkl, and your Simkl history shows up in Lineup on every device.")
                                .font(.inter(14.5, .medium))
                                .foregroundStyle(Color.white.opacity(0.90))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(16)

                        TrackingCardDivider(leading: 16)

                        if let account = simkl.account, simkl.isLinked {
                            TrackingValueRow(
                                title: "Account",
                                value: account.username.isEmpty ? "Linked" : "@\(account.username)"
                            )
                            if simkl.syncedCount > 0 {
                                TrackingCardDivider(leading: 16)
                                TrackingValueRow(title: "Tracked titles", value: "\(simkl.syncedCount)")
                            }
                            if let lastSynced = simkl.lastSynced {
                                TrackingCardDivider(leading: 16)
                                TrackingValueRow(
                                    title: "Last synced",
                                    value: lastSynced.formatted(date: .abbreviated, time: .shortened)
                                )
                            }
                            if let error = simkl.lastError {
                                TrackingCardDivider(leading: 16)
                                Text(error)
                                    .font(.inter(12.5, .medium))
                                    .foregroundStyle(Color(red: 1.0, green: 0.45, blue: 0.45))
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 10)
                            }
                            TrackingCardDivider(leading: 16)
                            Button {
                                Task { await simkl.syncNow() }
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "arrow.clockwise")
                                        .font(.system(size: 16, weight: .semibold, design: .rounded))
                                        .foregroundStyle(LineupStyle.highlight)
                                        .frame(width: 24)
                                    Text(simkl.isSyncing ? "Syncing…" : "Sync now")
                                        .font(.inter(15.5, .semibold))
                                        .foregroundStyle(Color.white.opacity(0.94))
                                    Spacer()
                                    if simkl.isSyncing {
                                        ProgressView().controlSize(.small)
                                    }
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 14)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(simkl.isSyncing)

                            TrackingCardDivider(leading: 16)
                            Button { confirmingUnlink = true } label: {
                                TrackingActionRow(
                                    title: "Unlink Simkl",
                                    symbol: "link.badge.minus",
                                    tint: Color(red: 1.0, green: 0.36, blue: 0.38),
                                    showsChevron: false
                                )
                            }
                            .buttonStyle(.plain)
                        } else {
                            NavigationLink {
                                MobileSimklLinkView()
                            } label: {
                                TrackingActionRow(
                                    title: "Link Simkl",
                                    symbol: "link",
                                    tint: LineupStyle.highlight,
                                    showsChevron: true
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    Text(simkl.isLinked
                         ? "Your Simkl token is stored securely in this device’s Keychain."
                         : "Opt-in: nothing changes until you link an account.")
                        .font(.inter(12.5, .medium))
                        .foregroundStyle(Color.white.opacity(0.48))
                        .padding(.horizontal, 6)
                }
            }
            .padding(.horizontal, LineupPanelStyle.margin)
            .padding(.top, 12)
            .padding(.bottom, 32)
        }
        .background { MobileSettingsBackdrop() }
        .lineupPresentation()
        .navigationTitle("Simkl")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .mobileHideScrollEdges()
        .confirmationDialog(
            "Unlink Simkl?",
            isPresented: $confirmingUnlink,
            titleVisibility: .visible
        ) {
            Button("Unlink Simkl", role: .destructive) {
                simkl.unlink()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your Simkl watch history on simkl.com won’t be deleted.")
        }
    }
}

// MARK: - Link Simkl PIN Flow

struct MobileSimklLinkView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var simkl = SimklTrackingStore.shared
    @State private var session: SimklPINSession?
    @State private var loading = true
    @State private var errorMessage: String?
    @State private var copiedToast = false
    @State private var remainingSeconds: Int = 0
    @State private var pollTask: Task<Void, Never>?
    @State private var customClientIDInput: String = UserDefaults.standard.string(forKey: SimklTrackingStore.customClientIDKey) ?? ""

    private var formattedCountdown: String {
        let clamped = max(0, remainingSeconds)
        let mins = clamped / 60
        let secs = clamped % 60
        return String(format: "%d:%02d", mins, secs)
    }

    private var codeSegments: (left: [Character], right: [Character]) {
        guard let raw = session?.userCode else { return ([], []) }
        let clean = Array(raw.replacingOccurrences(of: "-", with: "").uppercased())
        if clean.count >= 6 {
            let mid = clean.count / 2
            return (Array(clean.prefix(mid)), Array(clean.dropFirst(mid)))
        }
        return (clean, [])
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                SimklLogoBadge(size: 56, tinted: false)
                    .padding(.top, 28)

                Text("Open simkl.com: the code is already filled in, just approve. You can also type it at simkl.com/pin.")
                    .font(.inter(15, .medium))
                    .foregroundStyle(Color.white.opacity(0.84))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 12)

                if loading {
                    ProgressView()
                        .tint(.white)
                        .padding(.vertical, 28)
                } else if let session {
                    pinCodeTiles
                        .onTapGesture {
                            UIPasteboard.general.string = session.userCode
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            withAnimation(.easeOut(duration: 0.2)) { copiedToast = true }
                            Task {
                                try? await Task.sleep(for: .seconds(1.8))
                                withAnimation(.easeOut(duration: 0.2)) { copiedToast = false }
                            }
                        }

                    if copiedToast {
                        Text("Code copied")
                            .font(.inter(12, .semibold))
                            .foregroundStyle(LineupStyle.highlight)
                            .transition(.opacity)
                    }

                    Button {
                        openURL(session.prefilledURL)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "safari")
                                .font(.system(size: 16, weight: .semibold))
                            Text("Open simkl.com")
                                .font(.inter(16, .bold))
                        }
                        .foregroundStyle(LineupStyle.onHighlight)
                        .frame(maxWidth: .infinity)
                        .frame(height: 50)
                        .background(LineupStyle.highlight, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 4)

                    VStack(spacing: 10) {
                        Text(remainingSeconds > 0
                             ? "The code expires in \(formattedCountdown)"
                             : "This code expired.")
                            .font(.interDigits(13.5, .medium))
                            .foregroundStyle(Color.white.opacity(0.56))

                        Text(remainingSeconds > 0
                             ? "Waiting for confirmation on Simkl…"
                             : "Request a new code to continue.")
                            .font(.inter(13.5, .medium))
                            .foregroundStyle(Color.white.opacity(0.42))
                    }
                    .padding(.top, 4)

                    Button {
                        startNewPIN()
                    } label: {
                        Text("New code")
                            .font(.inter(15, .semibold))
                            .foregroundStyle(LineupStyle.highlight)
                            .padding(.horizontal, 22)
                            .padding(.vertical, 10)
                            .background(LineupStyle.highlight.opacity(0.18), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 4)
                } else if let errorMessage {
                    VStack(spacing: 14) {
                        Text(errorMessage)
                            .font(.inter(13.5, .medium))
                            .foregroundStyle(Color(red: 1.0, green: 0.50, blue: 0.50))
                            .multilineTextAlignment(.center)

                        if !simkl.hasBundledClientID {
                            TrackingCard {
                                VStack(alignment: .leading, spacing: 10) {
                                    Text("SIMKL CLIENT ID")
                                        .font(.inter(11, .heavy)).tracking(0.75)
                                        .foregroundStyle(Color.white.opacity(0.55))
                                    TextField("Paste Simkl Client ID", text: $customClientIDInput)
                                        .textInputAutocapitalization(.never)
                                        .autocorrectionDisabled()
                                        .font(.inter(14, .medium))
                                        .foregroundStyle(.white)
                                        .padding(12)
                                        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                }
                                .padding(14)
                            }

                            Button {
                                UserDefaults.standard.set(
                                    customClientIDInput.trimmingCharacters(in: .whitespacesAndNewlines),
                                    forKey: SimklTrackingStore.customClientIDKey
                                )
                                startNewPIN()
                            } label: {
                                Text("Save & Generate Code")
                                    .font(.inter(15.5, .bold))
                                    .foregroundStyle(LineupStyle.onHighlight)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 46)
                                    .background(LineupStyle.highlight, in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .disabled(customClientIDInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        } else {
                            Button {
                                startNewPIN()
                            } label: {
                                Text("Try again")
                                    .font(.inter(15, .semibold))
                                    .foregroundStyle(LineupStyle.highlight)
                                    .padding(.horizontal, 22)
                                    .padding(.vertical, 10)
                                    .background(LineupStyle.highlight.opacity(0.18), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.top, 8)
                }
            }
            .padding(.horizontal, 22)
            .padding(.bottom, 40)
        }
        .background { MobileSettingsBackdrop() }
        .lineupPresentation()
        .navigationTitle("Link Simkl")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .mobileHideScrollEdges()
        .onAppear { startNewPIN() }
        .onDisappear { pollTask?.cancel(); pollTask = nil }
    }

    private var pinCodeTiles: some View {
        let segments = codeSegments
        return HStack(spacing: 6) {
            ForEach(Array(segments.left.enumerated()), id: \.offset) { _, char in
                pinTile(char)
            }
            if !segments.right.isEmpty {
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color.white.opacity(0.40))
                    .frame(width: 10, height: 3)
                    .padding(.horizontal, 2)
                ForEach(Array(segments.right.enumerated()), id: \.offset) { _, char in
                    pinTile(char)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func pinTile(_ character: Character) -> some View {
        Text(String(character))
            .font(.interDigits(22, .heavy))
            .foregroundStyle(.white)
            .frame(maxWidth: 42)
            .frame(height: 54)
            .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
            )
    }

    private func startNewPIN() {
        pollTask?.cancel()
        loading = true
        errorMessage = nil
        session = nil
        pollTask = Task { @MainActor in
            do {
                let pin = try await simkl.requestPIN()
                guard !Task.isCancelled else { return }
                session = pin
                remainingSeconds = max(0, Int(pin.expiresAt.timeIntervalSinceNow.rounded()))
                loading = false

                var pollInterval = pin.pollInterval
                var nextPoll = Date().addingTimeInterval(pollInterval)
                while !Task.isCancelled {
                    let left = Int(pin.expiresAt.timeIntervalSinceNow.rounded())
                    remainingSeconds = max(0, left)
                    if left <= 0 { break }
                    if Date() >= nextPoll {
                        nextPoll = Date().addingTimeInterval(pollInterval)
                        let outcome = (try? await simkl.pollPIN(pin)) ?? .pending
                        switch outcome {
                        case .linked:
                            UINotificationFeedbackGenerator().notificationOccurred(.success)
                            dismiss()
                            return
                        case .slowDown:
                            pollInterval += 5
                            nextPoll = Date().addingTimeInterval(pollInterval)
                        case .expired:
                            remainingSeconds = 0
                            return
                        case .pending:
                            break
                        }
                    }
                    try? await Task.sleep(for: .seconds(1))
                }
            } catch {
                guard !Task.isCancelled else { return }
                loading = false
                errorMessage = error.localizedDescription
            }
        }
    }
}

// MARK: - Shared Tracking UI Primitives (Lineup Settings Style)

private struct SimklLogoBadge: View {
    var size: CGFloat = 32
    var tinted: Bool = false

    var body: some View {
        let radius = size * 0.24
        ZStack {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(tinted ? LineupStyle.highlight : Color(white: 0.08))
                .overlay(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(Color.white.opacity(tinted ? 0.14 : 0.16), lineWidth: 1)
                )
            Text("S")
                .font(.system(size: size * 0.62, weight: .black, design: .rounded))
                .foregroundStyle(tinted ? Color.black.opacity(0.75) : .white)
        }
        .frame(width: size, height: size)
    }
}

private struct TrackingBadgeIcon: View {
    let symbol: String
    let tint: Color
    var size: CGFloat = 32

    var body: some View {
        let radius = size * 0.24
        Image(systemName: symbol)
            .font(.system(size: size * 0.50, weight: .semibold, design: .rounded))
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(tint.opacity(0.18), in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(tint.opacity(0.32), lineWidth: 0.9)
            )
    }
}

private struct TrackingCard<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        VStack(spacing: 0) { content() }
            .background(Color.white.opacity(0.075), in: shape)
            .overlay(shape.strokeBorder(Color.white.opacity(0.09), lineWidth: 1))
            .clipShape(shape)
    }
}

private struct TrackingCardDivider: View {
    var leading: CGFloat = 16
    var body: some View {
        Rectangle()
            .fill(Color.white.opacity(0.08))
            .frame(height: 0.8)
            .padding(.leading, leading)
    }
}

private struct TrackingServiceRow<Icon: View>: View {
    let title: String
    let subtitle: String
    @ViewBuilder let icon: () -> Icon

    var body: some View {
        HStack(spacing: 14) {
            icon()
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.inter(16, .semibold))
                    .foregroundStyle(Color.white.opacity(0.95))
                Text(subtitle)
                    .font(.inter(13, .medium))
                    .foregroundStyle(Color.white.opacity(0.48))
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .bold, design: .rounded))
                .foregroundStyle(Color.white.opacity(0.28))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .contentShape(Rectangle())
    }
}

private struct TrackingToggleRow: View {
    let title: String
    let detail: String?
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.inter(15.5, .semibold))
                    .foregroundStyle(Color.white.opacity(0.94))
                if let detail {
                    Text(detail)
                        .font(.inter(12.5, .medium))
                        .foregroundStyle(Color.white.opacity(0.48))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .tint(LineupStyle.highlight)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}

private struct TrackingValueRow: View {
    let title: String
    let value: String

    var body: some View {
        HStack {
            Text(title)
                .font(.inter(15, .medium))
                .foregroundStyle(Color.white.opacity(0.76))
            Spacer()
            Text(value)
                .font(.inter(15, .semibold))
                .foregroundStyle(Color.white.opacity(0.94))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
    }
}

private struct TrackingActionRow: View {
    let title: String
    let symbol: String
    let tint: Color
    var showsChevron: Bool = true

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .semibold, design: .rounded))
                .foregroundStyle(tint)
                .frame(width: 24)
            Text(title)
                .font(.inter(15.5, .semibold))
                .foregroundStyle(Color.white.opacity(0.94))
            Spacer()
            if showsChevron {
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.28))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .contentShape(Rectangle())
    }
}
