import SwiftUI
import UIKit

private struct MobileShelfBleedKey: EnvironmentKey {
    static let defaultValue = EdgeInsets()
}

extension EnvironmentValues {
    /// How far a Library row may run past the column it is laid out in: the
    /// side margins the Duo's tabs sit in. Headers keep to the column; the
    /// rows of cards scroll on to the screen's edge.
    var mobileShelfBleed: EdgeInsets {
        get { self[MobileShelfBleedKey.self] }
        set { self[MobileShelfBleedKey.self] = newValue }
    }
}

extension View {
    /// A Library row that scrolls sideways: it runs into the side margins,
    /// its first card still level with the header and its last able to
    /// scroll clear of the tabs.
    func mobileShelfRowBleed(_ bleed: EdgeInsets) -> some View {
        padding(.leading, -bleed.leading).padding(.trailing, -bleed.trailing)
    }
}

struct MobileLibraryShelfMetrics: Equatable {
    let width: CGFloat
    let ratio: CGFloat
    let titleHeight: CGFloat
    let metadataHeight: CGFloat
    /// Art to title, and title to the line under it.
    var gaps: CGFloat = 20
    /// A card with its own height: Continue Watching's, whose title and time
    /// sit on the picture rather than under it.
    var fixedCardHeight: CGFloat? = nil
    var cardHeight: CGFloat { fixedCardHeight ?? width / ratio + titleHeight + metadataHeight + gaps }
    var height: CGFloat { cardHeight + 16 }
}

/// Kept in SwiftUI state without publishing every scroll pixel back through
/// the Library. A lazy vertical stack may recreate the native row later.
final class MobileLibraryShelfPosition {
    var key: String?
    var distance: CGFloat = 0
    var offset: CGFloat = 0
}

struct MobileLibraryShelf: View {
    @Environment(MediaLibrary.self) private var media
    @Environment(\.mobileHoldMenu) private var holdMenu
    @Environment(\.mobileShelfBleed) private var bleed
    @ScaledMetric(relativeTo: .subheadline) private var titleHeight: CGFloat = 40
    @ScaledMetric(relativeTo: .caption2) private var metadataHeight: CGFloat = 16
    /// One line of a card's title, for rows whose cards hold no more.
    @ScaledMetric(relativeTo: .subheadline) private var titleLineHeight: CGFloat = 20
    @State private var position = MobileLibraryShelfPosition()
    let items: [MediaItem]
    let shape: MediaArtShape
    var width: CGFloat? = nil
    var showsResumeProgress = false
    var discoversSources = false
    let onSelect: (MediaItem) -> Void

    var body: some View {
        let metrics = self.metrics
        MobileLibraryShelfView(items: items, shape: shape, metrics: metrics, media: media,
            position: position, holdMenu: holdMenu, showsResumeProgress: showsResumeProgress, discoversSources: discoversSources,
            bleed: bleed, onSelect: onSelect)
            .frame(height: metrics.height)
            .mobileShelfRowBleed(bleed)
    }

    private var metrics: MobileLibraryShelfMetrics {
        if showsResumeProgress {
            let width = self.width ?? ContinueWatchingCard.shelfWidth
            return MobileLibraryShelfMetrics(width: width, ratio: shape.ratio, titleHeight: 0, metadataHeight: 0,
                gaps: 0, fixedCardHeight: ContinueWatchingCard.height(for: width))
        }
        let width = self.width ?? (shape.isPoster ? 150 : 232)
        guard !items.isEmpty, items.allSatisfy({ MediaItemCard.isGrouping($0) }) else {
            return MobileLibraryShelfMetrics(width: width, ratio: shape.ratio,
                titleHeight: titleHeight, metadataHeight: metadataHeight)
        }
        // Collections and services: their art and a one-line name, with a
        // count under it only where a card has one. Room for a second title
        // line and a year left a band of empty panel under a row of
        // landscape collections.
        let counts = items.contains { ($0.childCount ?? 0) > 0 }
        return MobileLibraryShelfMetrics(width: width, ratio: shape.ratio, titleHeight: titleLineHeight,
            metadataHeight: counts ? metadataHeight : 0, gaps: counts ? 20 : 10)
    }
}

/// Fixed-size, recycled cells let UIKit handle horizontal momentum and tap
/// cancellation. Late artwork/title updates cannot resize the scroll content.
struct MobileLibraryShelfView: UIViewRepresentable {
    let items: [MediaItem]
    let shape: MediaArtShape
    let metrics: MobileLibraryShelfMetrics
    let media: MediaLibrary
    let position: MobileLibraryShelfPosition
    let holdMenu: MobileHoldMenu?
    var showsResumeProgress = false
    var discoversSources = false
    var bleed = EdgeInsets()
    let onSelect: (MediaItem) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UICollectionView {
        context.coordinator.makeCollectionView()
    }

    func updateUIView(_ view: UICollectionView, context: Context) {
        context.coordinator.update(self)
    }

    static func dismantleUIView(_ view: UICollectionView, coordinator: Coordinator) {
        coordinator.rememberPositionIfReady()
        (view as? MobileLibraryCollectionView)?.didLayout = nil
        view.prefetchDataSource = nil
        view.delegate = nil
        view.dataSource = nil
    }

    @MainActor
    final class Coordinator: NSObject, UICollectionViewDataSource, UICollectionViewDelegate,
                             UICollectionViewDataSourcePrefetching {
        private var owner: MobileLibraryShelfView
        private var items: [MediaItem] = []
        private var metrics: MobileLibraryShelfMetrics?
        private var shape: MediaArtShape?
        private var restoring = false
        private var needsRestore = false
        weak var collection: UICollectionView?

        init(_ owner: MobileLibraryShelfView) { self.owner = owner }

        static func sectionInset(_ bleed: EdgeInsets) -> UIEdgeInsets {
            UIEdgeInsets(top: 8, left: LineupPanelStyle.inset + bleed.leading,
                         bottom: 8, right: LineupPanelStyle.inset + bleed.trailing)
        }

        func makeCollectionView() -> UICollectionView {
            let layout = UICollectionViewFlowLayout()
            layout.scrollDirection = .horizontal
            layout.estimatedItemSize = .zero
            layout.minimumLineSpacing = 14
            layout.sectionInset = Self.sectionInset(owner.bleed)
            let view = MobileLibraryCollectionView(frame: .zero, collectionViewLayout: layout)
            view.backgroundColor = .clear
            view.showsHorizontalScrollIndicator = false
            view.contentInsetAdjustmentBehavior = .never
            view.isDirectionalLockEnabled = true
            view.delaysContentTouches = false
            view.selfSizingInvalidation = .disabled
            view.register(UICollectionViewCell.self, forCellWithReuseIdentifier: "poster")
            view.dataSource = self
            view.delegate = self
            view.prefetchDataSource = self
            let hold = UILongPressGestureRecognizer(target: self, action: #selector(held(_:)))
            hold.minimumPressDuration = 0.4
            hold.allowableMovement = 10
            view.addGestureRecognizer(hold)
            collection = view
            view.didLayout = { [weak self] in self?.didLayout() }
            update(owner, initial: true)
            return view
        }

        func update(_ next: MobileLibraryShelfView, initial: Bool = false) {
            guard let collection else { return }
            let styleChanged = owner.showsResumeProgress != next.showsResumeProgress
            if let layout = collection.collectionViewLayout as? UICollectionViewFlowLayout,
               layout.sectionInset != Self.sectionInset(next.bleed) {
                layout.sectionInset = Self.sectionInset(next.bleed)
            }
            owner = next // Actions always use the current screen and item.
            let geometryChanged = metrics != next.metrics || shape != next.shape
            let dataChanged = items != next.items
            guard initial || geometryChanged || styleChanged || dataChanged else {
                if UIAccessibility.isVoiceOverRunning {
                    for cell in collection.visibleCells {
                        if let path = collection.indexPath(for: cell), items.indices.contains(path.item) {
                            setAccessibility(cell, item: items[path.item])
                        }
                    }
                }
                return
            }
            if !initial { rememberPosition() }
            let oldKeys = items.map(\.libraryKey)
            let newKeys = next.items.map(\.libraryKey)
            let changed = next.items.indices.filter { index in
                items.indices.contains(index) && items[index] != next.items[index]
            }
            items = next.items
            metrics = next.metrics
            shape = next.shape
            restoring = true
            UIView.performWithoutAnimation {
                if geometryChanged, let layout = collection.collectionViewLayout as? UICollectionViewFlowLayout {
                    layout.itemSize = CGSize(width: next.metrics.width, height: next.metrics.cardHeight)
                }
                if initial || geometryChanged || styleChanged || oldKeys != newKeys {
                    needsRestore = true
                    collection.reloadData()
                    if collection.bounds.width > 0, collection.bounds.height > 0 {
                        collection.layoutIfNeeded()
                        didLayout()
                    }
                } else if !changed.isEmpty {
                    collection.reconfigureItems(at: changed.map { IndexPath(item: $0, section: 0) })
                }
            }
            restoring = false
        }

        func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
            items.count
        }

        func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "poster", for: indexPath)
            let item = items[indexPath.item]
            let size = owner.metrics
            let shape = owner.shape
            let media = owner.media
            let showsResumeProgress = owner.showsResumeProgress
            cell.contentConfiguration = UIHostingConfiguration {
                Group {
                    if showsResumeProgress {
                        ContinueWatchingCard(item: item, width: size.width)
                    } else {
                        MediaItemCard(item: item, shape: shape, showsResumeProgress: showsResumeProgress)
                    }
                }
                .environment(media)
                .frame(width: size.width, height: size.cardHeight, alignment: .topLeading)
                .id(item.libraryKey)
                .allowsHitTesting(false)
            }.margins(.all, 0)
            cell.backgroundColor = .clear
            setAccessibility(cell, item: item)
            cell.accessibilityCustomActions = [UIAccessibilityCustomAction(name: "More") { [weak self] _ in
                self?.showMenu(key: item.libraryKey) ?? false
            }]
            return cell
        }

        private func setAccessibility(_ cell: UICollectionViewCell, item: MediaItem) {
            cell.isAccessibilityElement = true
            cell.accessibilityTraits = .button
            let displayed = owner.media.displayItem(item)
            if let show = owner.shape.showTitle(for: displayed) {
                cell.accessibilityLabel = [show, displayed.episodeCode, displayed.name].compactMap { $0 }.joined(separator: ", ")
            } else {
                cell.accessibilityLabel = displayed.name
            }
            if UIAccessibility.isVoiceOverRunning {
                cell.accessibilityValue = owner.media.cardPlayback(for: item,
                    asShow: item.isSeries || (owner.shape.isPoster && item.type == "Episode"))?.spoken
            } else {
                cell.accessibilityValue = nil
            }
        }

        func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
            collectionView.deselectItem(at: indexPath, animated: false)
            guard items.indices.contains(indexPath.item) else { return }
            owner.onSelect(items[indexPath.item])
        }

        @objc func held(_ gesture: UILongPressGestureRecognizer) {
            guard gesture.state == .began, let collection,
                  let index = collection.indexPathForItem(at: gesture.location(in: collection)),
                  items.indices.contains(index.item) else { return }
            if showMenu(key: items[index.item].libraryKey) {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            }
        }

        @discardableResult private func showMenu(key: String) -> Bool {
            guard let item = items.first(where: { $0.libraryKey == key }), let menu = owner.holdMenu else { return false }
            let choose = owner.onSelect
            let choices = owner.discoversSources
                ? [MobileMenuItem("Find in My Sources", symbol: "magnifyingglass") { choose(item) }]
                : owner.media.cardMenuItems(for: item)
            guard !choices.isEmpty else { return false }
            menu.present(owner.media.displayItem(item).name, symbol: item.type == "Episode" ? "tv" : "film",
                         message: nil, items: choices)
            return true
        }

        func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
            // Prefetch nearby upcoming cells ahead of horizontal flicks so
            // posters are already decoded in memory on frame 0.
            for path in indexPaths.prefix(8) where items.indices.contains(path.item) {
                if owner.showsResumeProgress {
                    let width = owner.metrics.width
                    LineupArt.prefetch(ContinueWatchingCard.pictureURL(for: items[path.item], width: width, in: owner.media),
                                       pixels: LineupArt.pixels(for: width))
                    continue
                }
                let art = MediaItemCard.art(for: items[path.item], shape: owner.shape, in: owner.media,
                                           scale: collectionView.traitCollection.displayScale)
                LineupArt.prefetch(art.url, pixels: art.pixels)
            }
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            guard !restoring, !needsRestore else { return }
            if scrollView.isDragging || scrollView.isDecelerating {
                owner.position.offset = scrollView.contentOffset.x
            } else {
                rememberPosition()
            }
        }

        func rememberPositionIfReady() {
            if !restoring, !needsRestore { rememberPosition() }
        }

        func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
            if !decelerate, !restoring, !needsRestore { rememberPosition() }
        }

        func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
            if !restoring, !needsRestore { rememberPosition() }
        }

        func didLayout() {
            guard needsRestore, let collection, collection.bounds.width > 0,
                  collection.bounds.height > 0, collection.bounds.height >= owner.metrics.height - 1 else { return }
            needsRestore = false
            let wasRestoring = restoring
            restoring = true
            restorePosition()
            restoring = wasRestoring
        }

        private func rememberPosition() {
            guard let collection else { return }
            owner.position.offset = collection.contentOffset.x
            guard let first = collection.collectionViewLayout.layoutAttributesForElements(in: collection.bounds)?
                .filter({ $0.representedElementCategory == .cell && $0.frame.maxX > collection.contentOffset.x })
                .min(by: { $0.frame.minX < $1.frame.minX }), items.indices.contains(first.indexPath.item) else { return }
            owner.position.key = items[first.indexPath.item].libraryKey
            owner.position.distance = collection.contentOffset.x - first.frame.minX
        }

        private func restorePosition() {
            guard let collection else { return }
            var offset = owner.position.offset
            if let key = owner.position.key, let index = items.firstIndex(where: { $0.libraryKey == key }),
               let attributes = collection.layoutAttributesForItem(at: IndexPath(item: index, section: 0)) {
                offset = attributes.frame.minX + owner.position.distance
            }
            collection.setContentOffset(CGPoint(x: max(0, min(offset,
                max(0, collection.contentSize.width - collection.bounds.width))), y: 0), animated: false)
        }
    }
}

final class MobileLibraryCollectionView: UICollectionView {
    var didLayout: (() -> Void)?
    override func layoutSubviews() {
        super.layoutSubviews()
        didLayout?()
    }
}
