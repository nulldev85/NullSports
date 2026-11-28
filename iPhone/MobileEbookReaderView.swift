#if os(iOS)
import SwiftUI
import WebKit
import PDFKit
import UIKit

/// Flagship full-screen eBook Reader for Silo eBooks (EPUB, Kindle→EPUB, and PDF).
/// Combines Apple Books-grade typography, 5 curated themes, paginated & continuous
/// scroll modes, live text highlighting & notes synced with Silo v2, bookmarks,
/// full-text search, chapter scrubber, and Lineup's Liquid Glass chrome.
struct MobileEbookReaderView: View {
    @Environment(\.dismiss) private var dismiss

    let detail: SiloEbookDetail
    let file: SiloEbookFile
    let profile: MediaServerProfile
    let client: SiloClient
    var initialLocation: String? = nil

    // Book loading state
    @State private var loading = true
    @State private var loadError: String?
    @State private var epubBook: MobileEPUBBook?
    @State private var pdfDocument: PDFDocument?

    // Reading position state
    @State private var spineIndex = 0
    @State private var chapterFraction: Double = 0
    @State private var pageInChapter = 1
    @State private var pagesInChapter = 1
    @State private var pdfPageIndex = 0
    @State private var pdfPageCount = 1
    @State private var pendingScrollFraction: Double? = nil
    @State private var pendingSearchHighlight: String? = nil

    // Reader UI & chrome state
    @State private var settings = SiloEbookReaderSettings.load()
    @State private var chromeVisible = false
    @State private var showingTypography = false
    @State private var showingContents = false
    @State private var contentsTab: ContentsTab = .chapters
    @State private var showingSearch = false
    @State private var searchQuery = ""
    @State private var epubSearchHits: [MobileEPUBBook.SearchHit] = []
    @State private var pdfSearchHits: [(page: Int, snippet: String)] = []
    @State private var screenBrightness: Double = Double(UIScreen.main.brightness)

    // Annotations & text selection state
    @State private var annotations: [SiloEbookAnnotation] = []
    @State private var activeSelectionText: String? = nil
    @State private var activeSelectionNote = ""
    @State private var showingNoteComposer = false
    @State private var pendingHighlightColor: SiloEbookHighlightColor = .yellow

    // Bridge controller for WKWebView
    @StateObject private var webBridge = EPUBWebBridge()

    // Scrubber state
    @State private var isScrubbing = false
    @State private var scrubValue: Double = 0
    @State private var progressSyncTask: Task<Void, Never>?

    enum ContentsTab: String, CaseIterable, Identifiable {
        case chapters = "Contents"
        case bookmarks = "Bookmarks"
        case highlights = "Highlights"
        var id: String { rawValue }
    }

    private var currentChapterTitle: String {
        if let book = epubBook, book.spine.indices.contains(spineIndex) {
            return book.spine[spineIndex].title
        }
        if pdfDocument != nil {
            return "Page \(pdfPageIndex + 1) of \(max(1, pdfPageCount))"
        }
        return detail.title
    }

    private var overallProgress: Double {
        if let book = epubBook {
            return book.overallProgress(spineIndex: spineIndex, chapterFraction: chapterFraction)
        }
        if pdfPageCount > 1 {
            return Double(pdfPageIndex) / Double(pdfPageCount - 1)
        }
        return 0
    }

    private var currentLocationToken: String {
        if pdfDocument != nil {
            return SiloEbookProgress.pdfLocation(pageIndex: pdfPageIndex)
        }
        return SiloEbookProgress.chapterLocation(spineIndex: spineIndex, fraction: chapterFraction)
    }

    private var isCurrentLocationBookmarked: Bool {
        annotations.contains { ann in
            guard ann.kind == .bookmark else { return false }
            if pdfDocument != nil {
                return ann.parsedPDFPageIndex == pdfPageIndex
            }
            guard let loc = ann.parsedChapterLocation else { return false }
            return loc.spineIndex == spineIndex && abs(loc.fraction - chapterFraction) < 0.06
        }
    }

    private var bookmarks: [SiloEbookAnnotation] {
        annotations.filter { $0.kind == .bookmark }.sorted { $0.updatedAt > $1.updatedAt }
    }

    private var highlights: [SiloEbookAnnotation] {
        annotations.filter { $0.kind != .bookmark }.sorted { $0.updatedAt > $1.updatedAt }
    }

    var body: some View {
        ZStack {
            settings.theme.backgroundColor.ignoresSafeArea()

            if loading {
                loadingState
            } else if let loadError {
                errorState(loadError)
            } else if let book = epubBook {
                epubReaderCanvas(book)
            } else if let pdf = pdfDocument {
                pdfReaderCanvas(pdf)
            }

            // Floating text-selection Highlight & Note bar
            if let selection = activeSelectionText, !selection.isEmpty {
                VStack {
                    Spacer()
                    selectionHighlightBar(selection)
                        .padding(.horizontal, 16)
                        .padding(.bottom, chromeVisible ? 124 : 46)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }

            // Distraction-free Lineup Liquid Glass Reader Chrome
            if chromeVisible && !loading && loadError == nil {
                readerChromeOverlay
                    .transition(.opacity)
            }
        }
        .statusBarHidden(!chromeVisible)
        .preferredColorScheme(settings.theme.isDark ? .dark : .light)
        .animation(.easeInOut(duration: 0.20), value: chromeVisible)
        .animation(.spring(response: 0.28, dampingFraction: 0.86), value: activeSelectionText != nil)
        .task {
            await loadBookAndAnnotations()
        }
        .onChange(of: settings) { _, updated in
            updated.save()
            UIApplication.shared.isIdleTimerDisabled = updated.keepScreenAwake
            webBridge.applySettings(updated)
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            progressSyncTask?.cancel()
            flushProgressNow()
        }
        .sheet(isPresented: $showingTypography) {
            typographySheet
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showingContents) {
            contentsSheet
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showingSearch) {
            searchSheet
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showingNoteComposer) {
            noteComposerSheet
                .presentationDetents([.medium])
                .presentationDragIndicator(.visible)
        }
    }

    // MARK: - Loading & Error States

    private var loadingState: some View {
        ZStack {
            if let cover = detail.posterURL {
                Color.clear
                    .overlay {
                        AsyncImage(url: cover) { phase in
                            if case .success(let image) = phase {
                                image.resizable().scaledToFill()
                                    .blur(radius: 56, opaque: true)
                                    .opacity(0.26)
                            }
                        }
                    }
                    .clipped()
                    .ignoresSafeArea()
            }

            VStack(spacing: 20) {
                if let cover = detail.posterURL {
                    MobileAudiobookCoverImage(url: cover, pixels: 480, fallbackSymbol: "book.closed.fill")
                        .frame(width: 124, height: 186)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
                        )
                        .shadow(color: .black.opacity(0.50), radius: 22, y: 12)
                }

                VStack(spacing: 6) {
                    Text(detail.title)
                        .font(.inter(17, .bold))
                        .foregroundStyle(settings.theme.foregroundColor)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                            .tint(LineupStyle.highlight)
                        Text("Preparing \(file.displayFormat)…")
                            .font(.inter(13, .medium))
                            .foregroundStyle(settings.theme.foregroundColor.opacity(0.58))
                    }
                }
                .padding(.horizontal, 36)

                Button {
                    dismiss()
                } label: {
                    Text("Cancel")
                        .font(.inter(13.5, .semibold))
                        .foregroundStyle(settings.theme.foregroundColor.opacity(0.75))
                        .padding(.horizontal, 20).padding(.vertical, 9)
                        .background(settings.theme.foregroundColor.opacity(0.09), in: Capsule())
                }
                .buttonStyle(.plain)
                .padding(.top, 4)
            }
        }
    }

    private func errorState(_ message: String) -> some View {
        ZStack {
            if let cover = detail.posterURL {
                Color.clear
                    .overlay {
                        AsyncImage(url: cover) { phase in
                            if case .success(let image) = phase {
                                image.resizable().scaledToFill()
                                    .blur(radius: 56, opaque: true)
                                    .opacity(0.22)
                            }
                        }
                    }
                    .clipped()
                    .ignoresSafeArea()
            }

            VStack(spacing: 18) {
                ZStack {
                    Circle()
                        .fill(Color.white.opacity(0.07))
                        .frame(width: 60, height: 60)
                        .overlay(Circle().strokeBorder(Color.white.opacity(0.12), lineWidth: 0.9))
                    Image(systemName: "book.closed")
                        .font(.system(size: 24, weight: .semibold, design: .rounded))
                        .foregroundStyle(Color.white.opacity(0.88))
                }

                VStack(spacing: 6) {
                    Text("Couldn’t Open Book")
                        .font(.inter(19, .bold))
                        .foregroundStyle(.white)
                    Text(message)
                        .font(.inter(13.5, .regular))
                        .foregroundStyle(Color.white.opacity(0.68))
                        .multilineTextAlignment(.center)
                        .lineSpacing(3)
                }

                HStack(spacing: 10) {
                    Button {
                        Task { await loadBookAndAnnotations(forceRefresh: true) }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 13, weight: .bold))
                            Text("Try Again")
                                .font(.inter(14, .bold))
                        }
                        .padding(.horizontal, 20)
                        .frame(height: 44)
                    }
                    .buttonStyle(MobileLibraryDetailButtonStyle(selected: true))

                    Button {
                        dismiss()
                    } label: {
                        Text("Close")
                            .font(.inter(14, .semibold))
                            .padding(.horizontal, 20)
                            .frame(height: 44)
                    }
                    .buttonStyle(MobileLibraryDetailButtonStyle(selected: false))
                }
                .padding(.top, 4)
            }
            .padding(24)
            .frame(maxWidth: 330)
            .lineupPresentationSurface(RoundedRectangle(cornerRadius: 24, style: .continuous))
            .shadow(color: .black.opacity(0.55), radius: 28, y: 14)
            .padding(.horizontal, 24)
        }
        .environment(\.colorScheme, .dark)
    }

    // MARK: - EPUB Reading Canvas

    private func epubReaderCanvas(_ book: MobileEPUBBook) -> some View {
        let currentItem = book.spine[min(max(spineIndex, 0), book.spine.count - 1)]
        let chapterHighlights = annotations.filter { ann in
            guard ann.kind != .bookmark, !ann.selectedText.isEmpty else { return false }
            return ann.parsedChapterLocation?.spineIndex == spineIndex
        }

        return VStack(spacing: 0) {
            // Whisper-clean top running header (visible when chrome is hidden)
            HStack {
                Text(detail.title)
                    .font(.inter(11, .semibold))
                    .foregroundStyle(settings.theme.foregroundColor.opacity(chromeVisible ? 0 : 0.36))
                    .lineLimit(1)
                Spacer()
                if isCurrentLocationBookmarked && !chromeVisible {
                    Image(systemName: "bookmark.fill")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(LineupStyle.highlight.opacity(0.85))
                }
            }
            .padding(.horizontal, 22)
            .padding(.top, 4)
            .frame(height: 22)

            EPUBWebViewRepresentable(
                bridge: webBridge,
                chapterURL: currentItem.fileURL,
                readAccessRoot: book.rootDirectory,
                settings: settings,
                initialFraction: pendingScrollFraction,
                highlights: chapterHighlights,
                searchTerm: pendingSearchHighlight,
                onMetricsChanged: { frac, page, total in
                    chapterFraction = frac
                    pageInChapter = page
                    pagesInChapter = max(1, total)
                    pendingScrollFraction = nil
                    pendingSearchHighlight = nil
                    if !isScrubbing {
                        scrubValue = book.overallProgress(spineIndex: spineIndex, chapterFraction: frac)
                    }
                    scheduleProgressSave()
                },
                onTapZone: { zone in
                    if activeSelectionText != nil {
                        activeSelectionText = nil
                        webBridge.clearSelection()
                        return
                    }
                    switch zone {
                    case .center:
                        chromeVisible.toggle()
                    case .left:
                        if settings.readingMode == .paginated {
                            turnPageBackward()
                        } else {
                            chromeVisible.toggle()
                        }
                    case .right:
                        if settings.readingMode == .paginated {
                            turnPageForward()
                        } else {
                            chromeVisible.toggle()
                        }
                    }
                },
                onChapterEdgeSwipe: { delta in
                    if delta > 0 { goToNextChapter(startAtEnd: false) }
                    else { goToPreviousChapter(startAtEnd: true) }
                },
                onSelectionChanged: { text in
                    activeSelectionText = text?.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            // Whisper-clean bottom reading footer
            HStack(spacing: 8) {
                Text(currentChapterTitle)
                    .font(.inter(11, .medium))
                    .foregroundStyle(settings.theme.foregroundColor.opacity(0.44))
                    .lineLimit(1)
                Spacer(minLength: 6)
                if settings.readingMode == .paginated && pagesInChapter > 1 {
                    Text("\(pageInChapter) of \(pagesInChapter)")
                        .font(.interDigits(11, .semibold))
                        .foregroundStyle(settings.theme.foregroundColor.opacity(0.46))
                    Text("·")
                        .foregroundStyle(settings.theme.foregroundColor.opacity(0.26))
                }
                let mins = book.estimatedMinutesLeftInChapter(spineIndex: spineIndex, chapterFraction: chapterFraction)
                Text("\(mins)m left")
                    .font(.interDigits(11, .medium))
                    .foregroundStyle(settings.theme.foregroundColor.opacity(0.40))
                Text("·")
                    .foregroundStyle(settings.theme.foregroundColor.opacity(0.26))
                Text("\(Int((overallProgress * 100).rounded()))%")
                    .font(.interDigits(11, .bold))
                    .foregroundStyle(settings.theme.foregroundColor.opacity(0.56))
            }
            .padding(.horizontal, 22)
            .padding(.bottom, 6)
            .frame(height: 26)
            .opacity(chromeVisible ? 0 : 1)
        }
    }

    // MARK: - Native PDFKit Canvas

    private func pdfReaderCanvas(_ document: PDFDocument) -> some View {
        VStack(spacing: 0) {
            PDFKitReaderRepresentable(
                document: document,
                pageIndex: $pdfPageIndex,
                theme: settings.theme,
                readingMode: settings.readingMode,
                onTapCenter: { chromeVisible.toggle() }
            )
            .ignoresSafeArea(edges: .horizontal)
            .onChange(of: pdfPageIndex) { _, page in
                if !isScrubbing && pdfPageCount > 1 {
                    scrubValue = Double(page) / Double(pdfPageCount - 1)
                }
                scheduleProgressSave()
            }

            HStack {
                Text(detail.title)
                    .font(.inter(11, .medium))
                    .foregroundStyle(settings.theme.foregroundColor.opacity(0.44))
                    .lineLimit(1)
                Spacer()
                Text("Page \(pdfPageIndex + 1) of \(max(1, pdfPageCount)) · \(Int((overallProgress * 100).rounded()))%")
                    .font(.interDigits(11, .semibold))
                    .foregroundStyle(settings.theme.foregroundColor.opacity(0.54))
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 6)
            .frame(height: 26)
            .opacity(chromeVisible ? 0 : 1)
        }
    }

    // MARK: - Editorial Translucent Reader Chrome (matching Lineup's sleek minimal aesthetic)

    private var readerChromeOverlay: some View {
        VStack(spacing: 0) {
            // Sleek full-bleed top navigation bar
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        flushProgressNow()
                        dismiss()
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 15, weight: .bold, design: .rounded))
                            .foregroundStyle(.white.opacity(0.92))
                            .frame(width: 36, height: 36)
                            .background(Color.white.opacity(0.08), in: Circle())
                            .overlay(Circle().strokeBorder(Color.white.opacity(0.12), lineWidth: 0.7))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Close Reader")

                    VStack(alignment: .leading, spacing: 1) {
                        Text(detail.title)
                            .font(.inter(14, .bold))
                            .foregroundStyle(.white.opacity(0.95))
                            .lineLimit(1)
                        Text(currentChapterTitle)
                            .font(.inter(11.5, .medium))
                            .foregroundStyle(.white.opacity(0.55))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    HStack(spacing: 4) {
                        chromeIconButton("magnifyingglass", label: "Search in Book") {
                            showingSearch = true
                        }
                        chromeIconButton(
                            isCurrentLocationBookmarked ? "bookmark.fill" : "bookmark",
                            label: isCurrentLocationBookmarked ? "Remove Bookmark" : "Bookmark Page",
                            accented: isCurrentLocationBookmarked
                        ) {
                            toggleCurrentBookmark()
                        }
                        chromeIconButton("textformat.size", label: "Appearance & Typography") {
                            showingTypography = true
                        }
                        chromeIconButton("list.bullet", label: "Contents, Bookmarks & Highlights") {
                            showingContents = true
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 12)
            }
            .background {
                Rectangle()
                    .fill(.ultraThinMaterial)
                    .overlay(Color(red: 0.05, green: 0.055, blue: 0.075).opacity(0.68))
                    .overlay(alignment: .bottom) {
                        Rectangle().fill(Color.white.opacity(0.09)).frame(height: 0.5)
                    }
                    .ignoresSafeArea(edges: .top)
            }

            Spacer()

            // Sleek full-bleed bottom reading scrubber bar (custom slim track, no clunky UISlider)
            VStack(spacing: 12) {
                HStack(spacing: 12) {
                    if epubBook != nil {
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            goToPreviousChapter(startAtEnd: false)
                        } label: {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(.white.opacity(spineIndex > 0 ? 0.86 : 0.25))
                                .frame(width: 30, height: 30)
                                .background(Color.white.opacity(0.07), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .disabled(spineIndex <= 0)
                        .accessibilityLabel("Previous Chapter")
                    }

                    readerScrubberTrack

                    if let book = epubBook {
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            goToNextChapter(startAtEnd: false)
                        } label: {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(.white.opacity(spineIndex + 1 < book.spine.count ? 0.86 : 0.25))
                                .frame(width: 30, height: 30)
                                .background(Color.white.opacity(0.07), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .disabled(spineIndex + 1 >= book.spine.count)
                        .accessibilityLabel("Next Chapter")
                    }
                }

                HStack(spacing: 8) {
                    Text(isScrubbing ? previewTitle(forProgress: scrubValue) : currentChapterTitle)
                        .font(.inter(12, .semibold))
                        .foregroundStyle(.white.opacity(0.80))
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    if let book = epubBook, !isScrubbing {
                        let mins = book.estimatedMinutesLeftInChapter(spineIndex: spineIndex, chapterFraction: chapterFraction)
                        Text("\(mins)m left")
                            .font(.interDigits(11.5, .medium))
                            .foregroundStyle(.white.opacity(0.46))
                        Text("·")
                            .foregroundStyle(.white.opacity(0.28))
                    }
                    Text("\(Int(((isScrubbing ? scrubValue : overallProgress) * 100).rounded()))%")
                        .font(.interDigits(12, .bold))
                        .foregroundStyle(.white.opacity(0.92))
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 14)
            .padding(.bottom, 12)
            .background {
                Rectangle()
                    .fill(.ultraThinMaterial)
                    .overlay(Color(red: 0.05, green: 0.055, blue: 0.075).opacity(0.72))
                    .overlay(alignment: .top) {
                        Rectangle().fill(Color.white.opacity(0.09)).frame(height: 0.5)
                    }
                    .ignoresSafeArea(edges: .bottom)
            }
        }
        .environment(\.colorScheme, .dark)
    }

    /// Custom ultra-slim Apple Books / Lineup scrubber track (replaces chunky default UISlider).
    private var readerScrubberTrack: some View {
        GeometryReader { geo in
            let width = max(1, geo.size.width)
            let progress = min(1, max(0, isScrubbing ? scrubValue : overallProgress))
            let knobSize: CGFloat = isScrubbing ? 16 : 12
            let fillWidth = max(0, width * progress)

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.white.opacity(0.16))
                    .frame(height: 4)
                Capsule()
                    .fill(LineupStyle.highlight)
                    .frame(width: fillWidth, height: 4)
                Circle()
                    .fill(Color.white)
                    .frame(width: knobSize, height: knobSize)
                    .shadow(color: .black.opacity(0.45), radius: 4, y: 1)
                    .offset(x: min(max(0, fillWidth - knobSize / 2), width - knobSize))
            }
            .frame(height: 28)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        isScrubbing = true
                        scrubValue = min(1, max(0, Double(value.location.x / width)))
                    }
                    .onEnded { value in
                        let finalVal = min(1, max(0, Double(value.location.x / width)))
                        scrubValue = finalVal
                        isScrubbing = false
                        jumpToOverallProgress(finalVal)
                    }
            )
            .animation(.easeOut(duration: 0.12), value: isScrubbing)
        }
        .frame(height: 28)
    }

    private func chromeIconButton(_ symbol: String, label: String, accented: Bool = false,
                                  action: @escaping () -> Void) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .foregroundStyle(accented ? LineupStyle.highlight : .white.opacity(0.86))
                .frame(width: 36, height: 36)
                .background(accented ? LineupStyle.highlight.opacity(0.16) : Color.clear, in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    // MARK: - Selection Highlight & Note Bar

    private func selectionHighlightBar(_ selectedText: String) -> some View {
        HStack(spacing: 10) {
            ForEach(SiloEbookHighlightColor.allCases) { color in
                Button {
                    saveHighlight(text: selectedText, color: color, note: "")
                } label: {
                    Circle()
                        .fill(color.swiftUIColor)
                        .frame(width: 28, height: 28)
                        .overlay(Circle().strokeBorder(Color.white.opacity(0.50), lineWidth: 1.5))
                        .shadow(color: color.swiftUIColor.opacity(0.45), radius: 6)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Highlight \(color.title)")
            }

            Divider().frame(height: 22).overlay(Color.white.opacity(0.18))

            Button {
                pendingHighlightColor = .yellow
                activeSelectionNote = ""
                showingNoteComposer = true
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "note.text.badge.plus")
                        .font(.system(size: 12.5, weight: .bold))
                    Text("Note")
                        .font(.inter(12.5, .bold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(Color.white.opacity(0.14), in: Capsule())
            }
            .buttonStyle(.plain)

            Button {
                UIPasteboard.general.string = selectedText
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                activeSelectionText = nil
                webBridge.clearSelection()
            } label: {
                Image(systemName: "doc.on.doc")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white.opacity(0.84))
                    .frame(width: 32, height: 32)
                    .background(Color.white.opacity(0.10), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Copy Selection")

            Button {
                activeSelectionText = nil
                webBridge.clearSelection()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundStyle(.white.opacity(0.68))
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background {
            ZStack {
                Capsule().fill(.ultraThinMaterial)
                Capsule().fill(Color.black.opacity(0.72))
            }
        }
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.9))
        .shadow(color: .black.opacity(0.55), radius: 18, y: 8)
        .environment(\.colorScheme, .dark)
    }

    // MARK: - Aa Appearance & Typography Sheet

    private var typographySheet: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    // Brightness
                    VStack(alignment: .leading, spacing: 8) {
                        sheetEyebrow("BRIGHTNESS")
                        HStack(spacing: 12) {
                            Image(systemName: "sun.min.fill")
                                .font(.system(size: 13))
                                .foregroundStyle(.white.opacity(0.55))
                            Slider(value: $screenBrightness, in: 0.05...1.0)
                                .tint(LineupStyle.highlight)
                                .onChange(of: screenBrightness) { _, value in
                                    UIScreen.main.brightness = CGFloat(value)
                                }
                            Image(systemName: "sun.max.fill")
                                .font(.system(size: 16))
                                .foregroundStyle(.white.opacity(0.88))
                        }
                        .padding(.horizontal, 14).padding(.vertical, 10)
                        .background(LineupPanelStyle.fill, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }

                    // 5 Reading Themes
                    VStack(alignment: .leading, spacing: 10) {
                        sheetEyebrow("THEME")
                        HStack(spacing: 10) {
                            ForEach(SiloEbookTheme.allCases) { theme in
                                let chosen = settings.theme == theme
                                Button {
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                    settings.theme = theme
                                } label: {
                                    VStack(spacing: 6) {
                                        ZStack {
                                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                                .fill(theme.backgroundColor)
                                                .frame(height: 48)
                                            Text("Aa")
                                                .font(.system(size: 17, weight: .bold, design: .serif))
                                                .foregroundStyle(theme.foregroundColor)
                                        }
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                                .strokeBorder(
                                                    chosen ? LineupStyle.highlight : Color.white.opacity(0.16),
                                                    lineWidth: chosen ? 2.2 : 0.9
                                                )
                                        )
                                        Text(theme.title)
                                            .font(.inter(10.5, chosen ? .bold : .medium))
                                            .foregroundStyle(chosen ? .white : .white.opacity(0.60))
                                    }
                                    .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    // Reading Mode (Paginated vs Scroll)
                    VStack(alignment: .leading, spacing: 10) {
                        sheetEyebrow("READING MODE")
                        HStack(spacing: 8) {
                            ForEach(SiloEbookReadingMode.allCases) { mode in
                                let chosen = settings.readingMode == mode
                                Button {
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                    settings.readingMode = mode
                                } label: {
                                    HStack(spacing: 7) {
                                        Image(systemName: mode.symbol)
                                            .font(.system(size: 13.5, weight: .bold))
                                        Text(mode.title)
                                            .font(.inter(13.5, .bold))
                                    }
                                    .foregroundStyle(chosen ? LineupStyle.onHighlight : .white.opacity(0.84))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 11)
                                    .background(chosen ? LineupStyle.highlight : LineupPanelStyle.fill,
                                                in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    if epubBook != nil {
                        // Font Size
                        VStack(alignment: .leading, spacing: 10) {
                            sheetEyebrow("TEXT SIZE")
                            HStack(spacing: 12) {
                                Button {
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                    settings.fontSize = max(13, settings.fontSize - 1)
                                } label: {
                                    Text("A")
                                        .font(.system(size: 15, weight: .bold))
                                        .foregroundStyle(.white)
                                        .frame(maxWidth: .infinity).frame(height: 44)
                                        .background(LineupPanelStyle.fill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                }
                                .buttonStyle(.plain)

                                Text("\(Int(settings.fontSize)) pt")
                                    .font(.interDigits(14, .heavy))
                                    .foregroundStyle(.white)
                                    .frame(width: 64)

                                Button {
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                    settings.fontSize = min(32, settings.fontSize + 1)
                                } label: {
                                    Text("A")
                                        .font(.system(size: 22, weight: .bold))
                                        .foregroundStyle(.white)
                                        .frame(maxWidth: .infinity).frame(height: 44)
                                        .background(LineupPanelStyle.fill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        // Font Family
                        VStack(alignment: .leading, spacing: 10) {
                            sheetEyebrow("FONT")
                            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                                ForEach(SiloEbookFont.allCases) { font in
                                    let chosen = settings.font == font
                                    Button {
                                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                        settings.font = font
                                    } label: {
                                        Text(font.title)
                                            .font(.inter(13, chosen ? .bold : .semibold))
                                            .foregroundStyle(chosen ? .white : .white.opacity(0.76))
                                            .frame(maxWidth: .infinity)
                                            .padding(.vertical, 11)
                                            .background(
                                                chosen ? LineupStyle.highlight.opacity(0.24) : LineupPanelStyle.fill,
                                                in: RoundedRectangle(cornerRadius: 13, style: .continuous)
                                            )
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 13, style: .continuous)
                                                    .strokeBorder(chosen ? LineupStyle.highlight : Color.white.opacity(0.08), lineWidth: chosen ? 1.4 : 0.8)
                                            )
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }

                        // Line Spacing & Margins
                        VStack(alignment: .leading, spacing: 10) {
                            sheetEyebrow("SPACING & MARGINS")
                            HStack(spacing: 8) {
                                ForEach(SiloEbookMargins.allCases) { margin in
                                    let chosen = settings.margins == margin
                                    Button {
                                        settings.margins = margin
                                    } label: {
                                        Text(margin.title)
                                            .font(.inter(12.5, chosen ? .bold : .semibold))
                                            .foregroundStyle(chosen ? .white : .white.opacity(0.72))
                                            .frame(maxWidth: .infinity).padding(.vertical, 9)
                                            .background(chosen ? LineupStyle.highlight.opacity(0.24) : LineupPanelStyle.fill,
                                                        in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                .strokeBorder(chosen ? LineupStyle.highlight : Color.white.opacity(0.08), lineWidth: 1))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }

                            HStack(spacing: 12) {
                                Text("Line Height")
                                    .font(.inter(13.5, .semibold))
                                    .foregroundStyle(.white.opacity(0.84))
                                Slider(value: $settings.lineSpacing, in: 1.25...2.05, step: 0.05)
                                    .tint(LineupStyle.highlight)
                                Text(String(format: "%.2f", settings.lineSpacing))
                                    .font(.interDigits(12.5, .bold))
                                    .foregroundStyle(.white.opacity(0.65))
                                    .frame(width: 36, alignment: .trailing)
                            }
                            .padding(.horizontal, 14).padding(.vertical, 10)
                            .background(LineupPanelStyle.fill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

                            Toggle("Justified Text", isOn: $settings.justified)
                                .font(.inter(14, .semibold))
                                .tint(LineupStyle.highlight)
                                .padding(.horizontal, 14).padding(.vertical, 10)
                                .background(LineupPanelStyle.fill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                    }

                    Toggle("Keep Screen Awake", isOn: $settings.keepScreenAwake)
                        .font(.inter(14, .semibold))
                        .tint(LineupStyle.highlight)
                        .padding(.horizontal, 14).padding(.vertical, 10)
                        .background(LineupPanelStyle.fill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .padding(18)
            }
            .background(LineupPresentationStyle.ground.ignoresSafeArea())
            .navigationTitle("Appearance")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { showingTypography = false }
                        .font(.inter(15, .bold))
                        .foregroundStyle(LineupStyle.highlight)
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    // MARK: - Contents, Bookmarks & Highlights Sheet

    private var contentsSheet: some View {
        NavigationStack {
            VStack(spacing: 12) {
                Picker("Section", selection: $contentsTab) {
                    ForEach(ContentsTab.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.top, 4)

                Group {
                    switch contentsTab {
                    case .chapters:
                        chaptersList
                    case .bookmarks:
                        annotationsList(bookmarks, emptyTitle: "No Bookmarks Yet",
                                        emptyDetail: "Tap the bookmark icon in the reader bar to save your place.")
                    case .highlights:
                        annotationsList(highlights, emptyTitle: "No Highlights Yet",
                                        emptyDetail: "Press and hold any word in the book to highlight a passage or add a note.")
                    }
                }
            }
            .background(LineupPresentationStyle.ground.ignoresSafeArea())
            .navigationTitle(detail.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { showingContents = false }
                        .font(.inter(15, .bold))
                        .foregroundStyle(LineupStyle.highlight)
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    @ViewBuilder
    private var chaptersList: some View {
        if let book = epubBook {
            List {
                ForEach(book.toc) { entry in
                    let isActive = entry.spineIndex == spineIndex
                    Button {
                        jumpToChapter(index: entry.spineIndex, fraction: 0)
                        showingContents = false
                        chromeVisible = false
                    } label: {
                        HStack(spacing: 10) {
                            Text(entry.title)
                                .font(.inter(entry.depth == 0 ? 15 : 13.5, isActive ? .bold : .medium))
                                .foregroundStyle(isActive ? LineupStyle.highlight : .white.opacity(0.90))
                                .padding(.leading, CGFloat(min(entry.depth, 3) * 14))
                                .lineLimit(2)
                            Spacer()
                            if isActive {
                                Image(systemName: "book.fill")
                                    .font(.system(size: 12, weight: .bold))
                                    .foregroundStyle(LineupStyle.highlight)
                            }
                        }
                    }
                    .listRowBackground(LineupPanelStyle.fill)
                }
            }
            .scrollContentBackground(.hidden)
        } else if let pdf = pdfDocument {
            let outlineEntries = extractPDFOutline(pdf)
            if outlineEntries.isEmpty {
                ContentUnavailableView("No Table of Contents", systemImage: "list.bullet",
                                       description: Text("Use the scrubber bar to jump to any page."))
            } else {
                List {
                    ForEach(Array(outlineEntries.enumerated()), id: \.offset) { _, entry in
                        Button {
                            pdfPageIndex = entry.page
                            showingContents = false
                            chromeVisible = false
                        } label: {
                            HStack {
                                Text(entry.title)
                                    .font(.inter(14.5, entry.page == pdfPageIndex ? .bold : .medium))
                                    .foregroundStyle(entry.page == pdfPageIndex ? LineupStyle.highlight : .white.opacity(0.90))
                                    .lineLimit(2)
                                Spacer()
                                Text("p. \(entry.page + 1)")
                                    .font(.interDigits(12, .semibold))
                                    .foregroundStyle(.white.opacity(0.48))
                            }
                        }
                        .listRowBackground(LineupPanelStyle.fill)
                    }
                }
                .scrollContentBackground(.hidden)
            }
        }
    }

    @ViewBuilder
    private func annotationsList(_ items: [SiloEbookAnnotation], emptyTitle: String, emptyDetail: String) -> some View {
        if items.isEmpty {
            ContentUnavailableView(emptyTitle, systemImage: contentsTab == .bookmarks ? "bookmark" : "highlighter",
                                   description: Text(emptyDetail))
        } else {
            List {
                ForEach(items) { ann in
                    Button {
                        jumpToAnnotation(ann)
                        showingContents = false
                        chromeVisible = false
                    } label: {
                        HStack(alignment: .top, spacing: 12) {
                            if ann.kind == .bookmark {
                                Image(systemName: "bookmark.fill")
                                    .font(.system(size: 14, weight: .bold))
                                    .foregroundStyle(LineupStyle.highlight)
                                    .padding(.top, 2)
                            } else {
                                RoundedRectangle(cornerRadius: 3)
                                    .fill(ann.highlightColor.swiftUIColor)
                                    .frame(width: 4)
                                    .padding(.vertical, 2)
                            }

                            VStack(alignment: .leading, spacing: 4) {
                                if let ch = ann.chapterTitle, !ch.isEmpty {
                                    Text(ch.uppercased())
                                        .font(.inter(10, .heavy)).tracking(0.6)
                                        .foregroundStyle(.white.opacity(0.50))
                                }
                                if !ann.selectedText.isEmpty {
                                    Text("“\(ann.selectedText)”")
                                        .font(.inter(13.5, .medium))
                                        .foregroundStyle(.white.opacity(0.92))
                                        .lineLimit(4)
                                }
                                if !ann.note.isEmpty {
                                    Text(ann.note)
                                        .font(.inter(12.5, .semibold))
                                        .foregroundStyle(ann.highlightColor.swiftUIColor)
                                        .lineLimit(3)
                                }
                                Text(ann.updatedAt.formatted(date: .abbreviated, time: .shortened))
                                    .font(.inter(10.5, .medium))
                                    .foregroundStyle(.white.opacity(0.40))
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    .listRowBackground(LineupPanelStyle.fill)
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        Button(role: .destructive) {
                            deleteAnnotation(ann)
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
        }
    }

    // MARK: - In-Book Full-Text Search Sheet

    private var searchSheet: some View {
        NavigationStack {
            VStack(spacing: 12) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(LineupStyle.highlight)
                    TextField("Search in book…", text: $searchQuery)
                        .font(.inter(15, .medium))
                        .foregroundStyle(.white)
                        .submitLabel(.search)
                        .onSubmit { runBookSearch() }
                    if !searchQuery.isEmpty {
                        Button {
                            searchQuery = ""
                            epubSearchHits = []
                            pdfSearchHits = []
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.white.opacity(0.45))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 11)
                .background(LineupPanelStyle.fill, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                .padding(.horizontal, 16)
                .onChange(of: searchQuery) { _, _ in runBookSearch() }

                if let _ = epubBook {
                    if searchQuery.trimmingCharacters(in: .whitespaces).count < 2 {
                        ContentUnavailableView("Search Book", systemImage: "text.magnifyingglass",
                                               description: Text("Enter at least 2 characters to search across every chapter."))
                    } else if epubSearchHits.isEmpty {
                        ContentUnavailableView("No Matches", systemImage: "magnifyingglass",
                                               description: Text("Nothing matched “\(searchQuery)”."))
                    } else {
                        List {
                            ForEach(epubSearchHits) { hit in
                                Button {
                                    pendingSearchHighlight = hit.matchText
                                    jumpToChapter(index: hit.spineIndex, fraction: 0)
                                    showingSearch = false
                                    chromeVisible = false
                                } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(hit.chapterTitle.uppercased())
                                            .font(.inter(10, .heavy)).tracking(0.6)
                                            .foregroundStyle(LineupStyle.highlight)
                                        Text(hit.snippet)
                                            .font(.inter(13.5, .regular))
                                            .foregroundStyle(.white.opacity(0.88))
                                            .lineLimit(3)
                                    }
                                    .padding(.vertical, 2)
                                }
                                .listRowBackground(LineupPanelStyle.fill)
                            }
                        }
                        .scrollContentBackground(.hidden)
                    }
                } else if pdfDocument != nil {
                    if pdfSearchHits.isEmpty {
                        ContentUnavailableView(
                            searchQuery.count < 2 ? "Search PDF" : "No Matches",
                            systemImage: "text.magnifyingglass"
                        )
                    } else {
                        List {
                            ForEach(Array(pdfSearchHits.enumerated()), id: \.offset) { _, hit in
                                Button {
                                    pdfPageIndex = hit.page
                                    showingSearch = false
                                    chromeVisible = false
                                } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text("PAGE \(hit.page + 1)")
                                            .font(.inter(10, .heavy)).tracking(0.6)
                                            .foregroundStyle(LineupStyle.highlight)
                                        Text(hit.snippet)
                                            .font(.inter(13.5, .regular))
                                            .foregroundStyle(.white.opacity(0.88))
                                            .lineLimit(3)
                                    }
                                }
                                .listRowBackground(LineupPanelStyle.fill)
                            }
                        }
                        .scrollContentBackground(.hidden)
                    }
                }
            }
            .padding(.top, 8)
            .background(LineupPresentationStyle.ground.ignoresSafeArea())
            .navigationTitle("Search")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { showingSearch = false }
                        .font(.inter(15, .bold))
                        .foregroundStyle(LineupStyle.highlight)
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    // MARK: - Note Composer Sheet

    private var noteComposerSheet: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                if let quote = activeSelectionText {
                    Text("“\(quote)”")
                        .font(.inter(13.5, .medium))
                        .foregroundStyle(.white.opacity(0.76))
                        .lineLimit(4)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(pendingHighlightColor.swiftUIColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(pendingHighlightColor.swiftUIColor.opacity(0.45), lineWidth: 1))
                }

                HStack(spacing: 12) {
                    ForEach(SiloEbookHighlightColor.allCases) { color in
                        Button {
                            pendingHighlightColor = color
                        } label: {
                            Circle()
                                .fill(color.swiftUIColor)
                                .frame(width: 30, height: 30)
                                .overlay(
                                    Circle().strokeBorder(.white, lineWidth: pendingHighlightColor == color ? 2.5 : 0)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }

                TextField("Write a note…", text: $activeSelectionNote, axis: .vertical)
                    .font(.inter(15, .regular))
                    .foregroundStyle(.white)
                    .lineLimit(4...8)
                    .padding(12)
                    .background(LineupPanelStyle.fill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

                Spacer()
            }
            .padding(18)
            .background(LineupPresentationStyle.ground.ignoresSafeArea())
            .navigationTitle("Add Highlight & Note")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { showingNoteComposer = false }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Save") {
                        if let text = activeSelectionText {
                            saveHighlight(text: text, color: pendingHighlightColor, note: activeSelectionNote)
                        }
                        showingNoteComposer = false
                    }
                    .font(.inter(15, .bold))
                    .foregroundStyle(LineupStyle.highlight)
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func sheetEyebrow(_ text: String) -> some View {
        Text(text)
            .font(.inter(10.5, .heavy)).tracking(0.9)
            .foregroundStyle(.white.opacity(0.48))
            .padding(.leading, 4)
    }

    // MARK: - Actions & Navigation

    private func loadBookAndAnnotations(forceRefresh: Bool = false) async {
        loading = true
        loadError = nil
        UIApplication.shared.isIdleTimerDisabled = settings.keepScreenAwake

        do {
            async let fileTask = client.fetchOrCacheEbookFile(
                contentID: detail.contentID,
                file: file,
                forceRefresh: forceRefresh
            )
            async let annotationsTask: [SiloEbookAnnotation] = (try? await client.ebookAnnotations(contentID: detail.contentID)) ?? []

            let (localURL, format) = try await fileTask
            let loadedAnnotations = await annotationsTask
            annotations = loadedAnnotations

            let resolvedProgress = SiloLocalEbookProgressStore.shared.resolvedProgress(
                profileID: profile.id,
                contentID: detail.contentID,
                server: detail.progress
            )
            let startToken = initialLocation ?? resolvedProgress?.location

            if format == "pdf" {
                guard let doc = PDFDocument(url: localURL), doc.pageCount > 0 else {
                    SiloEbookCache.invalidate(contentID: detail.contentID, fileID: file.fileID)
                    throw MobileEPUBError.invalidArchiveDetail("This PDF file couldn’t be opened or contains no pages.")
                }
                pdfDocument = doc
                pdfPageCount = doc.pageCount
                let startPage = startToken.flatMap { loc -> Int? in
                    guard loc.hasPrefix("pdf:") else { return nil }
                    return Int(loc.dropFirst(4))
                } ?? Int(((resolvedProgress?.clampedProgress ?? 0) * Double(max(0, doc.pageCount - 1))).rounded())
                pdfPageIndex = min(max(startPage, 0), doc.pageCount - 1)
                scrubValue = doc.pageCount > 1 ? Double(pdfPageIndex) / Double(doc.pageCount - 1) : 0
            } else {
                let extractDir = SiloEbookCache.extractedEPUBDirectory(contentID: detail.contentID, fileID: file.fileID)
                let parsed = try await Task.detached(priority: .userInitiated) {
                    try MobileEPUBParser.parse(epubURL: localURL, extractTo: extractDir, formatHint: format)
                }.value
                epubBook = parsed

                if let token = startToken,
                   let parsedLoc = SiloEbookProgress(
                       contentID: detail.contentID, fileID: file.fileID, location: token,
                       progress: 0, updatedAt: Date()
                   ).parsedChapterLocation,
                   parsed.spine.indices.contains(parsedLoc.spineIndex) {
                    spineIndex = parsedLoc.spineIndex
                    chapterFraction = parsedLoc.fraction
                    pendingScrollFraction = parsedLoc.fraction
                } else if let pct = resolvedProgress?.clampedProgress, pct > 0.002 {
                    let pos = parsed.chapterPosition(forOverallProgress: pct)
                    spineIndex = pos.spineIndex
                    chapterFraction = pos.fraction
                    pendingScrollFraction = pos.fraction
                } else {
                    spineIndex = 0
                    chapterFraction = 0
                    pendingScrollFraction = 0
                }
                scrubValue = parsed.overallProgress(spineIndex: spineIndex, chapterFraction: chapterFraction)
            }
            loading = false
            // Immediately record this opened book so Continue Reading tracks every book opened.
            saveLocalProgress()
        } catch {
            loadError = error.localizedDescription
            loading = false
        }
    }

    private func turnPageForward() {
        UIImpactFeedbackGenerator(style: .soft).impactOccurred()
        webBridge.stepPage(by: 1)
    }

    private func turnPageBackward() {
        UIImpactFeedbackGenerator(style: .soft).impactOccurred()
        webBridge.stepPage(by: -1)
    }

    private func goToNextChapter(startAtEnd: Bool) {
        guard let book = epubBook, spineIndex + 1 < book.spine.count else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        spineIndex += 1
        chapterFraction = startAtEnd ? 1 : 0
        pendingScrollFraction = startAtEnd ? 1 : 0
        scheduleProgressSave()
    }

    private func goToPreviousChapter(startAtEnd: Bool) {
        guard spineIndex > 0 else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        spineIndex -= 1
        chapterFraction = startAtEnd ? 1 : 0
        pendingScrollFraction = startAtEnd ? 1 : 0
        scheduleProgressSave()
    }

    private func jumpToChapter(index: Int, fraction: Double) {
        guard let book = epubBook, book.spine.indices.contains(index) else { return }
        if index == spineIndex {
            webBridge.scrollToFraction(fraction)
        } else {
            spineIndex = index
            pendingScrollFraction = fraction
        }
        chapterFraction = fraction
        scrubValue = book.overallProgress(spineIndex: index, chapterFraction: fraction)
        scheduleProgressSave()
    }

    private func jumpToOverallProgress(_ value: Double) {
        if let book = epubBook {
            let pos = book.chapterPosition(forOverallProgress: value)
            jumpToChapter(index: pos.spineIndex, fraction: pos.fraction)
        } else if pdfPageCount > 1 {
            pdfPageIndex = min(max(Int((value * Double(pdfPageCount - 1)).rounded()), 0), pdfPageCount - 1)
            scheduleProgressSave()
        }
    }

    private func previewTitle(forProgress value: Double) -> String {
        if let book = epubBook {
            let pos = book.chapterPosition(forOverallProgress: value)
            return book.spine.indices.contains(pos.spineIndex) ? book.spine[pos.spineIndex].title : detail.title
        }
        let page = min(max(Int((value * Double(max(1, pdfPageCount - 1))).rounded()) + 1, 1), max(1, pdfPageCount))
        return "Page \(page) of \(max(1, pdfPageCount))"
    }

    private func jumpToAnnotation(_ ann: SiloEbookAnnotation) {
        if let loc = ann.parsedChapterLocation {
            pendingSearchHighlight = ann.selectedText.isEmpty ? nil : ann.selectedText
            jumpToChapter(index: loc.spineIndex, fraction: loc.fraction)
        } else if let page = ann.parsedPDFPageIndex {
            pdfPageIndex = min(max(page, 0), max(0, pdfPageCount - 1))
        }
    }

    private func toggleCurrentBookmark() {
        if let existing = annotations.first(where: { ann in
            guard ann.kind == .bookmark else { return false }
            if pdfDocument != nil { return ann.parsedPDFPageIndex == pdfPageIndex }
            guard let loc = ann.parsedChapterLocation else { return false }
            return loc.spineIndex == spineIndex && abs(loc.fraction - chapterFraction) < 0.06
        }) {
            deleteAnnotation(existing)
            return
        }

        let location = currentLocationToken
        let chapter = currentChapterTitle
        let newID = UUID().uuidString
        let optimistic = SiloEbookAnnotation(
            id: newID,
            contentID: detail.contentID,
            kind: .bookmark,
            cfiRange: "",
            location: location,
            selectedText: "",
            note: "",
            style: "bookmark",
            color: "yellow",
            chapterTitle: chapter,
            etag: nil,
            createdAt: Date(),
            updatedAt: Date()
        )
        annotations.insert(optimistic, at: 0)
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()

        Task {
            if let saved = try? await client.createEbookAnnotation(
                contentID: detail.contentID,
                id: newID,
                kind: .bookmark,
                location: location,
                chapterTitle: chapter
            ) {
                if let idx = annotations.firstIndex(where: { $0.id == newID }) {
                    annotations[idx] = saved
                }
            }
        }
    }

    private func saveHighlight(text: String, color: SiloEbookHighlightColor, note: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let kind: SiloEbookAnnotationKind = note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .highlight : .note
        let location = currentLocationToken
        let chapter = currentChapterTitle
        let newID = UUID().uuidString
        let optimistic = SiloEbookAnnotation(
            id: newID,
            contentID: detail.contentID,
            kind: kind,
            cfiRange: "",
            location: location,
            selectedText: trimmed,
            note: note.trimmingCharacters(in: .whitespacesAndNewlines),
            style: "highlight",
            color: color.rawValue,
            chapterTitle: chapter,
            etag: nil,
            createdAt: Date(),
            updatedAt: Date()
        )
        annotations.insert(optimistic, at: 0)
        activeSelectionText = nil
        webBridge.clearSelection()
        webBridge.applyHighlight(text: trimmed, color: color)
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()

        Task {
            if let saved = try? await client.createEbookAnnotation(
                contentID: detail.contentID,
                id: newID,
                kind: kind,
                location: location,
                selectedText: trimmed,
                note: optimistic.note,
                color: color,
                chapterTitle: chapter
            ) {
                if let idx = annotations.firstIndex(where: { $0.id == newID }) {
                    annotations[idx] = saved
                }
            }
        }
    }

    private func deleteAnnotation(_ ann: SiloEbookAnnotation) {
        annotations.removeAll { $0.id == ann.id }
        guard let etag = ann.etag else { return }
        Task {
            try? await client.deleteEbookAnnotation(contentID: detail.contentID, annotationID: ann.id, etag: etag)
        }
    }

    private func runBookSearch() {
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else {
            epubSearchHits = []
            pdfSearchHits = []
            return
        }
        if let book = epubBook {
            epubSearchHits = book.search(trimmed)
        } else if let pdf = pdfDocument {
            let matches = pdf.findString(trimmed, withOptions: [.caseInsensitive])
            pdfSearchHits = matches.prefix(60).compactMap { sel in
                guard let page = sel.pages.first else { return nil }
                let idx = pdf.index(for: page)
                let snippet = sel.string ?? trimmed
                return (idx, snippet)
            }
        }
    }

    private func extractPDFOutline(_ doc: PDFDocument) -> [(title: String, page: Int)] {
        guard let root = doc.outlineRoot else { return [] }
        var out: [(String, Int)] = []
        func walk(_ node: PDFOutline) {
            for i in 0..<node.numberOfChildren {
                guard let child = node.child(at: i) else { continue }
                if let label = child.label, !label.isEmpty,
                   let destPage = child.destination?.page {
                    out.append((label, doc.index(for: destPage)))
                }
                walk(child)
            }
        }
        walk(root)
        return out
    }

    private func scheduleProgressSave() {
        saveLocalProgress()
        progressSyncTask?.cancel()
        let loc = currentLocationToken
        let prog = overallProgress
        progressSyncTask = Task {
            try? await Task.sleep(for: .seconds(1.8))
            guard !Task.isCancelled else { return }
            _ = try? await client.saveEbookProgress(
                contentID: detail.contentID,
                fileID: file.fileID,
                location: loc,
                progress: prog
            )
        }
    }

    private func flushProgressNow() {
        saveLocalProgress()
        let loc = currentLocationToken
        let prog = overallProgress
        let c = client
        let contentID = detail.contentID
        let fileID = file.fileID
        Task.detached {
            _ = try? await c.saveEbookProgress(
                contentID: contentID,
                fileID: fileID,
                location: loc,
                progress: prog
            )
        }
    }

    private func saveLocalProgress() {
        SiloLocalEbookProgressStore.shared.save(
            profileID: profile.id,
            contentID: detail.contentID,
            fileID: file.fileID,
            title: detail.title,
            posterURL: detail.posterURL?.absoluteString,
            location: currentLocationToken,
            progress: overallProgress
        )
    }
}

// MARK: - WKWebView EPUB Renderer Bridge

@MainActor
private final class EPUBWebBridge: ObservableObject {
    weak var webView: WKWebView?

    func applySettings(_ settings: SiloEbookReaderSettings) {
        guard let webView else { return }
        webView.scrollView.isScrollEnabled = (settings.readingMode == .scroll)
        let js = Self.styleUpdateScript(settings)
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    func stepPage(by delta: Int) {
        webView?.evaluateJavaScript("window.__lineupStepPage && window.__lineupStepPage(\(delta));", completionHandler: nil)
    }

    func scrollToFraction(_ fraction: Double) {
        let clamped = min(1, max(0, fraction))
        webView?.evaluateJavaScript("window.__lineupScrollToFraction && window.__lineupScrollToFraction(\(clamped));", completionHandler: nil)
    }

    func clearSelection() {
        webView?.evaluateJavaScript("window.getSelection && window.getSelection().removeAllRanges();", completionHandler: nil)
    }

    func applyHighlight(text: String, color: SiloEbookHighlightColor) {
        guard let data = try? JSONEncoder().encode([text, color.cssRGBA, color.cssUnderline]),
              let json = String(data: data, encoding: .utf8) else { return }
        webView?.evaluateJavaScript("window.__lineupHighlight && window.__lineupHighlight(...\(json));", completionHandler: nil)
    }

    static func styleUpdateScript(_ settings: SiloEbookReaderSettings) -> String {
        let align = settings.justified ? "justify" : "left"
        let paginated = settings.readingMode == .paginated ? "true" : "false"
        return """
        window.__lineupApplyTheme && window.__lineupApplyTheme({
            bg: "\(settings.theme.backgroundHex)",
            fg: "\(settings.theme.textHex)",
            muted: "\(settings.theme.mutedHex)",
            link: "\(settings.theme.linkHex)",
            font: "\(settings.font.cssFamily)",
            fontSize: \(Int(settings.fontSize)),
            lineHeight: \(String(format: "%.2f", settings.lineSpacing)),
            marginH: \(settings.margins.horizontalPx),
            align: "\(align)",
            paginated: \(paginated)
        });
        """
    }
}

private enum EPUBTapZone {
    case left, center, right
}

private struct EPUBWebViewRepresentable: UIViewRepresentable {
    let bridge: EPUBWebBridge
    let chapterURL: URL
    let readAccessRoot: URL
    let settings: SiloEbookReaderSettings
    let initialFraction: Double?
    let highlights: [SiloEbookAnnotation]
    let searchTerm: String?
    let onMetricsChanged: (Double, Int, Int) -> Void
    let onTapZone: (EPUBTapZone) -> Void
    let onChapterEdgeSwipe: (Int) -> Void
    let onSelectionChanged: (String?) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        let contentController = WKUserContentController()
        contentController.add(context.coordinator, name: "lineupReader")
        // Inject mobile device-width viewport at document start so EPUB XHTML files
        // without a viewport meta tag never render shrunk to a 980px desktop canvas.
        let viewportScript = WKUserScript(
            source: """
            (function() {
                var head = document.head || document.documentElement;
                if (!head) return;
                var meta = document.querySelector('meta[name="viewport"]');
                if (!meta) {
                    meta = document.createElement('meta');
                    meta.name = 'viewport';
                    head.appendChild(meta);
                }
                meta.content = 'width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no';
            })();
            """,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true
        )
        contentController.addUserScript(viewportScript)
        config.userContentController = contentController

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.showsHorizontalScrollIndicator = false
        webView.scrollView.showsVerticalScrollIndicator = false
        webView.scrollView.bounces = (settings.readingMode == .scroll)
        webView.scrollView.isScrollEnabled = (settings.readingMode == .scroll)
        webView.scrollView.contentInsetAdjustmentBehavior = .never

        // Tap gesture for Apple Books-style left/center/right zones
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTap(_:)))
        tap.delegate = context.coordinator
        webView.addGestureRecognizer(tap)

        // Horizontal swipe gestures for crisp page turns in paginated mode
        let swipeLeft = UISwipeGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleSwipeLeft))
        swipeLeft.direction = .left
        swipeLeft.delegate = context.coordinator
        webView.addGestureRecognizer(swipeLeft)

        let swipeRight = UISwipeGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleSwipeRight))
        swipeRight.direction = .right
        swipeRight.delegate = context.coordinator
        webView.addGestureRecognizer(swipeRight)

        bridge.webView = webView
        context.coordinator.loadedURL = chapterURL
        webView.loadFileURL(chapterURL, allowingReadAccessTo: readAccessRoot)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.parent = self
        bridge.webView = webView
        webView.scrollView.isScrollEnabled = (settings.readingMode == .scroll)
        webView.scrollView.bounces = (settings.readingMode == .scroll)
        if context.coordinator.loadedURL != chapterURL {
            context.coordinator.loadedURL = chapterURL
            webView.loadFileURL(chapterURL, allowingReadAccessTo: readAccessRoot)
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler, UIGestureRecognizerDelegate {
        var parent: EPUBWebViewRepresentable
        var loadedURL: URL?

        init(parent: EPUBWebViewRepresentable) {
            self.parent = parent
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            true
        }

        @objc func handleTap(_ gesture: UITapGestureRecognizer) {
            guard let view = gesture.view else { return }
            let x = gesture.location(in: view).x
            let width = max(1, view.bounds.width)
            if x < width * 0.24 {
                parent.onTapZone(.left)
            } else if x > width * 0.76 {
                parent.onTapZone(.right)
            } else {
                parent.onTapZone(.center)
            }
        }

        @objc func handleSwipeLeft() {
            guard parent.settings.readingMode == .paginated else { return }
            parent.onTapZone(.right)
        }

        @objc func handleSwipeRight() {
            guard parent.settings.readingMode == .paginated else { return }
            parent.onTapZone(.left)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            let bootJS = Self.readerRuntimeJS
            webView.evaluateJavaScript(bootJS) { [weak self, weak webView] _, _ in
                guard let self, let webView else { return }
                let styleJS = EPUBWebBridge.styleUpdateScript(self.parent.settings)
                webView.evaluateJavaScript(styleJS) { [weak self, weak webView] _, _ in
                    guard let self, let webView else { return }
                    // Re-apply saved highlights for this chapter
                    for ann in self.parent.highlights where !ann.selectedText.isEmpty {
                        self.parent.bridge.applyHighlight(text: ann.selectedText, color: ann.highlightColor)
                    }
                    if let term = self.parent.searchTerm, !term.isEmpty {
                        if let data = try? JSONEncoder().encode([term]),
                           let json = String(data: data, encoding: .utf8) {
                            webView.evaluateJavaScript("window.__lineupFindAndScroll && window.__lineupFindAndScroll(...\(json));", completionHandler: nil)
                        }
                    } else if let frac = self.parent.initialFraction {
                        webView.evaluateJavaScript("window.__lineupScrollToFraction && window.__lineupScrollToFraction(\(frac));", completionHandler: nil)
                    }
                }
            }
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any],
                  let kind = body["type"] as? String else { return }
            Task { @MainActor in
                switch kind {
                case "metrics":
                    let frac = (body["fraction"] as? Double) ?? 0
                    let page = (body["page"] as? Int) ?? 1
                    let total = (body["total"] as? Int) ?? 1
                    self.parent.onMetricsChanged(frac, page, total)
                case "edge":
                    if let delta = body["delta"] as? Int {
                        self.parent.onChapterEdgeSwipe(delta)
                    }
                case "selection":
                    let text = body["text"] as? String
                    self.parent.onSelectionChanged(text)
                default:
                    break
                }
            }
        }

        /// Clean, self-contained HTML/CSS typography, pagination, highlight, and selection runtime.
        private static let readerRuntimeJS = #"""
        (function() {
            if (window.__lineupBooted) return;
            window.__lineupBooted = true;

            var styleEl = document.getElementById('__lineup_style');
            if (!styleEl) {
                styleEl = document.createElement('style');
                styleEl.id = '__lineup_style';
                document.head.appendChild(styleEl);
            }

            var state = { paginated: true, pageIndex: 0, totalPages: 1 };
            var lastCfg = null;
            var resizeTimer = null;

            window.addEventListener('resize', function() {
                if (!lastCfg) return;
                clearTimeout(resizeTimer);
                resizeTimer = setTimeout(function() {
                    if (lastCfg) window.__lineupApplyTheme(lastCfg);
                }, 40);
            });

            function post(msg) {
                try { window.webkit.messageHandlers.lineupReader.postMessage(msg); } catch (e) {}
            }

            function ensureEOFMarker() {
                var eof = document.getElementById('__lineup_eof');
                if (!eof && document.body) {
                    eof = document.createElement('span');
                    eof.id = '__lineup_eof';
                    eof.style.display = 'inline-block';
                    eof.style.width = '1px';
                    eof.style.height = '1px';
                    document.body.appendChild(eof);
                }
                return eof;
            }

            function measureTotalPages(w) {
                var body = document.body;
                if (!body) return 1;
                var bodyRect = body.getBoundingClientRect();
                var maxRight = Math.max(w, body.scrollWidth || w);
                var eof = ensureEOFMarker();
                if (eof) {
                    var eofRight = eof.getBoundingClientRect().right - bodyRect.left;
                    if (isFinite(eofRight) && eofRight > maxRight) {
                        maxRight = eofRight;
                    }
                }
                return Math.max(1, Math.ceil((maxRight - 4) / w));
            }

            function applyPageTransform(w, animated) {
                if (!document.body) return;
                document.body.style.transition = animated
                    ? 'transform 0.24s cubic-bezier(0.22, 1, 0.36, 1)'
                    : 'none';
                document.body.style.transform = 'translateX(' + (-state.pageIndex * w) + 'px)';
            }

            function reportMetrics() {
                if (state.paginated) {
                    var w = Math.max(1, window.innerWidth);
                    var total = measureTotalPages(w);
                    state.totalPages = total;
                    state.pageIndex = Math.min(total - 1, Math.max(0, state.pageIndex));
                    var frac = total <= 1 ? 0 : (state.pageIndex / (total - 1));
                    post({ type: 'metrics', fraction: frac, page: state.pageIndex + 1, total: total });
                } else {
                    var maxScroll = Math.max(1, document.documentElement.scrollHeight - window.innerHeight);
                    var frac = Math.min(1, Math.max(0, window.scrollY / maxScroll));
                    post({ type: 'metrics', fraction: frac, page: 1, total: 1 });
                }
            }

            window.__lineupApplyTheme = function(cfg) {
                lastCfg = cfg;
                // Ensure mobile viewport is always set before measuring innerWidth/innerHeight
                var meta = document.querySelector('meta[name="viewport"]');
                if (!meta) {
                    meta = document.createElement('meta');
                    meta.name = 'viewport';
                    (document.head || document.documentElement).appendChild(meta);
                }
                meta.content = 'width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no';

                state.paginated = !!cfg.paginated;
                var w = Math.max(280, window.innerWidth);
                var h = Math.max(320, window.innerHeight);
                var padH = cfg.marginH || 28;
                var colW = Math.max(200, w - padH * 2);
                var layoutCSS = state.paginated
                    ? `
                      html {
                        margin: 0 !important;
                        padding: 0 !important;
                        width: ${w}px !important;
                        height: ${h}px !important;
                        overflow: hidden !important;
                      }
                      body {
                        margin: 0 !important;
                        box-sizing: border-box !important;
                        padding: 14px ${padH}px 20px ${padH}px !important;
                        width: ${w}px !important;
                        height: ${h}px !important;
                        column-width: ${colW}px !important;
                        -webkit-column-width: ${colW}px !important;
                        column-gap: ${padH * 2}px !important;
                        -webkit-column-gap: ${padH * 2}px !important;
                        column-fill: auto !important;
                        overflow: visible !important;
                        will-change: transform;
                      }
                    `
                    : `
                      html, body {
                        margin: 0 !important;
                        width: auto !important;
                        height: auto !important;
                        overflow-x: hidden !important;
                        overflow-y: auto !important;
                      }
                      body {
                        box-sizing: border-box !important;
                        padding: 20px ${padH}px 88px ${padH}px !important;
                        column-width: auto !important;
                        -webkit-column-width: auto !important;
                        transform: none !important;
                        transition: none !important;
                      }
                    `;

                styleEl.textContent = `
                  ${layoutCSS}
                  html, body {
                    background-color: ${cfg.bg} !important;
                    color: ${cfg.fg} !important;
                    font-family: ${cfg.font} !important;
                    font-size: ${cfg.fontSize}px !important;
                    line-height: ${cfg.lineHeight} !important;
                    -webkit-text-size-adjust: none !important;
                    -webkit-font-smoothing: antialiased !important;
                    text-rendering: optimizeLegibility !important;
                    -webkit-hyphens: auto;
                    hyphens: auto;
                  }
                  body, p, div, li, blockquote, dd, dt {
                    color: inherit !important;
                    background-color: transparent !important;
                    font-family: ${cfg.font} !important;
                    font-size: ${cfg.fontSize}px !important;
                    line-height: ${cfg.lineHeight} !important;
                  }
                  span, em, i, strong, b, a {
                    color: inherit !important;
                    background-color: transparent !important;
                    font-family: inherit !important;
                    font-size: inherit !important;
                    line-height: inherit !important;
                  }
                  p {
                    text-align: ${cfg.align} !important;
                    margin-top: 0.45em !important;
                    margin-bottom: 0.72em !important;
                  }
                  h1 {
                    font-size: 1.55em !important;
                    font-weight: 700 !important;
                    margin: 0.6em 0 0.55em 0 !important;
                  }
                  h2 {
                    font-size: 1.32em !important;
                    font-weight: 700 !important;
                    margin: 0.6em 0 0.45em 0 !important;
                  }
                  h3, h4 {
                    font-size: 1.14em !important;
                    font-weight: 600 !important;
                    margin: 0.5em 0 0.4em 0 !important;
                  }
                  h1, h2, h3, h4 {
                    color: ${cfg.fg} !important;
                    font-family: ${cfg.font} !important;
                    line-height: 1.25 !important;
                    break-after: avoid;
                    -webkit-column-break-after: avoid;
                  }
                  a { color: ${cfg.link} !important; text-decoration: none; }
                  img, svg {
                    max-width: 100% !important;
                    max-height: ${Math.max(200, h - 56)}px !important;
                    height: auto !important;
                    display: block;
                    margin: 14px auto;
                    break-inside: avoid;
                  }
                  mark.__lineup_hl {
                    border-radius: 3px;
                    padding: 0 2px;
                    color: inherit !important;
                  }
                `;

                setTimeout(function() {
                    if (state.paginated) {
                        var wNow = Math.max(1, window.innerWidth);
                        var total = measureTotalPages(wNow);
                        state.totalPages = total;
                        state.pageIndex = Math.min(total - 1, Math.max(0, state.pageIndex));
                        applyPageTransform(wNow, false);
                    } else if (document.body) {
                        document.body.style.transform = '';
                        document.body.style.transition = '';
                    }
                    reportMetrics();
                }, 40);
            };

            window.__lineupStepPage = function(delta) {
                if (!state.paginated) return;
                var w = Math.max(1, window.innerWidth);
                var total = measureTotalPages(w);
                state.totalPages = total;
                var next = state.pageIndex + delta;
                if (next < 0) {
                    post({ type: 'edge', delta: -1 });
                    return;
                }
                if (next >= total) {
                    post({ type: 'edge', delta: 1 });
                    return;
                }
                state.pageIndex = next;
                applyPageTransform(w, true);
                reportMetrics();
            };

            window.__lineupScrollToFraction = function(frac) {
                setTimeout(function() {
                    var clamped = Math.min(1, Math.max(0, frac || 0));
                    if (state.paginated) {
                        var w = Math.max(1, window.innerWidth);
                        var total = measureTotalPages(w);
                        state.totalPages = total;
                        state.pageIndex = Math.min(total - 1, Math.max(0, Math.round(clamped * (total - 1))));
                        applyPageTransform(w, false);
                    } else {
                        var maxScroll = Math.max(0, document.documentElement.scrollHeight - window.innerHeight);
                        window.scrollTo(0, clamped * maxScroll);
                    }
                    reportMetrics();
                }, 60);
            };

            window.__lineupHighlight = function(needle, bgRGBA, borderRGBA) {
                if (!needle || needle.length < 2) return;
                var walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT, null);
                var node;
                var lowerNeedle = needle.toLowerCase();
                while ((node = walker.nextNode())) {
                    var val = node.nodeValue;
                    if (!val) continue;
                    var pos = val.toLowerCase().indexOf(lowerNeedle);
                    if (pos !== -1) {
                        var range = document.createRange();
                        range.setStart(node, pos);
                        range.setEnd(node, pos + needle.length);
                        var mark = document.createElement('mark');
                        mark.className = '__lineup_hl';
                        mark.style.backgroundColor = bgRGBA;
                        mark.style.borderBottom = '2px solid ' + borderRGBA;
                        try { range.surroundContents(mark); } catch (e) {}
                        break;
                    }
                }
            };

            window.__lineupFindAndScroll = function(needle) {
                if (!needle) return;
                window.__lineupHighlight(needle, 'rgba(255, 209, 71, 0.42)', 'rgba(255, 209, 71, 0.95)');
                setTimeout(function() {
                    var mark = document.querySelector('mark.__lineup_hl');
                    if (mark) {
                        var rect = mark.getBoundingClientRect();
                        if (state.paginated) {
                            var w = Math.max(1, window.innerWidth);
                            var bodyLeft = document.body.getBoundingClientRect().left;
                            var relLeft = rect.left - bodyLeft;
                            var total = measureTotalPages(w);
                            var page = Math.min(total - 1, Math.max(0, Math.floor(relLeft / w)));
                            state.pageIndex = page;
                            applyPageTransform(w, true);
                        } else {
                            mark.scrollIntoView({ behavior: 'smooth', block: 'center' });
                        }
                        reportMetrics();
                    }
                }, 70);
            };

            var scrollTimer = null;
            window.addEventListener('scroll', function() {
                if (state.paginated) return;
                clearTimeout(scrollTimer);
                scrollTimer = setTimeout(reportMetrics, 120);
            }, { passive: true });

            var selTimer = null;
            document.addEventListener('selectionchange', function() {
                clearTimeout(selTimer);
                selTimer = setTimeout(function() {
                    var sel = window.getSelection();
                    var text = sel ? sel.toString().trim() : '';
                    post({ type: 'selection', text: text.length >= 2 ? text : null });
                }, 220);
            });
        })();
        """#
    }
}

// MARK: - Native PDFKit Reader Representable

private struct PDFKitReaderRepresentable: UIViewRepresentable {
    let document: PDFDocument
    @Binding var pageIndex: Int
    let theme: SiloEbookTheme
    let readingMode: SiloEbookReadingMode
    let onTapCenter: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIView(context: Context) -> PDFView {
        let pdfView = PDFView()
        pdfView.document = document
        pdfView.autoScales = true
        pdfView.displayBox = .cropBox
        pdfView.backgroundColor = UIColor(theme.backgroundColor)
        applyMode(pdfView)

        if let page = document.page(at: min(max(pageIndex, 0), max(0, document.pageCount - 1))) {
            pdfView.go(to: page)
        }

        NotificationCenter.default.addObserver(
            context.coordinator,
            selector: #selector(Coordinator.pageChanged(_:)),
            name: .PDFViewPageChanged,
            object: pdfView
        )

        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTap))
        tap.delegate = context.coordinator
        pdfView.addGestureRecognizer(tap)
        return pdfView
    }

    func updateUIView(_ pdfView: PDFView, context: Context) {
        context.coordinator.parent = self
        pdfView.backgroundColor = UIColor(theme.backgroundColor)
        applyMode(pdfView)
        if let current = pdfView.currentPage,
           document.index(for: current) != pageIndex,
           let target = document.page(at: min(max(pageIndex, 0), max(0, document.pageCount - 1))) {
            pdfView.go(to: target)
        }
    }

    private func applyMode(_ pdfView: PDFView) {
        if readingMode == .paginated {
            pdfView.displayMode = .singlePage
            pdfView.displayDirection = .horizontal
            pdfView.usePageViewController(true)
        } else {
            pdfView.usePageViewController(false)
            pdfView.displayMode = .singlePageContinuous
            pdfView.displayDirection = .vertical
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: PDFKitReaderRepresentable
        init(parent: PDFKitReaderRepresentable) { self.parent = parent }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            true
        }

        @objc func handleTap() {
            parent.onTapCenter()
        }

        @objc func pageChanged(_ note: Notification) {
            guard let pdfView = note.object as? PDFView,
                  let page = pdfView.currentPage,
                  let doc = pdfView.document else { return }
            let idx = doc.index(for: page)
            Task { @MainActor in
                if self.parent.pageIndex != idx {
                    self.parent.pageIndex = idx
                }
            }
        }
    }
}
#endif
