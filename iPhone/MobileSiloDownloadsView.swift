import SwiftUI
import UIKit

// MARK: - Downloads Hub Screen (Works 100% Offline)

struct MobileSiloDownloadsScreen: View {
    @Environment(MediaLibrary.self) private var media
    @Environment(MobileSiloDownloadManager.self) private var envDownloads: MobileSiloDownloadManager?
    @Environment(MobileAudiobookPlayer.self) private var envAudiobookPlayer: MobileAudiobookPlayer?

    private var downloads: MobileSiloDownloadManager { envDownloads ?? MobileSiloDownloadManager.shared }
    private var audiobookPlayer: MobileAudiobookPlayer { envAudiobookPlayer ?? MobileAudiobookPlayer.shared }

    enum Filter: String, CaseIterable, Identifiable {
        case all = "All"
        case movies = "Movies"
        case shows = "Shows"
        case audiobooks = "Audiobooks"
        var id: String { rawValue }
    }

    @State private var filter: Filter = .all
    @State private var playingVideo: MobileOfflineVideoSession?
    @State private var pushedSeries: DownloadedSeriesGroup?
    @State private var confirmDeleteAll = false
    @State private var syncing = false

    private struct DownloadedSeriesGroup: Identifiable, Hashable {
        let id: String
        let seriesID: String
        let serverProfileID: UUID
        let title: String
        let posterPath: String?
        let fallbackPosterURL: String?
        let episodes: [SiloLocalDownloadRecord]

        var totalBytes: Int64 {
            episodes.reduce(0) { $0 + $1.effectiveByteSize }
        }
    }

    private var completedMovies: [SiloLocalDownloadRecord] {
        downloads.completedRecords.filter { $0.mediaKind == .movie }
    }

    private var completedAudiobooks: [SiloLocalDownloadRecord] {
        downloads.completedRecords.filter { $0.mediaKind == .audiobook }
    }

    private var downloadedSeries: [DownloadedSeriesGroup] {
        let episodes = downloads.completedRecords.filter { $0.mediaKind == .episode }
        var grouped: [String: [SiloLocalDownloadRecord]] = [:]
        for ep in episodes {
            let key = "\(ep.serverProfileID.uuidString)|\(ep.seriesID ?? ep.contentID)"
            grouped[key, default: []].append(ep)
        }
        return grouped.map { key, list in
            let sorted = list.sorted { lhs, rhs in
                let ls = lhs.seasonNumber ?? 0, rs = rhs.seasonNumber ?? 0
                if ls != rs { return ls < rs }
                return (lhs.episodeNumber ?? 0) < (rhs.episodeNumber ?? 0)
            }
            let first = sorted[0]
            return DownloadedSeriesGroup(
                id: key,
                seriesID: first.seriesID ?? first.contentID,
                serverProfileID: first.serverProfileID,
                title: first.seriesTitle ?? first.title,
                posterPath: sorted.compactMap(\.localSeriesPosterPath).first ?? first.localPosterPath,
                fallbackPosterURL: first.remotePosterURL,
                episodes: sorted
            )
        }
        .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    private var hasAnyDownloads: Bool {
        !downloads.records.isEmpty
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                storageHeaderCard

                if hasAnyDownloads {
                    filterChips
                }

                if let notice = downloads.lastNotice {
                    noticeBanner(notice)
                }

                if !downloads.activeRecords.isEmpty {
                    activeSection
                }

                if !downloads.failedRecords.isEmpty {
                    failedSection
                }

                if downloads.completedRecords.isEmpty && downloads.activeRecords.isEmpty && downloads.failedRecords.isEmpty {
                    emptyState
                } else {
                    completedContent
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 150)
        }
        .scrollIndicators(.hidden)
        .background(LineupStyle.background.ignoresSafeArea())
        .navigationTitle("Downloads")
        .navigationBarTitleDisplayMode(.large)
        .mobileExpandNavigationOnAppear()
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        Task {
                            syncing = true
                            await downloads.reconcileAllServers(media: media)
                            syncing = false
                        }
                    } label: {
                        Label("Sync with Silo", systemImage: "arrow.triangle.2.circlepath")
                    }
                    Toggle(isOn: Binding(
                        get: { downloads.wifiOnlyDownloads },
                        set: { downloads.wifiOnlyDownloads = $0 }
                    )) {
                        Label("Wi-Fi Only Downloads", systemImage: "wifi")
                    }
                    if hasAnyDownloads {
                        Divider()
                        Button(role: .destructive) {
                            confirmDeleteAll = true
                        } label: {
                            Label("Delete All Downloads", systemImage: "trash")
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(LineupPresentationStyle.text)
                }
            }
        }
        .navigationDestination(item: $pushedSeries) { group in
            MobileSiloDownloadedSeriesScreen(
                seriesID: group.seriesID,
                serverProfileID: group.serverProfileID,
                seriesTitle: group.title,
                onPlay: { rec, next in
                    playingVideo = MobileOfflineVideoSession(record: rec, nextEpisode: next)
                }
            )
        }
        .lineupFullScreenCover(item: $playingVideo) { session in
            MobileOfflineVideoPlayerCover(
                session: session,
                onPlayNext: { nextRecord in
                    let seriesEps = downloads.completedRecords
                        .filter { $0.mediaKind == .episode && $0.seriesID == nextRecord.seriesID && $0.serverProfileID == nextRecord.serverProfileID }
                        .sorted {
                            let ls = $0.seasonNumber ?? 0, rs = $1.seasonNumber ?? 0
                            if ls != rs { return ls < rs }
                            return ($0.episodeNumber ?? 0) < ($1.episodeNumber ?? 0)
                        }
                    let nextAfter = seriesEps.firstIndex(where: { $0.id == nextRecord.id })
                        .flatMap { idx in seriesEps.indices.contains(idx + 1) ? seriesEps[idx + 1] : nil }
                    playingVideo = MobileOfflineVideoSession(record: nextRecord, nextEpisode: nextAfter)
                }
            )
        }
        .alert("Delete All Downloads?", isPresented: $confirmDeleteAll) {
            Button("Delete All", role: .destructive) {
                downloads.deleteAllDownloads(media: media)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes all downloaded movies, episodes, and audiobooks from this iPhone. Your Silo library is not affected.")
        }
        .task {
            await downloads.reconcileAllServers(media: media)
        }
    }

    // MARK: - Storage Header

    private var storageHeaderCard: some View {
        HStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(LineupStyle.highlight.opacity(0.16))
                    .frame(width: 44, height: 44)
                Image(systemName: downloads.activeTransferCount > 0 ? "arrow.down.circle.fill" : "internaldrive.fill")
                    .font(.system(size: 19, weight: .bold))
                    .foregroundStyle(LineupStyle.highlight)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(downloads.completedRecords.isEmpty
                     ? "Offline Storage"
                     : "\(SiloDownloadFormatters.bytes(downloads.totalStorageBytes)) Used")
                    .font(.inter(16, .bold))
                    .foregroundStyle(.white)
                let count = downloads.completedRecords.count
                let active = downloads.activeTransferCount
                Text(storageSubtitle(completed: count, active: active))
                    .font(.inter(13, .medium))
                    .foregroundStyle(LineupPanelStyle.quiet)
            }
            Spacer(minLength: 8)
            if syncing {
                ProgressView()
                    .tint(LineupStyle.highlight)
            } else if downloads.wifiOnlyDownloads {
                Label("Wi-Fi", systemImage: "wifi")
                    .font(.inter(11.5, .bold))
                    .foregroundStyle(LineupPanelStyle.quiet)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(Color.white.opacity(0.08), in: Capsule())
            }
        }
        .padding(14)
        .background(LineupPanelStyle.fill, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.8)
        )
    }

    private func storageSubtitle(completed: Int, active: Int) -> String {
        var parts: [String] = []
        if completed > 0 {
            parts.append(completed == 1 ? "1 title ready offline" : "\(completed) titles ready offline")
        }
        if active > 0 {
            parts.append(active == 1 ? "1 in progress" : "\(active) in progress")
        }
        if parts.isEmpty {
            return "Download Silo movies, shows & audiobooks for offline playback"
        }
        return parts.joined(separator: " · ")
    }

    private func noticeBanner(_ text: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "info.circle.fill")
                .foregroundStyle(LineupStyle.highlight)
            Text(text)
                .font(.inter(13, .medium))
                .foregroundStyle(.white.opacity(0.9))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 6)
            Button {
                downloads.clearNotice()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(LineupPanelStyle.quiet)
            }
            .buttonStyle(.plain)
        }
        .padding(12)
        .background(LineupStyle.highlight.opacity(0.14), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    // MARK: - Filter Pills

    private var filterChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Filter.allCases) { tab in
                    let selected = filter == tab
                    Button {
                        withAnimation(.easeOut(duration: 0.16)) { filter = tab }
                    } label: {
                        Text(tab.rawValue)
                            .font(.inter(13.5, selected ? .bold : .semibold))
                            .foregroundStyle(selected ? .white : Color.white.opacity(0.64))
                            .padding(.horizontal, 15)
                            .frame(height: 34)
                            .background(
                                selected ? LineupStyle.highlight.opacity(0.24) : Color.white.opacity(0.07),
                                in: Capsule()
                            )
                            .overlay(
                                Capsule().strokeBorder(
                                    selected ? LineupStyle.highlight.opacity(0.55) : Color.white.opacity(0.08),
                                    lineWidth: selected ? 1 : 0.75
                                )
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - Active & Failed Transfers

    private var activeSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeading("In Progress", count: downloads.activeRecords.count)
            ForEach(downloads.activeRecords) { rec in
                activeTransferRow(rec)
            }
        }
    }

    private var failedSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeading("Needs Attention", count: downloads.failedRecords.count)
            ForEach(downloads.failedRecords) { rec in
                activeTransferRow(rec)
            }
        }
    }

    private func activeTransferRow(_ rec: SiloLocalDownloadRecord) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                MobileDownloadedArtwork(record: rec, size: CGSize(width: 48, height: rec.mediaKind == .audiobook ? 48 : 64))
                VStack(alignment: .leading, spacing: 3) {
                    if let series = rec.seriesTitle, let code = rec.episodeCode {
                        Text("\(series) · \(code)")
                            .font(.inter(11.5, .bold))
                            .foregroundStyle(LineupStyle.highlight)
                            .lineLimit(1)
                    }
                    Text(rec.title)
                        .font(.inter(15, .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(rec.statusSummary)
                        .font(.inter(12.5, .medium))
                        .foregroundStyle(rec.state == .failed ? Color.red.opacity(0.9) : LineupPanelStyle.quiet)
                        .lineLimit(2)
                }
                Spacer(minLength: 6)
                HStack(spacing: 8) {
                    if rec.state == .downloading {
                        transferActionButton("pause.fill", label: "Pause") {
                            downloads.pauseDownload(id: rec.id)
                        }
                    } else if rec.state == .paused {
                        transferActionButton("play.fill", label: "Resume") {
                            downloads.resumeDownload(id: rec.id, client: siloClient(for: rec.serverProfileID))
                        }
                    } else if rec.state == .failed {
                        transferActionButton("arrow.clockwise", label: "Retry") {
                            downloads.retryDownload(id: rec.id, client: siloClient(for: rec.serverProfileID))
                        }
                    }
                    transferActionButton("xmark", label: "Remove", destructive: true) {
                        downloads.deleteDownload(id: rec.id, client: siloClient(for: rec.serverProfileID))
                    }
                }
            }
            if rec.state == .downloading || rec.state == .preparing || rec.state == .paused {
                ProgressView(value: rec.transferProgress)
                    .tint(rec.state == .paused ? Color.white.opacity(0.45) : LineupStyle.highlight)
            }
        }
        .padding(12)
        .background(LineupPanelStyle.fill, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.white.opacity(0.07), lineWidth: 0.75)
        )
    }

    private func transferActionButton(_ symbol: String, label: String, destructive: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(destructive ? Color.red.opacity(0.85) : .white)
                .frame(width: 34, height: 34)
                .background(Color.white.opacity(0.09), in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    // MARK: - Completed Content

    @ViewBuilder
    private var completedContent: some View {
        let showMovies = (filter == .all || filter == .movies) && !completedMovies.isEmpty
        let showSeries = (filter == .all || filter == .shows) && !downloadedSeries.isEmpty
        let showBooks = (filter == .all || filter == .audiobooks) && !completedAudiobooks.isEmpty

        if !showMovies && !showSeries && !showBooks && !downloads.completedRecords.isEmpty {
            Text("No downloaded \(filter.rawValue.lowercased()) yet.")
                .font(.inter(14, .medium))
                .foregroundStyle(LineupPanelStyle.quiet)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, 36)
        }

        if showMovies {
            VStack(alignment: .leading, spacing: 10) {
                sectionHeading("Movies", count: completedMovies.count)
                ForEach(completedMovies) { movie in
                    downloadedItemRow(movie) {
                        playingVideo = MobileOfflineVideoSession(record: movie, nextEpisode: nil)
                    }
                }
            }
        }

        if showSeries {
            VStack(alignment: .leading, spacing: 10) {
                sectionHeading("Shows", count: downloadedSeries.count)
                ForEach(downloadedSeries) { series in
                    downloadedSeriesRow(series)
                }
            }
        }

        if showBooks {
            VStack(alignment: .leading, spacing: 10) {
                sectionHeading("Audiobooks", count: completedAudiobooks.count)
                ForEach(completedAudiobooks) { book in
                    downloadedItemRow(book) {
                        audiobookPlayer.playDownloaded(book, client: siloClient(for: book.serverProfileID), openPlayer: true)
                    }
                }
            }
        }
    }

    private func downloadedSeriesRow(_ series: DownloadedSeriesGroup) -> some View {
        Button {
            pushedSeries = series
        } label: {
            HStack(spacing: 12) {
                MobileDownloadedArtwork(
                    record: series.episodes[0],
                    size: CGSize(width: 52, height: 74),
                    preferSeriesPoster: true
                )
                VStack(alignment: .leading, spacing: 4) {
                    Text(series.title)
                        .font(.inter(16, .bold))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                    let epCount = series.episodes.count
                    Text("\(epCount == 1 ? "1 episode" : "\(epCount) episodes") · \(SiloDownloadFormatters.bytes(series.totalBytes))")
                        .font(.inter(13, .medium))
                        .foregroundStyle(LineupPanelStyle.quiet)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(LineupPanelStyle.quiet)
            }
            .padding(12)
            .background(LineupPanelStyle.fill, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.07), lineWidth: 0.75)
            )
        }
        .buttonStyle(MobileCardButtonStyle())
        .contextMenu {
            Button(role: .destructive) {
                downloads.deleteSeriesDownloads(
                    seriesID: series.seriesID,
                    profileID: series.serverProfileID,
                    client: siloClient(for: series.serverProfileID)
                )
            } label: {
                Label("Remove All Episodes", systemImage: "trash")
            }
        }
    }

    private func downloadedItemRow(_ rec: SiloLocalDownloadRecord, onPlay: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            Button(action: onPlay) {
                HStack(spacing: 12) {
                    MobileDownloadedArtwork(
                        record: rec,
                        size: rec.mediaKind == .audiobook ? CGSize(width: 60, height: 60) : CGSize(width: 52, height: 74)
                    )
                    VStack(alignment: .leading, spacing: 4) {
                        Text(rec.title)
                            .font(.inter(15.5, .bold))
                            .foregroundStyle(.white)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        if rec.mediaKind == .audiobook, let author = rec.authorLine, !author.isEmpty {
                            Text(author)
                                .font(.inter(13, .medium))
                                .foregroundStyle(Color.white.opacity(0.75))
                                .lineLimit(1)
                        }
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.down.circle.fill")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(LineupStyle.highlight)
                            Text(rec.statusSummary)
                                .font(.inter(12.5, .medium))
                                .foregroundStyle(LineupPanelStyle.quiet)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 6)
                }
            }
            .buttonStyle(.plain)

            Button(action: onPlay) {
                Image(systemName: rec.mediaKind == .audiobook ? "headphones" : "play.fill")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(LineupStyle.highlight, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Play \(rec.title)")

            Menu {
                Button(action: onPlay) {
                    Label(rec.mediaKind == .audiobook ? "Listen Offline" : "Play Offline", systemImage: "play.fill")
                }
                Button(role: .destructive) {
                    downloads.deleteDownload(id: rec.id, client: siloClient(for: rec.serverProfileID))
                } label: {
                    Label("Remove Download", systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(LineupPanelStyle.quiet)
                    .frame(width: 30, height: 36)
            }
        }
        .padding(12)
        .background(LineupPanelStyle.fill, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.white.opacity(0.07), lineWidth: 0.75)
        )
    }

    private func sectionHeading(_ title: String, count: Int) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.inter(18, .heavy))
                .foregroundStyle(.white)
            Text("\(count)")
                .font(.interDigits(12, .bold))
                .foregroundStyle(Color.white.opacity(0.65))
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(Color.white.opacity(0.09), in: Capsule())
        }
    }

    private var siloCapabilityIssues: [String] {
        media.profiles
            .filter { $0.brand == .silo }
            .compactMap { downloads.capabilityUnavailableReason(for: $0) }
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "arrow.down.circle")
                .font(.system(size: 46, weight: .light))
                .foregroundStyle(LineupPanelStyle.quiet)
            Text("No Downloads Yet")
                .font(.inter(19, .heavy))
                .foregroundStyle(.white)
            Text("Open any movie, show, or audiobook from your Silo server and tap Download to watch or listen offline.")
                .font(.inter(14, .medium))
                .foregroundStyle(LineupPanelStyle.quiet)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)

            if !siloCapabilityIssues.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(siloCapabilityIssues, id: \.self) { message in
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(Color.orange)
                                .padding(.top, 2)
                            Text(message)
                                .font(.inter(13, .medium))
                                .foregroundStyle(Color.white.opacity(0.88))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Color.orange.opacity(0.32), lineWidth: 0.8)
                )
                .padding(.top, 10)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 64)
    }

    private func siloClient(for profileID: UUID) -> SiloClient? {
        guard let profile = media.profiles.first(where: { $0.id == profileID }) else { return nil }
        return media.siloClient(for: profile)
    }
}

// MARK: - Downloaded Series Episodes Screen

private struct MobileSiloDownloadedSeriesScreen: View {
    @Environment(MediaLibrary.self) private var media
    @Environment(MobileSiloDownloadManager.self) private var envDownloads: MobileSiloDownloadManager?
    private var downloads: MobileSiloDownloadManager { envDownloads ?? MobileSiloDownloadManager.shared }

    let seriesID: String
    let serverProfileID: UUID
    let seriesTitle: String
    let onPlay: (SiloLocalDownloadRecord, SiloLocalDownloadRecord?) -> Void

    private var episodes: [SiloLocalDownloadRecord] {
        downloads.records(forSeries: seriesID, profileID: serverProfileID)
            .filter(\.isCompleted)
            .sorted { lhs, rhs in
                let ls = lhs.seasonNumber ?? 0, rs = rhs.seasonNumber ?? 0
                if ls != rs { return ls < rs }
                return (lhs.episodeNumber ?? 0) < (rhs.episodeNumber ?? 0)
            }
    }

    private var seasonGroups: [(season: Int, items: [SiloLocalDownloadRecord])] {
        var map: [Int: [SiloLocalDownloadRecord]] = [:]
        for ep in episodes {
            map[ep.seasonNumber ?? 1, default: []].append(ep)
        }
        return map.keys.sorted().map { ($0, map[$0] ?? []) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if episodes.isEmpty {
                    Text("All downloaded episodes were removed.")
                        .font(.inter(15, .medium))
                        .foregroundStyle(LineupPanelStyle.quiet)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 60)
                } else {
                    ForEach(seasonGroups, id: \.season) { group in
                        VStack(alignment: .leading, spacing: 10) {
                            Text(group.season == 0 ? "Specials" : "Season \(group.season)")
                                .font(.inter(18, .heavy))
                                .foregroundStyle(.white)
                            ForEach(group.items) { ep in
                                episodeRow(ep)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 140)
        }
        .background(LineupStyle.background.ignoresSafeArea())
        .navigationTitle(seriesTitle)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func episodeRow(_ ep: SiloLocalDownloadRecord) -> some View {
        let nextEp = episodes.firstIndex(where: { $0.id == ep.id })
            .flatMap { idx in episodes.indices.contains(idx + 1) ? episodes[idx + 1] : nil }
        return HStack(spacing: 12) {
            Button {
                onPlay(ep, nextEp)
            } label: {
                HStack(spacing: 12) {
                    MobileDownloadedArtwork(record: ep, size: CGSize(width: 96, height: 56))
                    VStack(alignment: .leading, spacing: 3) {
                        if let code = ep.episodeCode {
                            Text(code)
                                .font(.inter(11.5, .bold))
                                .foregroundStyle(LineupStyle.highlight)
                        }
                        Text(ep.title)
                            .font(.inter(14.5, .bold))
                            .foregroundStyle(.white)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        Text(ep.statusSummary)
                            .font(.inter(12, .medium))
                            .foregroundStyle(LineupPanelStyle.quiet)
                    }
                    Spacer(minLength: 6)
                }
            }
            .buttonStyle(.plain)

            Button {
                let client = media.profiles.first(where: { $0.id == serverProfileID }).flatMap { media.siloClient(for: $0) }
                downloads.deleteDownload(id: ep.id, client: client)
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.red.opacity(0.85))
                    .frame(width: 34, height: 34)
                    .background(Color.white.opacity(0.08), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove \(ep.title)")
        }
        .padding(11)
        .background(LineupPanelStyle.fill, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .strokeBorder(Color.white.opacity(0.07), lineWidth: 0.75)
        )
    }
}

// MARK: - Offline Video Player Cover (Local File + Manifest + Subtitles + Markers + Progress Queue)

struct MobileOfflineVideoSession: Identifiable, Hashable {
    var id: String { record.id + "|" + (startsOver ? "start" : "resume") }
    let record: SiloLocalDownloadRecord
    let nextEpisode: SiloLocalDownloadRecord?
    var startsOver: Bool = false
}

struct MobileOfflineVideoPlayerCover: View {
    @Environment(MediaLibrary.self) private var media
    @Environment(\.dismiss) private var dismiss
    let session: MobileOfflineVideoSession
    var onPlayNext: ((SiloLocalDownloadRecord) -> Void)? = nil

    @State private var trackingSessionID = UUID()

    var body: some View {
        let downloads = MobileSiloDownloadManager.shared
        let rec = session.record
        if let localURL = downloads.localMediaURL(for: rec) {
            let manifest = downloads.localManifest(for: rec)
            let offlineItem = rec.asOfflineMediaItem()
            let offlineSubs = downloads.localSubtitleFiles(for: rec).map {
                MobilePlaybackController.OfflineSubtitleTrack(url: $0.url, title: $0.title, language: $0.language)
            }
            let synopsis = Self.synopsis(for: rec, manifest: manifest)
            let nextOffer: MobileNextEpisodeOffer? = session.nextEpisode.map { next in
                MobileNextEpisodeOffer(code: next.episodeCode, title: next.title) {
                    onPlayNext?(next)
                }
            }

            MobilePlayerView(
                name: rec.title,
                urls: [localURL],
                isLive: false,
                sourceQuality: rec.qualityDisplayLabel,
                sourceChapters: manifest?.playbackChapters ?? [],
                offlineSubtitles: offlineSubs,
                synopsis: synopsis,
                segmentsLookup: { manifest?.offlinePlaybackSegments },
                trackMemoryShow: rec.mediaKind == .episode ? MobileTrackMemory.showKey(seriesName: rec.seriesTitle) : nil,
                initialPosition: session.startsOver ? nil : media.resumePosition(for: offlineItem),
                onProgress: { position, duration in
                    media.trackPlayback(of: offlineItem, position: position, duration: duration, sessionID: trackingSessionID)
                    downloads.queueOfflineProgress(
                        profileID: rec.serverProfileID,
                        mediaItemID: rec.progressMediaItemID,
                        positionSeconds: position,
                        durationSeconds: duration,
                        isAudiobook: false
                    )
                },
                nextEpisode: nextOffer,
                onReachedEnd: {
                    media.completePlayback(of: offlineItem, sessionID: trackingSessionID)
                    let finalDur = max(rec.durationSeconds, 1)
                    downloads.queueOfflineProgress(
                        profileID: rec.serverProfileID,
                        mediaItemID: rec.progressMediaItemID,
                        positionSeconds: finalDur,
                        durationSeconds: finalDur,
                        isAudiobook: false
                    )
                }
            )
            .onDisappear {
                // If online, try flushing offline progress right away.
                if let profile = media.profiles.first(where: { $0.id == rec.serverProfileID }),
                   let client = media.siloClient(for: profile) {
                    Task { await downloads.flushOfflineProgress(for: profile.id, client: client) }
                }
            }
        } else {
            VStack(spacing: 16) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 38, weight: .semibold))
                    .foregroundStyle(LineupStyle.highlight)
                Text("Downloaded file couldn't be found.")
                    .font(.inter(16, .bold))
                    .foregroundStyle(.white)
                Button("Close") { dismiss() }
                    .lineupProminentButton()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.black.ignoresSafeArea())
        }
    }

    private static func synopsis(for rec: SiloLocalDownloadRecord, manifest: SiloDownloadManifest?) -> MobilePlayerSynopsis {
        let heading: String
        if let series = rec.seriesTitle, !series.isEmpty {
            heading = [series, rec.episodeCode, rec.title].compactMap { $0 }.joined(separator: " · ")
        } else {
            heading = rec.title
        }
        let year = (manifest?.year ?? rec.year).map(String.init)
        let runtime = rec.durationSeconds > 60 ? "\(Int((rec.durationSeconds / 60).rounded()))m" : nil
        let detail = [year, runtime, manifest?.content_rating ?? rec.contentRating, "Downloaded"]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
        return MobilePlayerSynopsis(heading: heading, detail: detail, overview: manifest?.overview ?? rec.overview)
    }
}

// MARK: - Local Artwork Thumbnail (Offline-First)

struct MobileDownloadedArtwork: View {
    let record: SiloLocalDownloadRecord
    let size: CGSize
    var preferSeriesPoster: Bool = false

    private var localImage: UIImage? {
        let downloads = MobileSiloDownloadManager.shared
        let url = preferSeriesPoster
            ? (downloads.localSeriesPosterURL(for: record) ?? downloads.localPosterURL(for: record))
            : (downloads.localPosterURL(for: record) ?? downloads.localSeriesPosterURL(for: record))
        guard let url, let data = try? Data(contentsOf: url) else { return nil }
        return UIImage(data: data)
    }

    var body: some View {
        Group {
            if let image = localImage {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else if let remote = record.remotePosterURL.flatMap(URL.init(string:)) {
                MobileLibraryArtView(url: remote, pixels: Int(max(size.width, size.height) * 3)) { loaded in
                    if let loaded { loaded.resizable().scaledToFill() }
                    else { placeholder }
                }
            } else {
                placeholder
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.75)
        )
    }

    private var placeholder: some View {
        ZStack {
            LinearGradient(
                colors: [LineupStyle.raised, LineupStyle.surface],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Image(systemName: record.mediaKind == .audiobook ? "headphones" : "film")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.42))
        }
    }
}

// MARK: - Silo Header Downloads Button (with Live Progress Ring)

struct MobileSiloDownloadsHeaderButton: View {
    @Environment(MobileSiloDownloadManager.self) private var envDownloads: MobileSiloDownloadManager?
    private var downloads: MobileSiloDownloadManager { envDownloads ?? MobileSiloDownloadManager.shared }
    let action: () -> Void

    var body: some View {
        let activeCount = downloads.activeTransferCount
        let progress = downloads.aggregateActiveProgress

        Button(action: action) {
            ZStack {
                Circle().fill(LineupPresentationStyle.row)
                if let progress, activeCount > 0 {
                    Circle()
                        .stroke(Color.white.opacity(0.16), lineWidth: 2.2)
                        .padding(1.5)
                    Circle()
                        .trim(from: 0, to: max(0.06, progress))
                        .stroke(LineupStyle.highlight, style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .padding(1.5)
                } else {
                    Circle().strokeBorder(LineupPresentationStyle.border, lineWidth: 0.85)
                }
                Image(systemName: activeCount > 0 ? "arrow.down" : "arrow.down.circle")
                    .font(.system(size: 15.5, weight: .bold))
                    .foregroundStyle(activeCount > 0 ? LineupStyle.highlight : LineupPresentationStyle.text)
            }
            .frame(width: 40, height: 40)
            .overlay(alignment: .topTrailing) {
                if activeCount > 0 {
                    Text("\(activeCount)")
                        .font(.interDigits(10, .black))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(LineupStyle.highlight, in: Capsule())
                        .offset(x: 4, y: -3)
                }
            }
        }
        .buttonStyle(MobileCardButtonStyle())
        .accessibilityLabel(activeCount > 0 ? "Downloads, \(activeCount) active" : "Downloads")
    }
}

// MARK: - Reusable Detail Screen Download Button + Quality Sheet

struct MobileSiloDownloadButton: View {
    @Environment(MobileSiloDownloadManager.self) private var envDownloads: MobileSiloDownloadManager?
    private var downloads: MobileSiloDownloadManager { envDownloads ?? MobileSiloDownloadManager.shared }

    let record: SiloLocalDownloadRecord?
    let capability: SiloDownloadCapability?
    let isAudioOnly: Bool
    var buttonSize: CGFloat = 46
    let onStartQuality: (String) -> Void
    var onPlayOffline: ((SiloLocalDownloadRecord) -> Void)? = nil
    let client: SiloClient?

    @State private var showingQualityPicker = false
    @State private var showingManageSheet = false

    var body: some View {
        Button {
            if record != nil {
                showingManageSheet = true
            } else if isAudioOnly {
                onStartQuality("original")
            } else if let options = capability?.resolvedQualityOptions, options.count > 1 {
                showingQualityPicker = true
            } else {
                onStartQuality(capability?.quality_presets.first ?? "original")
            }
        } label: {
            ZStack {
                if let record, record.state.isActive {
                    Circle()
                        .stroke(Color.white.opacity(0.18), lineWidth: 2.5)
                        .frame(width: 24, height: 24)
                    Circle()
                        .trim(from: 0, to: max(0.08, record.transferProgress))
                        .stroke(LineupStyle.highlight, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .frame(width: 24, height: 24)
                    Image(systemName: record.state == .preparing ? "hourglass" : "arrow.down")
                        .font(.system(size: 10, weight: .heavy))
                        .foregroundStyle(LineupStyle.highlight)
                } else {
                    Image(systemName: buttonSymbol)
                        .font(.system(size: 20, weight: .semibold))
                        .symbolRenderingMode(.monochrome)
                }
            }
            .frame(width: buttonSize, height: buttonSize)
        }
        .buttonStyle(MobileLibraryDetailButtonStyle(selected: record?.isCompleted == true))
        .accessibilityLabel(accessibilityTitle)
        .lineupSheet(isPresented: $showingQualityPicker) {
            MobileSiloQualityPickerSheet(
                title: "Download Quality",
                options: capability?.resolvedQualityOptions ?? [SiloDownloadQualityOption(preset: "original", bitrate_kbps: nil, max_height: nil)]
            ) { chosen in
                showingQualityPicker = false
                onStartQuality(chosen)
            }
            .presentationDetents([.medium])
        }
        .lineupSheet(isPresented: $showingManageSheet) {
            if let record {
                MobileSiloDownloadManageSheet(
                    record: record,
                    onPlayOffline: onPlayOffline.map { handler in
                        {
                            showingManageSheet = false
                            handler(record)
                        }
                    },
                    onPause: {
                        downloads.pauseDownload(id: record.id)
                        showingManageSheet = false
                    },
                    onResume: {
                        downloads.resumeDownload(id: record.id, client: client)
                        showingManageSheet = false
                    },
                    onRetry: {
                        downloads.retryDownload(id: record.id, client: client)
                        showingManageSheet = false
                    },
                    onDelete: {
                        downloads.deleteDownload(id: record.id, client: client)
                        showingManageSheet = false
                    }
                )
                .presentationDetents([.height(310)])
            }
        }
    }

    private var buttonSymbol: String {
        guard let record else { return "arrow.down.to.line" }
        switch record.state {
        case .completed: return "arrow.down.circle.fill"
        case .paused: return "pause.circle"
        case .failed: return "exclamationmark.arrow.circlepath"
        default: return "arrow.down.to.line"
        }
    }

    private var accessibilityTitle: String {
        guard let record else { return "Download" }
        switch record.state {
        case .completed: return "Downloaded"
        case .downloading, .preparing, .queued: return "Downloading"
        case .paused: return "Download Paused"
        case .failed: return "Download Failed"
        case .revoked: return "Download Revoked"
        }
    }
}

struct MobileSiloQualityPickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let options: [SiloDownloadQualityOption]
    let onSelect: (String) -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    LineupPresentationHeading(title: title, symbol: "arrow.down.circle", detail: "Choose the video quality saved to this iPhone.")
                        .padding(.bottom, 6)

                    ForEach(options) { option in
                        Button {
                            onSelect(option.preset)
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: option.preset == "original" ? "sparkles" : "arrow.down.circle")
                                    .font(.system(size: 16, weight: .bold))
                                    .foregroundStyle(LineupStyle.highlight)
                                    .frame(width: 34, height: 34)
                                    .background(LineupStyle.highlight.opacity(0.14), in: Circle())

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(option.displayTitle)
                                        .font(.inter(16, .bold))
                                        .foregroundStyle(.white)
                                    if let detail = option.detailSubtitle {
                                        Text(detail)
                                            .font(.inter(13, .medium))
                                            .foregroundStyle(LineupPanelStyle.quiet)
                                    }
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 12, weight: .bold))
                                    .foregroundStyle(LineupPanelStyle.quiet)
                            }
                            .padding(14)
                            .background(LineupPresentationStyle.row, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .strokeBorder(LineupPresentationStyle.border, lineWidth: 0.75)
                            )
                        }
                        .buttonStyle(MobileCardButtonStyle())
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 16)
            }
            .background(LineupPresentationStyle.ground.ignoresSafeArea())
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Cancel") { dismiss() }
                        .font(.inter(15, .semibold))
                        .foregroundStyle(LineupPresentationStyle.text)
                }
            }
        }
    }
}

private struct MobileSiloDownloadManageSheet: View {
    @Environment(\.dismiss) private var dismiss
    let record: SiloLocalDownloadRecord
    let onPlayOffline: (() -> Void)?
    let onPause: () -> Void
    let onResume: () -> Void
    let onRetry: () -> Void
    let onDelete: () -> Void

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                LineupPresentationHeading(title: record.title, symbol: "arrow.down.circle", detail: record.statusSummary)

                if record.state == .downloading || record.state == .preparing || record.state == .paused {
                    ProgressView(value: record.transferProgress)
                        .tint(LineupStyle.highlight)
                }

                VStack(spacing: 10) {
                    if record.isCompleted, let onPlayOffline {
                        sheetButton("Play Downloaded", symbol: record.mediaKind == .audiobook ? "headphones" : "play.fill", prominent: true, action: onPlayOffline)
                    }
                    if record.state == .downloading {
                        sheetButton("Pause Download", symbol: "pause.fill", action: onPause)
                    } else if record.state == .paused {
                        sheetButton("Resume Download", symbol: "play.fill", prominent: true, action: onResume)
                    } else if record.state == .failed {
                        sheetButton("Retry Download", symbol: "arrow.clockwise", prominent: true, action: onRetry)
                    }
                    sheetButton(
                        record.isCompleted ? "Remove Download" : "Cancel Download",
                        symbol: "trash",
                        destructive: true,
                        action: onDelete
                    )
                }
                Spacer(minLength: 0)
            }
            .padding(18)
            .background(LineupPresentationStyle.ground.ignoresSafeArea())
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .font(.inter(15, .semibold))
                        .foregroundStyle(LineupPresentationStyle.text)
                }
            }
        }
    }

    private func sheetButton(_ title: String, symbol: String, prominent: Bool = false, destructive: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 15, weight: .bold))
                Text(title)
                    .font(.inter(15.5, .bold))
                Spacer()
            }
            .foregroundStyle(destructive ? Color.red : (prominent ? .white : LineupPresentationStyle.text))
            .padding(.horizontal, 16)
            .frame(height: 48)
            .background(
                prominent ? LineupStyle.highlight : (destructive ? Color.red.opacity(0.14) : LineupPresentationStyle.row),
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
        }
        .buttonStyle(MobileCardButtonStyle())
    }
}
