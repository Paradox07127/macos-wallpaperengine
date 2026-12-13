#if !LITE_BUILD
import AppKit
@testable import LiveWallpaper
import LiveWallpaperCore
import SwiftUI
import Testing


private enum GridDragDisplays {
    static let left: CGDirectDisplayID = 0x6D1D_0001
    static let right: CGDirectDisplayID = 0x6D1D_0002
}

/// AppKit traps when a bare `NSScreen()` is asked these.
private final class GridDragLeftScreen: NSScreen {
    override var frame: NSRect {
        NSRect(x: 0, y: 0, width: 1920, height: 1080)
    }

    override var visibleFrame: NSRect {
        frame
    }

    override var deviceDescription: [NSDeviceDescriptionKey: Any] {
        [NSDeviceDescriptionKey("NSScreenNumber"): GridDragDisplays.left]
    }

    override var localizedName: String {
        "Grid Drag Left"
    }

    override var maximumFramesPerSecond: Int {
        60
    }
}

private final class GridDragRightScreen: NSScreen {
    override var frame: NSRect {
        NSRect(x: 1920, y: 0, width: 1920, height: 1080)
    }

    override var visibleFrame: NSRect {
        frame
    }

    override var deviceDescription: [NSDeviceDescriptionKey: Any] {
        [NSDeviceDescriptionKey("NSScreenNumber"): GridDragDisplays.right]
    }

    override var localizedName: String {
        "Grid Drag Right"
    }

    override var maximumFramesPerSecond: Int {
        60
    }
}

/// The real `HomePage` opened on the library over two displays side by side, in the Edit Desk window's chrome,
/// ordered in off screen so synthesized mouse and key events reach SwiftUI's gestures. Every row's cover is blue;
/// once `settleOnLibrary` returns the left display's cover is red and the right one's magenta.
@MainActor
private final class GridDragHost {
    struct Strip {
        let left: CGPoint
        let right: CGPoint
        /// The right display's cover, top to bottom through its middle.
        let rightSpan: (top: CGFloat, bottom: CGFloat)
    }

    let window: NSWindow
    let host: NSView
    let manager: ScreenManager
    let router: EditDeskRouter
    let toasts = EditDeskToastCenter()
    private let size: CGSize

    init(size: CGSize, count: Int = 6, useCollectionView: Bool = false, nativeCards: Bool = false) {
        self.size = size
        let state = ScreenManagerFixtureState()
        manager = ScreenManager(startupOptions: ScreenManagerStartupOptions(
            restoreSavedWallpapers: false, startAutomation: false,
            powerMonitor: FakePowerMonitor(), fullScreenDetector: FakeFullScreenDetector(),
            playableVideoLoader: FakePlayableVideoLoader(),
            displayRegistry: FakeDisplayRegistry(screens: [
                Screen(nsScreen: GridDragLeftScreen()), Screen(nsScreen: GridDragRightScreen()),
            ]),
            configurationStore: WallpaperConfigurationStore(persistence: state), userPauseState: state,
            featureCatalog: .unconfigured
        ))
        for screen in manager.screens {
            let color = screen.id == GridDragDisplays.left ? "red" : "magenta"
            var configuration = ScreenConfiguration(
                screenID: screen.id, wallpaper: .html(source: .inline("<body style='background:\(color)'>"), config: .default)
            )
            configuration.displayFingerprint = screen.displayFingerprint
            manager.configurationStore.save(configuration)
        }
        let blue = NSImage(
            cgImage: ProbeRenderer.solid(ProbeRenderer.thumbnailBlue, size: CGSize(width: 1600, height: 900)),
            size: NSSize(width: 1600, height: 900)
        )
        // The bookmark bytes resolve to nothing, so an apply stops at its source check and never reaches a display.
        let rows = (0 ..< count).map { index -> WallpaperBookmark in
            let id = UUID()
            return WallpaperBookmark(
                label: "Grid drag \(index)", content: .video(bookmarkData: Data([UInt8(index), 9, 9])), id: id,
                coverFileName: WallpaperCoverStore.shared.store(blue, for: id)
            )
        }
        var inputs = SavedLibraryModel.Inputs()
        inputs.bookmarks = { rows }
        router = EditDeskRouter(initialNavigation: nil, initialAddWallpaperRequest: nil, isWorkshopAvailable: { false })
        router.select(.library)
        let library = SavedLibraryModel(inputs: inputs)
        var page = HomePage(router: router, toasts: toasts, library: library)
        #if DEBUG
        page.usesCollectionView = useCollectionView
        page.usesNativeCards = nativeCards
        #endif
        let hosting = NSHostingView(rootView: page.environment(manager).environment(\._accessibilityReduceTransparency, true))
        hosting.sizingOptions = []
        window = ParkedTestWindow(
            contentRect: CGRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        let toolbar = NSToolbar(identifier: "GridDragToolbar")
        toolbar.showsBaselineSeparator = false
        window.toolbar = toolbar
        window.toolbarStyle = .unified
        window.appearance = NSAppearance(named: .darkAqua)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.setContentSize(size)
        window.parkOffScreen()
        // Without it a synthesized key press reaches no key-equivalent handler, and the page's Escape stays silent.
        window.makeKey()
        host = hosting
    }

    func close() {
        window.orderOut(nil)
        window.contentView = nil
        window.close()
        manager.tearDownForTermination()
    }

    private static func views(_ root: NSView) -> [NSView] {
        [root] + root.subviews.flatMap { views($0) }
    }

    var stage: EditDeskStageView? {
        Self.views(host).lazy.compactMap { $0 as? EditDeskStageView }.first
    }

    /// The library grid's scroll view: the only one as wide as the window.
    var grid: NSScrollView? {
        Self.views(host).lazy.compactMap { $0 as? NSScrollView }
            .first { $0.window != nil && $0.convert($0.bounds, to: nil).width > window.frame.width * 0.9 }
    }

    /// Polls until `condition` holds or `seconds` pass; returns whether it held.
    @discardableResult
    func settle(seconds: Double = 2, until condition: () -> Bool = { false }) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline, !condition() {
            host.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    /// Landed on the library with the grid mounted, and the displays' covers painted.
    func settleOnLibrary() async throws {
        await settle(seconds: 3) { stage?.model.progress == 2 && stage?.model.snappedIndex == 2 && grid != nil }
        await settle(seconds: 0.8)
        let model = try #require(stage?.model)
        let landed = model.snappedIndex == 2
        try #require(landed, "the page never landed on the library")
        let mounted = grid != nil
        try #require(mounted, "the library grid never mounted")
        for (id, color) in [(GridDragDisplays.left, ProbeRenderer.previewRed), (GridDragDisplays.right, ProbeRenderer.heroMagenta)] {
            let found = model.displays.firstIndex { $0.id == id }
            let index = try #require(found, "the stage has no display \(id)")
            model.displays[index].cover = ProbeRenderer.solid(color, size: CGSize(width: 192, height: 108))
        }
    }

    func tileCenter(_ index: Int) throws -> CGPoint {
        let frame = try tileFrame(index)
        return CGPoint(x: frame.midX, y: frame.midY)
    }

    /// Above the tile's bottom gradient and title, where it shows its cover alone.
    func tileSample(_ index: Int) throws -> CGPoint {
        let frame = try tileFrame(index)
        return CGPoint(x: frame.midX, y: frame.minY + frame.height * 0.3)
    }

    func tileFrame(_ index: Int) throws -> CGRect {
        let model = try #require(stage?.model)
        return StageGeometry.gridFrame(index: index, windowWidth: size.width, size: model.gridTileSize)
    }

    /// The SwiftUI layers alone: the stage's own layers are hidden for the capture. `band`, top-left origin,
    /// limits it to those rows; the image then starts at the band's top. `view` draws it; nil = the host.
    func render(band: CGRect? = nil, from view: NSView? = nil) throws -> ProbeImage {
        let stageView = stage
        // Hiding the focused stage hands the keyboard to the next key view, the library's search field.
        let responder = window.firstResponder
        stageView?.isHidden = true
        defer {
            stageView?.isHidden = false
            window.makeFirstResponder(responder)
        }
        host.layoutSubtreeIfNeeded()
        let source = view ?? host
        let area = source.convert(band.map {
            host.convert(CGRect(x: $0.minX, y: size.height - $0.maxY, width: $0.width, height: $0.height), from: nil)
        } ?? host.bounds, from: host)
        let rep = source.bitmapImageRepForCachingDisplay(in: area)
        let bitmap = try #require(rep)
        source.cacheDisplay(in: area, to: bitmap)
        let image = bitmap.cgImage
        return try ProbeImage(cgImage: #require(image), viewWidth: host.bounds.width)
    }

    /// The tiles as the grid draws them, over the host's whole bounds.
    func renderGrid() throws -> ProbeImage {
        // Drawn from the host, the tiles come out blank while the nav pill's glass selection capsule is in the window.
        let grid = try #require(grid, "the library grid is not mounted")
        return try render(from: grid)
    }

    /// Where the drop panel lays each display out in this window, top-left origin.
    var panelDisplays: [CGDirectDisplayID: CGRect] {
        FloatLayerGeometry.layout(
            window: size, frames: Dictionary(uniqueKeysWithValues: manager.screens.map { ($0.id, $0.frame) })
        ).displays
    }

    /// The row through the displays' middle; the two sit side by side, so it crosses both.
    var displayRow: CGFloat {
        panelDisplays[GridDragDisplays.right]?.midY ?? 0
    }

    /// Display-wide runs of each display's cover along the row through the panel's displays.
    func stripRuns() throws -> (red: [ProbeRun], magenta: [ProbeRun]) {
        // A thin band alone: polling whole-window captures holds the main thread long enough to starve
        // the panel's fade, so it neither arrives nor leaves within a poll's deadline.
        let top = displayRow - 2
        let image = try render(band: CGRect(x: 0, y: top, width: size.width, height: 4))
        let row = displayRow - top
        return (
            image.runs(inRow: row) { $0.isRed }.filter { $0.width >= 40 },
            image.runs(inRow: row) { $0.isMagenta }.filter { $0.width >= 40 }
        )
    }

    /// The panel once it has faded in: one display per cover. nil when it never shows.
    func strip() async throws -> Strip? {
        await settle(seconds: 0.5)
        var found: (red: [ProbeRun], magenta: [ProbeRun])?
        await settle(seconds: 2) {
            found = try? stripRuns()
            return found?.red.count == 1 && found?.magenta.count == 1
        }
        guard let found, let left = found.red.first, let right = found.magenta.first,
              found.red.count == 1, found.magenta.count == 1 else { return nil }
        let rightX = right.x + right.width / 2
        let column = try render().verticalSpan(inColumn: rightX) { $0.isMagenta }
        let span = try #require(column)
        return Strip(
            left: CGPoint(x: left.x + left.width / 2, y: displayRow),
            right: CGPoint(x: rightX, y: displayRow),
            rightSpan: span
        )
    }

    /// An apply reached `id`: the rows' bookmarks resolve to nothing, so each apply ends in that display's failure toast.
    func applied(to id: CGDirectDisplayID) -> Bool {
        toasts.toasts.contains { $0.style == .failure && $0.screenID == id }
    }

    /// The stage stays locked while the detail is open.
    var detailOpen: Bool {
        stage?.model.interactionBlocked == true
    }

    var leavingLibrary: Bool {
        stage?.model.leavingLibrary == true
    }

    /// The right display's cover sits on the panel's display row.
    var stripShows: Bool {
        (try? stripRuns().magenta.isEmpty) == false
    }

    func click(_ point: CGPoint) async {
        await press(point)
        await release(point)
    }

    #if DEBUG
    func openNextNativeCard(in collection: NSCollectionView) throws {
        let first = try #require(collection.item(at: IndexPath(item: 0, section: 0))?.view)
        let second = try #require(collection.item(at: IndexPath(item: 1, section: 0))?.view)
        let mouse = try #require(NSEvent.mouseEvent(
            with: .rightMouseDown, location: first.convert(CGPoint(x: 12, y: 12), to: nil), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1
        ))
        let menu = try #require(first.menu(for: mouse))
        let bookmark = menu.items.contains { $0.isEnabled && $0.title == String(localized: "Add Bookmark", bundle: .appLanguage) }
        #expect(bookmark)
        let actions = second.accessibilityCustomActions()?.map(\.name)
        #expect(actions == [String(localized: "Apply", bundle: .appLanguage)])
        let focused = window.makeFirstResponder(first)
        try #require(focused)
        func pressKey(_ code: UInt16, _ characters: String) throws {
            let key = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters,
                isARepeat: false, keyCode: code
            ))
            window.sendEvent(key)
        }
        try pressKey(124, "\u{F703}")
        let moved = window.firstResponder === second
        try #require(moved)
        try pressKey(36, "\r")
    }
    #endif

    var editingText: Bool {
        window.firstResponder is NSText
    }

    func press(_ point: CGPoint) async {
        await send(.leftMouseDown, point)
    }

    func drag(through points: [CGPoint]) async {
        for point in points {
            await send(.leftMouseDragged, point)
        }
    }

    func release(_ point: CGPoint) async {
        await send(.leftMouseUp, point)
    }

    /// Through `NSApp`, so local event monitors see it the way a real key press would reach them.
    func escape() {
        guard let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
            isARepeat: false, keyCode: 53
        ) else { return }
        NSApp.sendEvent(event)
    }

    /// `point` has a top-left origin; window coordinates start bottom-left.
    private func send(_ type: NSEvent.EventType, _ point: CGPoint) async {
        guard let event = NSEvent.mouseEvent(
            with: type, location: NSPoint(x: point.x, y: size.height - point.y), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1
        ) else {
            Issue.record("could not build a \(type) event")
            return
        }
        window.sendEvent(event)
        try? await Task.sleep(for: .milliseconds(20))
    }
}

private enum TileSample {
    static func color(_ image: ProbeImage, _ point: CGPoint) -> ProbeColor {
        image.rgb(px: Int((point.x * image.scale).rounded(.down)), Int((point.y * image.scale).rounded(.down)))
    }

    static func isBlue(_ image: ProbeImage, _ point: CGPoint) -> Bool {
        color(image, point).isBlue
    }
}

private extension CGPoint {
    func moved(_ dx: CGFloat, _ dy: CGFloat) -> CGPoint {
        CGPoint(x: x + dx, y: y + dy)
    }
}

/// A library grid tile dragged onto the drop panel of displays the detail modal uses. Results are bound before
/// `#expect`: a failing expectation reflects every value in its expression, and reflecting the host's AppKit views traps.
@Suite("Library grid drag in a window", .serialized)
@MainActor
struct LibraryGridDragWindowTests {
    private static let size = CGSize(width: 1280, height: 820)
    private static let midWindow = CGPoint(x: 640, y: 420)

    #if DEBUG
    @Test("The native card or its classic scrollbar fallback shows a poster and opens the detail after scrolling")
    func nativeCardAfterReuse() async throws {
        let host = GridDragHost(size: Self.size, count: 40, nativeCards: true)
        defer { host.close() }
        try await host.settleOnLibrary()
        let scroll = try #require(host.grid)
        let clip = scroll.contentView
        let top = clip.bounds.origin
        for origin in [top.moved(0, 800), top] {
            clip.scroll(to: origin)
            scroll.reflectScrolledClipView(clip)
            await host.settle(seconds: 0.15)
        }
        let collection = scroll.documentView as? NSCollectionView
        let native = collection?.item(at: IndexPath(item: 0, section: 0)) is LibraryNativeCard
        try #require(native == (NSScroller.preferredScrollerStyle == .overlay))
        let sample = try host.tileSample(0)
        let painted = await host.settle { (try? TileSample.isBlue(host.renderGrid(), sample)) == true }
        #expect(painted)
        if native, let collection {
            try host.openNextNativeCard(in: collection)
        } else {
            try await host.click(host.tileCenter(0))
        }
        let opened = await host.settle { host.detailOpen }
        #expect(opened)
    }
    #endif

    @Test("The grid yields to the shelf only at the top and reports the distance its cards travelled", arguments: [false, true])
    func gridHandoffDuringScrolling(native: Bool) async throws {
        let host = GridDragHost(size: Self.size, count: 28, useCollectionView: native)
        defer { host.close() }
        try await host.settleOnLibrary()
        let stage = try #require(host.stage?.model)
        let scroll = try #require(host.grid)
        #if DEBUG
        let isCollection = scroll.documentView is NSCollectionView
        #expect(isCollection == (native && NSScroller.preferredScrollerStyle == .overlay))
        #endif
        let clip = scroll.contentView
        let top = clip.bounds.origin
        let startsAtTop = stage.gridAtTop
        try #require(startsAtTop)
        clip.scroll(to: top.moved(0, 160))
        scroll.reflectScrolledClipView(clip)
        let moved = await host.settle { !stage.gridAtTop && abs(stage.gridScrollOffset - 160) < 0.6 }
        let offset = stage.gridScrollOffset
        #expect(moved, "Expected 160 pt of travel, got \(offset) pt from \(top.y) to \(clip.bounds.minY)")
        clip.scroll(to: top)
        scroll.reflectScrolledClipView(clip)
        let returned = await host.settle { stage.gridAtTop && stage.gridScrollOffset <= 0.5 }
        #expect(returned)
    }

    @Test("A grid tile dragged onto a display in the drop panel previews and applies there; a click still opens the detail", .timeLimit(.minutes(1)), arguments: [false, true])
    func tileDropAppliesToThatDisplay(native: Bool) async throws {
        let host = GridDragHost(size: Self.size, nativeCards: native)
        defer { host.close() }
        try await host.settleOnLibrary()
        let before = try host.stripRuns()
        #expect(before.red.isEmpty && before.magenta.isEmpty, "control: a cover colour already sits where the panel puts the displays")
        NSCursor.crosshair.push()
        defer { NSCursor.pop() }
        let tile = try host.tileCenter(0)
        await host.press(tile)
        await host.drag(through: [tile.moved(3, 0), tile.moved(20, -10), Self.midWindow])
        let found = try await host.strip()
        let strip = try #require(found, "a tile drag never brought the drop panel in")
        let tookCursor = NSCursor.current == NSCursor.closedHand
        #expect(tookCursor, "the drag never took the cursor")
        let dragging = try host.renderGrid()
        let draggedTileDimmed = try !TileSample.isBlue(dragging, host.tileSample(0))
        let otherTileBlue = try TileSample.isBlue(dragging, host.tileSample(1))
        #expect(draggedTileDimmed, "the dragged tile did not dim under the ghost")
        #expect(otherTileBlue, "control: a tile nobody drags is not blue in the render")
        // The displays keep their real arrangement: side by side, left first, each as tall as the layout puts it.
        let layout = host.panelDisplays
        let expected = try #require(layout[GridDragDisplays.right])
        #expect(strip.left.x < strip.right.x, "the left display was not drawn left of the right one")
        #expect(abs(strip.rightSpan.top - expected.minY) <= 3, Comment(rawValue: "display top \(strip.rightSpan.top), expected \(expected.minY)"))
        let height = strip.rightSpan.bottom - strip.rightSpan.top
        #expect(abs(height - expected.height) <= 3, Comment(rawValue: "display height \(height), expected \(expected.height)"))
        // The display's top-left corner: clear of the ghost both mid-window and over the display's middle.
        let previewSample = CGPoint(x: expected.minX + 20, y: expected.minY + 20)
        let coverBefore = try TileSample.color(host.render(), previewSample)
        await host.drag(through: [strip.right])
        let showsPreview = await host.settle { (try? TileSample.isBlue(host.render(), previewSample)) == true }
        #expect(coverBefore.isMagenta, "control: the right display did not show its own cover before the drag reached it")
        #expect(showsPreview, "the display under the drag never showed the dragged wallpaper")
        await host.release(strip.right)
        let appliedRight = await host.settle { host.applied(to: GridDragDisplays.right) }
        #expect(appliedRight, "the drop on the right display applied nothing there")
        let appliedLeft = host.applied(to: GridDragDisplays.left)
        #expect(!appliedLeft, "the drop also applied to the display it missed")
        let openedDetail = host.detailOpen
        #expect(!openedDetail, "the drag also counted as a click and opened the detail")
        let stripGone = await host.settle { !host.stripShows }
        #expect(stripGone, "the panel stayed up after the drop")
        let poppedOnce = NSCursor.current == NSCursor.crosshair
        #expect(poppedOnce, "the drop did not pop the drag's cursor exactly once")

        try await host.click(host.tileCenter(1))
        let clickOpens = await host.settle { host.detailOpen }
        #expect(clickOpens, "a click on a tile no longer opens its detail")
    }

    @Test("Escape during a tile drag takes the drop panel away, applies nothing and keeps the library open", .timeLimit(.minutes(1)), arguments: [false, true])
    func escapeCancelsATileDrag(native: Bool) async throws {
        let host = GridDragHost(size: Self.size, nativeCards: native)
        defer { host.close() }
        try await host.settleOnLibrary()
        let tile = try host.tileCenter(0)
        await host.press(tile)
        await host.drag(through: [tile.moved(3, 0), tile.moved(20, -10), Self.midWindow])
        let found = try await host.strip()
        let strip = try #require(found, "a tile drag never brought the drop panel in")
        let locked = host.stage?.model.interactionBlocked == true
        #expect(locked, "the tile drag left the stage free to take the wheel")
        host.escape()
        let stripGone = await host.settle { !host.stripShows }
        #expect(stripGone, "Escape left the panel up")
        let leftLibrary = host.leavingLibrary
        #expect(!leftLibrary, "Escape during a drag reached the page and left the library")
        await host.drag(through: [strip.right])
        await host.release(strip.right)
        await host.settle(seconds: 0.6)
        let applied = host.applied(to: GridDragDisplays.right)
        #expect(!applied, "the cancelled drag still applied")
        let stripBack = host.stripShows
        #expect(!stripBack, "the rest of the cancelled gesture brought the panel back")

        host.escape()
        let escapeReachesPage = await host.settle { host.leavingLibrary }
        #expect(escapeReachesPage, "control: with no drag running, Escape never reached the page, so this harness proves nothing")
    }
}
#endif
