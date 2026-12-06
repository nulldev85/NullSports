import SwiftUI
import UIKit

/// Top-level "Content" settings page matching the reference layout in Lineup's
/// active Theme backdrop: Organization, Data & Refresh, and Danger zone.
struct MobileContentSettingsView: View {
    @Environment(SportsLibrary.self) private var library
    @Environment(MediaLibrary.self) private var media
    @State private var prefs = ContentPreferencesStore.shared
    @State private var confirmingResetProgress = false
    @State private var resettingToast = false

    private var epgStatusText: String {
        if library.isGuideLoading || library.isLoading {
            return "Loading…"
        }
        let ch = library.streams.count
        let prog = library.epgProgramCount
        if ch == 0 && prog == 0 {
            return "Not loaded"
        }
        return "Ready · \(ch) ch / \(prog) prog"
    }

    private var epgStatusColor: Color {
        if library.isGuideLoading || library.isLoading {
            return Color(red: 1.0, green: 0.78, blue: 0.24)
        }
        if library.streams.isEmpty && library.epgProgramCount == 0 {
            return Color.white.opacity(0.48)
        }
        return Color(red: 0.20, green: 0.84, blue: 0.44)
    }

    private var epgHostSubtitle: String {
        if let host = library.activeServerHost, !host.isEmpty {
            return "Xtream server · \(host)"
        }
        return "No IPTV provider connected"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                // Organization
                ContentSettingsSection(title: "Organization") {
                    NavigationLink {
                        MobileContentManagementView()
                            .environment(library)
                            .environment(media)
                    } label: {
                        ContentNavRow(
                            symbol: "list.bullet",
                            title: "Content management",
                            subtitle: "Sort, hide and organize playlist content"
                        )
                    }
                    .buttonStyle(.plain)

                    ContentCardDivider()

                    NavigationLink {
                        MobileContentMetadataView()
                            .environment(media)
                    } label: {
                        ContentNavRow(
                            symbol: "tag",
                            title: "Metadata",
                            subtitle: "Language and source settings for movie and TV series information"
                        )
                    }
                    .buttonStyle(.plain)
                }

                // Data & Refresh
                ContentSettingsSection(title: "Data & Refresh") {
                    ContentMenuRow(
                        title: "Content refresh frequency",
                        subtitle: "How often to reload all playlist content (categories, movies, series, channels)",
                        value: prefs.contentRefresh.title
                    ) {
                        ForEach(ContentRefreshFrequency.allCases) { option in
                            Button {
                                prefs.contentRefresh = option
                            } label: {
                                if prefs.contentRefresh == option {
                                    Label(option.title, systemImage: "checkmark")
                                } else {
                                    Text(option.title)
                                }
                            }
                        }
                    }

                    ContentCardDivider()

                    ContentMenuRow(
                        title: "EPG refresh frequency",
                        subtitle: "How often to reload program guide data",
                        value: prefs.epgRefresh.title
                    ) {
                        ForEach(EPGRefreshFrequency.allCases) { option in
                            Button {
                                prefs.epgRefresh = option
                            } label: {
                                if prefs.epgRefresh == option {
                                    Label(option.title, systemImage: "checkmark")
                                } else {
                                    Text(option.title)
                                }
                            }
                        }
                    }

                    ContentCardDivider()

                    Button {
                        Task { await library.reload() }
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 10) {
                                Text("EPG loading status")
                                    .font(.inter(15.5, .medium))
                                    .foregroundStyle(Color.white.opacity(0.95))
                                Spacer(minLength: 8)
                                Text(epgStatusText)
                                    .font(.interDigits(13.5, .semibold))
                                    .foregroundStyle(epgStatusColor)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                            }
                            Text(epgHostSubtitle)
                                .font(.inter(12.5, .medium))
                                .foregroundStyle(Color.white.opacity(0.46))
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 14)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(library.isLoading || library.activeProfile == nil)
                }

                // Danger zone
                ContentSettingsSection(title: "Danger zone") {
                    Button(role: .destructive) {
                        confirmingResetProgress = true
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 10) {
                                Image(systemName: "trash")
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(Color(red: 1.0, green: 0.34, blue: 0.36))
                                Text("Reset all watch progress")
                                    .font(.inter(15.5, .semibold))
                                    .foregroundStyle(Color(red: 1.0, green: 0.34, blue: 0.36))
                                Spacer()
                                if resettingToast {
                                    Text("Cleared")
                                        .font(.inter(12.5, .semibold))
                                        .foregroundStyle(Color.white.opacity(0.60))
                                }
                            }
                            Text("Permanently deletes all movie and series watch progress")
                                .font(.inter(12.5, .medium))
                                .foregroundStyle(Color(red: 1.0, green: 0.38, blue: 0.40).opacity(0.75))
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 14)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, LineupPanelStyle.margin)
            .padding(.top, 12)
            .padding(.bottom, 36)
        }
        .background { MobileSettingsBackdrop() }
        .lineupPresentation()
        .navigationTitle("Content")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .mobileHideScrollEdges()
        .confirmationDialog(
            "Reset all watch progress?",
            isPresented: $confirmingResetProgress,
            titleVisibility: .visible
        ) {
            Button("Reset all watch progress", role: .destructive) {
                media.clearLocalPlayback()
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                withAnimation { resettingToast = true }
                Task {
                    try? await Task.sleep(for: .seconds(2))
                    withAnimation { resettingToast = false }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes Continue Watching and local watched history on this device. Watch state on your servers and Simkl is not deleted.")
        }
    }
}

// MARK: - Content Management (Movies / Series / Live)

struct MobileContentManagementView: View {
    @Environment(SportsLibrary.self) private var library
    @Environment(MediaLibrary.self) private var media
    @AppStorage(MobileGuideCategoryVisibility.storageKey) private var hiddenLiveRaw = "{}"
    @State private var prefs = ContentPreferencesStore.shared
    @State private var selectedKind: ContentCategoryKind = .movies
    @State private var hideHiddenRows = false
    @State private var renamingCategory: XtreamCategory?
    @State private var renameDraft = ""
    @Namespace private var tabNamespace

    private var rawCategories: [XtreamCategory] {
        switch selectedKind {
        case .movies:
            return media.providerVOD.ready?.catalog.filmCategories ?? []
        case .series:
            return media.providerVOD.ready?.catalog.showCategories ?? []
        case .live:
            return library.categories
        }
    }

    private var arrangedCategories: [XtreamCategory] {
        let sorted = prefs.arranged(rawCategories, kind: selectedKind)
        if hideHiddenRows {
            return sorted.filter { !isHidden($0) }
        }
        return sorted
    }

    private func isManuallyHidden(_ category: XtreamCategory) -> Bool {
        switch selectedKind {
        case .live:
            let origin = library.categorySource(for: category.id)
            return MobileGuideCategoryVisibility(hiddenLiveRaw)
                .isHidden(origin.categoryID, provider: origin.profileID)
        case .movies, .series:
            return prefs.hiddenVODCategoryIDs(for: selectedKind).contains(category.id)
        }
    }

    private func isHidden(_ category: XtreamCategory) -> Bool {
        isManuallyHidden(category) || prefs.matchesSmartHide(category.categoryName, for: selectedKind)
    }

    private func toggleHidden(_ category: XtreamCategory) {
        let currentlyHidden = isManuallyHidden(category)
        switch selectedKind {
        case .live:
            let origin = library.categorySource(for: category.id)
            if let updated = MobileGuideCategoryVisibility(hiddenLiveRaw)
                .setting(!currentlyHidden, category: origin.categoryID, provider: origin.profileID) {
                hiddenLiveRaw = updated
                CloudSettingsSync.shared.localSettingsChanged()
            }
        case .movies, .series:
            prefs.setVODCategoryHidden(!currentlyHidden, id: category.id, kind: selectedKind)
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    private func moveCategories(from source: IndexSet, to destination: Int) {
        var ids = arrangedCategories.map(\.id)
        ids.move(fromOffsets: source, toOffset: destination)
        prefs.setCustomOrder(ids, for: selectedKind)
    }

    var body: some View {
        VStack(spacing: 14) {
            // Segmented Movies / Series / Live pill
            HStack(spacing: 4) {
                ForEach(ContentCategoryKind.allCases) { kind in
                    let isSelected = kind == selectedKind
                    Button {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                            selectedKind = kind
                        }
                        UISelectionFeedbackGenerator().selectionChanged()
                    } label: {
                        Text(kind.title)
                            .font(.inter(14, isSelected ? .semibold : .medium))
                            .foregroundStyle(isSelected ? .white : Color.white.opacity(0.64))
                            .frame(maxWidth: .infinity)
                            .frame(height: 34)
                            .background {
                                if isSelected {
                                    Capsule()
                                        .fill(LineupAccent.current.themePillFill)
                                        .matchedGeometryEffect(id: "contentKindTab", in: tabNamespace)
                                }
                            }
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(4)
            .background(Color.white.opacity(0.08), in: Capsule())
            .padding(.horizontal, LineupPanelStyle.margin)
            .padding(.top, 8)

            // Order + Smart Hide card
            ContentCard {
                ContentMenuRow(
                    title: "Category Order",
                    subtitle: nil,
                    value: prefs.categoryOrder(for: selectedKind).title
                ) {
                    ForEach(ContentCategoryOrder.allCases) { order in
                        Button {
                            prefs.setCategoryOrder(order, for: selectedKind)
                        } label: {
                            if prefs.categoryOrder(for: selectedKind) == order {
                                Label(order.title, systemImage: "checkmark")
                            } else {
                                Text(order.title)
                            }
                        }
                    }
                }

                ContentCardDivider()

                NavigationLink {
                    MobileSmartHideView(kind: selectedKind)
                } label: {
                    HStack(spacing: 10) {
                        Text("Smart Hide")
                            .font(.inter(15.5, .medium))
                            .foregroundStyle(Color.white.opacity(0.95))
                        Spacer()
                        Text("\(prefs.smartHideKeywords(for: selectedKind).count)")
                            .font(.interDigits(14.5, .semibold))
                            .foregroundStyle(LineupStyle.highlight)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(Color.white.opacity(0.32))
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, LineupPanelStyle.margin)

            // Filter hidden toggle aligned above the eye column
            HStack {
                Spacer()
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        hideHiddenRows.toggle()
                    }
                } label: {
                    Image(systemName: hideHiddenRows ? "eye" : "eye.slash")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(hideHiddenRows ? LineupStyle.highlight : Color.white.opacity(0.70))
                        .frame(width: 36, height: 36)
                        .background(Color.white.opacity(0.08), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(hideHiddenRows ? "Show hidden categories" : "Hide hidden categories")
            }
            .padding(.horizontal, LineupPanelStyle.margin + 28)

            // Category list
            if arrangedCategories.isEmpty {
                Spacer()
                VStack(spacing: 8) {
                    Image(systemName: selectedKind == .live ? "tv" : "film")
                        .font(.system(size: 28, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.28))
                    Text("No \(selectedKind.title.lowercased()) categories loaded")
                        .font(.inter(15, .semibold))
                        .foregroundStyle(Color.white.opacity(0.56))
                }
                Spacer()
            } else {
                List {
                    ForEach(arrangedCategories) { category in
                        let hidden = isHidden(category)
                        let smartHidden = prefs.matchesSmartHide(category.categoryName, for: selectedKind)
                        HStack(spacing: 10) {
                            Text(prefs.displayName(for: category, kind: selectedKind))
                                .font(.inter(15, .medium))
                                .foregroundStyle(hidden ? Color.white.opacity(0.36) : Color.white.opacity(0.95))
                                .lineLimit(2)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 12)
                                .background(
                                    Color.white.opacity(hidden ? 0.035 : 0.075),
                                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                                )

                            Button {
                                renamingCategory = category
                                renameDraft = prefs.displayName(for: category, kind: selectedKind)
                            } label: {
                                Image(systemName: "square.and.pencil")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(Color.white.opacity(0.72))
                                    .frame(width: 38, height: 38)
                                    .background(Color.white.opacity(0.08), in: Circle())
                            }
                            .buttonStyle(.plain)

                            Button {
                                toggleHidden(category)
                            } label: {
                                Image(systemName: hidden ? "eye.slash" : "eye")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(hidden ? LineupStyle.highlight : Color.white.opacity(0.78))
                                    .frame(width: 38, height: 38)
                                    .background(Color.white.opacity(0.08), in: Circle())
                            }
                            .buttonStyle(.plain)
                            .disabled(smartHidden && !isManuallyHidden(category))
                            .opacity(smartHidden && !isManuallyHidden(category) ? 0.55 : 1)
                        }
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets(top: 4, leading: LineupPanelStyle.margin, bottom: 4, trailing: LineupPanelStyle.margin))
                    }
                    .onMove(perform: moveCategories)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .environment(\.editMode, .constant(.active))
            }
        }
        .background { MobileSettingsBackdrop() }
        .lineupPresentation()
        .navigationTitle("Content management")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .mobileHideScrollEdges()
        .alert("Rename Category", isPresented: Binding(
            get: { renamingCategory != nil },
            set: { if !$0 { renamingCategory = nil } }
        )) {
            TextField("Category name", text: $renameDraft)
            Button("Save") {
                if let cat = renamingCategory {
                    prefs.setCustomName(renameDraft, for: cat.id, kind: selectedKind)
                }
                renamingCategory = nil
            }
            Button("Reset") {
                if let cat = renamingCategory {
                    prefs.setCustomName("", for: cat.id, kind: selectedKind)
                }
                renamingCategory = nil
            }
            Button("Cancel", role: .cancel) { renamingCategory = nil }
        } message: {
            if let cat = renamingCategory {
                Text("Original name: \(cat.categoryName)")
            }
        }
    }
}

// MARK: - Smart Hide Keywords

struct MobileSmartHideView: View {
    let kind: ContentCategoryKind
    @State private var prefs = ContentPreferencesStore.shared
    @State private var keywordInput = ""

    private var keywords: [String] {
        prefs.smartHideKeywords(for: kind)
    }

    private func addKeyword() {
        let trimmed = keywordInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        prefs.addSmartHideKeyword(trimmed, for: kind)
        keywordInput = ""
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Keywords")
                        .font(.inter(16, .semibold))
                        .foregroundStyle(Color.white.opacity(0.76))
                    Text("Categories containing these keywords will be automatically hidden.")
                        .font(.inter(13, .medium))
                        .foregroundStyle(Color.white.opacity(0.48))
                }

                HStack(spacing: 10) {
                    TextField("e.g. 'xxx'", text: $keywordInput)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.inter(15.5, .medium))
                        .foregroundStyle(.white)
                        .submitLabel(.done)
                        .onSubmit(addKeyword)

                    Button(action: addKeyword) {
                        Image(systemName: "plus.circle.fill")
                            .font(.system(size: 24, weight: .semibold))
                            .foregroundStyle(LineupStyle.highlight)
                    }
                    .buttonStyle(.plain)
                    .disabled(keywordInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .opacity(keywordInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.45 : 1)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(Color.white.opacity(0.10), in: Capsule())

                if !keywords.isEmpty {
                    ContentCard {
                        ForEach(Array(keywords.enumerated()), id: \.element) { idx, word in
                            if idx > 0 { ContentCardDivider() }
                            HStack {
                                Text(word)
                                    .font(.inter(15, .medium))
                                    .foregroundStyle(Color.white.opacity(0.92))
                                Spacer()
                                Button {
                                    prefs.removeSmartHideKeyword(word, for: kind)
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 18))
                                        .foregroundStyle(Color.white.opacity(0.42))
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 12)
                        }
                    }
                }
            }
            .padding(.horizontal, LineupPanelStyle.margin)
            .padding(.top, 16)
            .padding(.bottom, 32)
        }
        .background { MobileSettingsBackdrop() }
        .lineupPresentation()
        .navigationTitle("Smart Hide")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .mobileHideScrollEdges()
    }
}

// MARK: - Metadata Settings

struct MobileContentMetadataView: View {
    @Environment(MediaLibrary.self) private var media
    @State private var prefs = ContentPreferencesStore.shared
    @State private var clearedCacheToast = false

    private var selectedLanguage: ContentMetadataLanguage {
        ContentMetadataLanguage.option(for: prefs.metadataLanguage)
    }

    private func sourceLabel(_ source: LibraryMetadataSource) -> String {
        switch source {
        case .tmdb: "TMDB"
        case .tvdb: "TVDB"
        case .provider: "Playlist"
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                ContentCard {
                    ContentMenuRow(
                        title: "Metadata source",
                        subtitle: "TMDB: posters, ratings and descriptions from the web. Playlist: use only data from IPTV provider.",
                        value: sourceLabel(media.metadataSource)
                    ) {
                        ForEach([LibraryMetadataSource.tmdb, .tvdb, .provider]) { source in
                            Button {
                                media.setMetadataSource(source)
                            } label: {
                                if media.metadataSource == source {
                                    Label(sourceLabel(source), systemImage: "checkmark")
                                } else {
                                    Text(sourceLabel(source))
                                }
                            }
                        }
                    }

                    ContentCardDivider()

                    ContentMenuRow(
                        title: "Metadata language",
                        subtitle: "Language for movie, series and program information (TMDB)",
                        value: selectedLanguage.title
                    ) {
                        ForEach(ContentMetadataLanguage.all) { lang in
                            Button {
                                prefs.metadataLanguage = lang.code
                            } label: {
                                if prefs.metadataLanguage == lang.code {
                                    Label(lang.title, systemImage: "checkmark")
                                } else {
                                    Text(lang.title)
                                }
                            }
                        }
                    }

                    ContentCardDivider()

                    Toggle(isOn: Binding(
                        get: { prefs.includeAdultContent },
                        set: { prefs.includeAdultContent = $0 }
                    )) {
                        Text("Include adult content")
                            .font(.inter(15.5, .medium))
                            .foregroundStyle(Color.white.opacity(0.95))
                    }
                    .tint(LineupStyle.highlight)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }

                VStack(alignment: .leading, spacing: 8) {
                    ContentCard {
                        Button {
                            LineupArt.clearCache()
                            UINotificationFeedbackGenerator().notificationOccurred(.success)
                            withAnimation { clearedCacheToast = true }
                            Task {
                                try? await Task.sleep(for: .seconds(2))
                                withAnimation { clearedCacheToast = false }
                            }
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "arrow.clockwise")
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(LineupStyle.highlight)
                                Text(clearedCacheToast ? "Poster cache cleared" : "Clear poster cache")
                                    .font(.inter(15.5, .semibold))
                                    .foregroundStyle(LineupStyle.highlight)
                                Spacer()
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 14)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }

                    Text("Forces poster artwork to be re-fetched from the network. Use this if you see placeholders instead of cover art.")
                        .font(.inter(12.5, .medium))
                        .foregroundStyle(Color.white.opacity(0.48))
                        .padding(.horizontal, 6)
                }
            }
            .padding(.horizontal, LineupPanelStyle.margin)
            .padding(.top, 12)
            .padding(.bottom, 36)
        }
        .background { MobileSettingsBackdrop() }
        .lineupPresentation()
        .navigationTitle("Metadata")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .mobileHideScrollEdges()
    }
}

// MARK: - Shared Content UI Primitives

private struct ContentSettingsSection<Content: View>: View {
    let title: String
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(title)
                .font(.inter(15, .medium))
                .foregroundStyle(Color.white.opacity(0.56))
                .padding(.horizontal, 6)
            ContentCard { content() }
        }
    }
}

private struct ContentCard<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        VStack(spacing: 0) { content() }
            .background(Color.white.opacity(0.075), in: shape)
            .overlay(shape.strokeBorder(Color.white.opacity(0.08), lineWidth: 1))
            .clipShape(shape)
    }
}

private struct ContentCardDivider: View {
    var body: some View {
        Rectangle()
            .fill(Color.white.opacity(0.08))
            .frame(height: 0.8)
            .padding(.horizontal, 16)
    }
}

private struct ContentNavRow: View {
    let symbol: String
    let title: String
    let subtitle: String

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    Image(systemName: symbol)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(LineupStyle.highlight)
                        .frame(width: 22)
                    Text(title)
                        .font(.inter(15.5, .semibold))
                        .foregroundStyle(Color.white.opacity(0.95))
                }
                Text(subtitle)
                    .font(.inter(12.5, .medium))
                    .foregroundStyle(Color.white.opacity(0.48))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(Color.white.opacity(0.28))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .contentShape(Rectangle())
    }
}

private struct ContentMenuRow<MenuContent: View>: View {
    let title: String
    let subtitle: String?
    let value: String
    @ViewBuilder var menuContent: () -> MenuContent

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Text(title)
                    .font(.inter(15.5, .medium))
                    .foregroundStyle(Color.white.opacity(0.95))
                Spacer(minLength: 8)
                Menu {
                    menuContent()
                } label: {
                    HStack(spacing: 4) {
                        Text(value)
                            .font(.inter(14.5, .semibold))
                            .foregroundStyle(LineupStyle.highlight)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundStyle(LineupStyle.highlight)
                    }
                    .padding(.vertical, 2)
                }
            }
            if let subtitle {
                Text(subtitle)
                    .font(.inter(12.5, .medium))
                    .foregroundStyle(Color.white.opacity(0.46))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }
}
