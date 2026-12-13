#if DEBUG
import AppKit
import LiveWallpaperCore
import SwiftUI

struct LibraryCollectionView: NSViewRepresentable {
    static let enabled = ProcessInfo.processInfo.arguments.contains("-LoomscreenAppKitGrid")
    static let nativeCards = ProcessInfo.processInfo.arguments.contains("-LoomscreenNativeCards")

    let items: [LibraryItem]
    let tileSize: LibraryTileSize
    let topInset: CGFloat
    let bottomInset: CGFloat
    let stage: EditDeskStageModel
    let preview: LibraryGridPreview
    let native: (@MainActor (LibraryItem) -> LibraryNativeCard.Content)?
    let tile: @MainActor (LibraryItem, Int) -> AnyView

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.horizontalScrollElasticity = .none
        let grid = NSCollectionView()
        grid.backgroundColors = [.clear]
        grid.isSelectable = false
        grid.collectionViewLayout = context.coordinator.layout
        grid.register(LibraryCollectionItem.self, forItemWithIdentifier: LibraryCollectionItem.identifier)
        grid.register(LibraryNativeCard.self, forItemWithIdentifier: LibraryNativeCard.identifier)
        grid.dataSource = context.coordinator
        scroll.documentView = grid
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let grid = scroll.documentView as? NSCollectionView else { return }
        context.coordinator.tracker.bind(stage: stage, preview: preview, scroll: scroll)
        context.coordinator.update(self, in: grid, environment: context.environment)
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        coordinator.tracker.detach()
        (scroll.documentView as? NSCollectionView)?.dataSource = nil
        coordinator.source = nil
        coordinator.environment = nil
    }

    @MainActor final class Coordinator: NSObject, NSCollectionViewDataSource {
        fileprivate let layout = LibraryCollectionLayout()
        fileprivate var source: LibraryCollectionView?
        fileprivate var environment: EnvironmentValues?
        /// Every item made so far: AppKit keeps prepared items off screen too, and shows them again without asking.
        private let made = NSHashTable<NSCollectionViewItem>.weakObjects()

        let tracker = LibraryScrollTracker()

        func update(_ next: LibraryCollectionView, in grid: NSCollectionView, environment: EnvironmentValues) {
            let changed = (source?.native == nil) != (next.native == nil)
                || source?.items.elementsEqual(next.items, by: { $0.id == $1.id }) != true
            source = next
            self.environment = environment
            layout.configure(size: next.tileSize, top: next.topInset, bottom: next.bottomInset)
            if changed {
                grid.reloadData()
            } else {
                for item in made.allObjects {
                    if let index = grid.indexPath(for: item)?.item {
                        configure(item, at: index)
                    }
                }
            }
        }

        func collectionView(_: NSCollectionView, numberOfItemsInSection _: Int) -> Int {
            source?.items.count ?? 0
        }

        func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
            let identifier = source?.native == nil ? LibraryCollectionItem.identifier : LibraryNativeCard.identifier
            let item = collectionView.makeItem(withIdentifier: identifier, for: indexPath)
            made.add(item)
            configure(item, at: indexPath.item)
            return item
        }

        private func configure(_ cell: NSCollectionViewItem, at index: Int) {
            guard let source, source.items.indices.contains(index), let environment else { return }
            let item = source.items[index]
            if let card = cell as? LibraryNativeCard, let native = source.native {
                card.configure(item: item, content: native(item))
                return
            }
            guard let cell = cell as? LibraryCollectionItem else { return }
            let tile = source.tile
            cell.host.rootView = AnyView(LibraryHostedTile { tile(item, index) }
                .id(item.id)
                .environment(\.self, environment))
        }
    }
}

private struct LibraryHostedTile: View {
    let content: @MainActor () -> AnyView

    var body: some View { content() }
}

private final class LibraryCollectionItem: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("Loomscreen.LibraryTile")
    let host = NSHostingView(rootView: AnyView(EmptyView()))

    override func loadView() {
        host.sizingOptions = []
        view = host
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        host.rootView = AnyView(EmptyView())
    }
}

final class LibraryCollectionLayout: NSCollectionViewLayout {
    private var size = LibraryTileSize.defaultSize
    /// The bands of the scroll view under the top and bottom bars, where nothing can be seen or clicked.
    private(set) var top: CGFloat = 0
    private(set) var bottom: CGFloat = 0
    /// The viewport width the current layout was prepared for; a scroll changes only the viewport's origin.
    private var preparedWidth: CGFloat = 0

    func configure(size: LibraryTileSize, top: CGFloat, bottom: CGFloat) {
        guard self.size != size || self.top != top || self.bottom != bottom else { return }
        self.size = size
        self.top = top
        self.bottom = bottom
        invalidateLayout()
    }

    private var width: CGFloat {
        collectionView?.enclosingScrollView?.contentSize.width ?? 0
    }

    var columns: Int { StageGeometry.gridColumns(windowWidth: width, size: size) }

    override var collectionViewContentSize: NSSize {
        guard let grid = collectionView else { return .zero }
        let count = grid.numberOfItems(inSection: 0)
        let height = count > 0 ? frame(at: count - 1).maxY + DesignTokens.LibraryGrid.verticalPadding + bottom : 0
        return CGSize(width: width, height: max(height, grid.enclosingScrollView?.contentSize.height ?? 0))
    }

    override func prepare() {
        super.prepare()
        preparedWidth = width
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: NSRect) -> Bool {
        newBounds.width != preparedWidth
    }

    private func frame(at index: Int) -> CGRect {
        StageGeometry.gridFrame(index: index, windowWidth: width, size: size)
            .offsetBy(dx: 0, dy: top - StageGeometry.gridTop)
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> NSCollectionViewLayoutAttributes? {
        let attributes = NSCollectionViewLayoutAttributes(forItemWith: indexPath)
        attributes.frame = frame(at: indexPath.item)
        return attributes
    }

    override func layoutAttributesForElements(in rect: NSRect) -> [NSCollectionViewLayoutAttributes] {
        guard let grid = collectionView else { return [] }
        let clipped = rect.intersection(CGRect(origin: .zero, size: collectionViewContentSize))
        guard !clipped.isEmpty else { return [] }
        let range = StageGeometry.visibleGridCards(
            count: grid.numberOfItems(inSection: 0),
            windowSize: CGSize(width: width, height: clipped.height + StageGeometry.gridTop),
            scrollOffset: clipped.minY, size: size, contentInset: top
        )
        return range.compactMap { layoutAttributesForItem(at: IndexPath(item: $0, section: 0)) }
    }
}
#endif
