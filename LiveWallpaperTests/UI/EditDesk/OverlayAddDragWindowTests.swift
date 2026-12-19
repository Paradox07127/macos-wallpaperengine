import AppKit
@testable import LiveWallpaper
import LiveWallpaperCore
import SwiftUI
import Testing

@Suite("Overlay library drag in a window", .serialized)
@MainActor
struct OverlayAddDragWindowTests {
    private static let size = CGSize(width: 1280, height: 764)
    private static let addButton = CGPoint(
        x: size.width / 2, y: size.height - AddOverlayDrawer.rim - OverlayWorkspaceLayout.drawerCollapsedHeight / 2
    )
    private static let firstPreviewOrigin = CGPoint(
        x: OverlayGeometry.canvasInset + OverlayWidgetLibrary.listWidth + OverlayWidgetLibrary.inset,
        y: OverlayWorkspaceLayout.topBarHeight + OverlayWidgetLibrary.gripRow + OverlayWidgetLibrary.inset
            + OverlayWidgetLibrary.titleHeight + OverlayWidgetLibrary.titleGap
    )
    private static let overviewMedium: CGPoint = {
        let preview = OverlayLibraryPreview.frameSize(.widget(.systemOverview), .medium)
        return CGPoint(x: firstPreviewOrigin.x + preview.width / 2, y: firstPreviewOrigin.y + preview.height / 2)
    }()

    private static let overviewLarge: CGPoint = {
        let medium = OverlayLibraryPreview.frameSize(.widget(.systemOverview), .medium)
        let large = OverlayLibraryPreview.frameSize(.widget(.systemOverview), .large)
        return CGPoint(x: firstPreviewOrigin.x + medium.width + OverlayWidgetLibrary.previewGap + large.width / 2,
                       y: firstPreviewOrigin.y + large.height / 2)
    }()

    private static let searchField = CGPoint(
        x: OverlayGeometry.canvasInset + OverlayWidgetLibrary.listWidth / 2,
        y: OverlayWorkspaceLayout.topBarHeight + OverlayWidgetLibrary.gripRow + OverlayWidgetLibrary.inset
            + DesignTokens.LibraryFilterBar.controlHeight / 2
    )

    private static let onCanvas = CGPoint(x: 640, y: 300)

    private static func openLibrary(_ fixture: DragWindowFixture) async {
        await fixture.click(addButton)
        try? await Task.sleep(for: .milliseconds(400))
    }

    @Test("A preview dragged out of the library lands on the canvas under the release point")
    func dropOnCanvas() async throws {
        let fixture = try DragWindowFixture(size: Self.size)
        defer { fixture.close() }
        let before = fixture.session.interaction.placements.count
        await Self.openLibrary(fixture)
        await fixture.press(Self.overviewMedium)
        await fixture.drag(through: [
            CGPoint(x: Self.overviewMedium.x + 20, y: Self.overviewMedium.y + 20), CGPoint(x: 500, y: 450), Self.onCanvas,
        ])
        #expect(await fixture.settle { fixture.session.addDrop != nil }, "the drag never reached the session")
        await fixture.release(Self.onCanvas)
        #expect(await fixture.settle { fixture.session.interaction.placements.count == before + 1 }, "the drop added nothing")
        let added = try #require(fixture.session.interaction.placements.last)
        #expect(added.kind == .systemOverview)
        #expect(added.size == .medium)
        let box = OverlayGeometry.aspectFit(
            logicalSize: fixture.session.logicalSize,
            in: CGRect(x: 0, y: OverlayWorkspaceLayout.topBarHeight, width: Self.size.width,
                       height: Self.size.height - AddOverlayDrawer.height - OverlayWorkspaceLayout.topBarHeight)
                .insetBy(dx: OverlayGeometry.canvasInset, dy: OverlayGeometry.canvasInset)
        )
        let scale = box.width / fixture.session.logicalSize.width
        let pointer = CGPoint(x: (Self.onCanvas.x - box.minX) / scale, y: (Self.onCanvas.y - box.minY) / scale)
        let origin = fixture.session.interaction.pixelOrigin(for: added)
        let footprint = fixture.session.interaction.footprint(for: added)
        let reach = LayoutEngine.snapThreshold / scale
        #expect(abs(origin.x + footprint.width / 2 - pointer.x) <= reach, "centre x \(origin.x + footprint.width / 2) vs pointer \(pointer.x)")
        #expect(abs(origin.y + footprint.height / 2 - pointer.y) <= reach, "centre y \(origin.y + footprint.height / 2) vs pointer \(pointer.y)")
    }

    @Test("Clicking a preview adds that size and closes the library")
    func clickAddsAtThatSize() async throws {
        let fixture = try DragWindowFixture(size: Self.size)
        defer { fixture.close() }
        let before = fixture.session.interaction.placements.count
        await Self.openLibrary(fixture)
        await fixture.click(Self.overviewLarge)
        #expect(await fixture.settle { fixture.session.interaction.placements.count == before + 1 }, "the click added nothing")
        let added = try #require(fixture.session.interaction.placements.last)
        #expect(added.kind == .systemOverview)
        #expect(added.size == .large)
        try? await Task.sleep(for: .milliseconds(400))
        await fixture.click(Self.overviewLarge)
        await fixture.settle { false }
        #expect(fixture.session.interaction.placements.count == before + 1, "the library stayed open after the add")
    }

    @Test("A small preview fills the board's last small gap even though the kind's default size would not fit")
    func smallPreviewFillsLastSmallGap() async throws {
        let pitch = MonitorBoardMetrics.cellPitch
        let cells = (0 ..< 6).flatMap { row in (0 ..< 9).map { column in (row, column) } }.dropLast()
        let widgets = cells.map { row, column in
            MonitorWidgetPlacement(kind: .cpu, size: .small, x: Double(column) * pitch / 1728, y: Double(row) * pitch / 1117)
        }
        let fixture = try DragWindowFixture(size: Self.size, widgets: widgets)
        defer { fixture.close() }
        let before = fixture.session.interaction.placements.count
        await Self.openLibrary(fixture)
        await fixture.click(Self.searchField)
        await fixture.type(AddOverlayTileFace.name(.widget(.weather)))
        let small = OverlayLibraryPreview.frameSize(.widget(.weather), .small)
        await fixture.click(CGPoint(x: Self.firstPreviewOrigin.x + small.width / 2, y: Self.firstPreviewOrigin.y + small.height / 2))
        #expect(await fixture.settle { fixture.session.interaction.placements.count == before + 1 },
                "the small Weather was refused although a small gap is free")
        let added = try #require(fixture.session.interaction.placements.last)
        #expect(added.kind == .weather)
        #expect(added.size == .small)
    }

    @Test("Dragging a large preview over the canvas previews the landing at the large footprint")
    func largeDragPreviewsLargeFootprint() async throws {
        let fixture = try DragWindowFixture(size: Self.size)
        defer { fixture.close() }
        await Self.openLibrary(fixture)
        await fixture.press(Self.overviewLarge)
        await fixture.drag(through: [
            CGPoint(x: Self.overviewLarge.x + 20, y: Self.overviewLarge.y + 20), CGPoint(x: 500, y: 450), Self.onCanvas,
        ])
        #expect(await fixture.settle { fixture.session.addDrop != nil }, "the drag never reached the session")
        guard case let .widget(_, _, landing, _, _)? = fixture.session.addDrop else {
            Issue.record("the drop over open canvas was \(String(describing: fixture.session.addDrop)), not a landing")
            return
        }
        #expect(landing.size == fixture.session.interaction.geometry.pixelSize(for: .systemOverview, size: .large))
        await fixture.release(Self.onCanvas)
        #expect(await fixture.settle { fixture.session.interaction.placements.last?.size == .large }, "the drop did not land large")
    }

    @Test("Escape closes the open library without reaching the page's Escape")
    func escapeClosesLibrary() async throws {
        let fixture = try DragWindowFixture(size: Self.size)
        defer { fixture.close() }
        let before = fixture.session.interaction.placements.count
        await Self.openLibrary(fixture)
        fixture.escape()
        #expect(fixture.closes == 0, "Escape closed the page while the library was open")
        try? await Task.sleep(for: .milliseconds(400))
        await fixture.click(Self.overviewMedium)
        await fixture.settle { false }
        #expect(fixture.session.interaction.placements.count == before, "the library stayed open after Escape")
        fixture.escape()
        #expect(await fixture.settle { fixture.closes == 1 }, "the library's Escape monitor outlived the library")
    }

    @Test("Escape during a drag cancels the drag and does not reach the page's Escape")
    func escapeCancelsDrag() async throws {
        let fixture = try DragWindowFixture(size: Self.size)
        defer { fixture.close() }
        fixture.escape()
        #expect(await fixture.settle { fixture.closes == 1 }, "the page's Escape never fired, so this harness proves nothing")
        let before = fixture.session.interaction.placements.count
        await Self.openLibrary(fixture)
        await fixture.press(Self.overviewMedium)
        await fixture.drag(through: [CGPoint(x: Self.overviewMedium.x + 20, y: Self.overviewMedium.y + 20), Self.onCanvas])
        #expect(await fixture.settle { fixture.session.addDrop != nil }, "the drag never reached the session")
        fixture.escape()
        #expect(fixture.closes == 1, "Escape closed the page while a tile was being dragged")
        #expect(fixture.session.addDrop == nil, "Escape left the drag running")
        let later = CGPoint(x: Self.onCanvas.x + 10, y: Self.onCanvas.y + 10)
        await fixture.drag(through: [later])
        await fixture.release(later)
        #expect(fixture.session.interaction.placements.count == before, "the cancelled drag still dropped a widget")
    }

    @Test("Handing the workspace another display's session mid-drag ends the drag the same way")
    func sessionSwapEndsDrag() async throws {
        let fixture = try DragWindowFixture(size: Self.size)
        defer { fixture.close() }
        let suite = try TestScratch.defaultsSuite(prefix: "OverlayAddDragWindowTests.other")
        defer { suite.discard() }
        let other = OverlayEditorSession(defaults: suite.defaults)
        other.transition(to: fixture.otherStore.identity, store: fixture.otherStore, editing: true)
        // Detach and swap in one step, as `request` then a synchronous `onShow` would: both sessions now carry the same
        // generation, so only the session's identity tells the workspace anything changed.
        await Self.dragThenEndSession(fixture) {
            fixture.session.detach()
            fixture.session = other
        }
        other.detach()
    }

    @Test("Arrow keys still nudge the selected widget after its row in the Layers list is clicked")
    func arrowsNudgeAfterLayerRowClick() async throws {
        let fixture = try DragWindowFixture(size: Self.size, layersVisible: true)
        defer { fixture.close() }
        let placement = try #require(fixture.session.interaction.placements.first)
        let id = placement.id
        fixture.session.select(.widget(id))
        try? await Task.sleep(for: .milliseconds(400))
        await fixture.pressUpArrow()
        #expect(await fixture.settle { (fixture.session.interaction.placements.first?.y ?? placement.y) < placement.y },
                "the canvas never nudged the widget, so this harness proves nothing")
        let widgetRow = CGPoint(
            x: OverlayGeometry.canvasInset + 60,
            y: OverlayGeometry.canvasInset + OverlayWorkspaceLayout.panelTitleHeight + 7 + OverlayWorkspaceLayout.rowHeight * 1.5
        )
        await fixture.click(widgetRow)
        #expect(await fixture.settle { fixture.session.inspectorRequest > 0 }, "the click missed the widget's row")
        let clicked = try #require(fixture.session.interaction.placements.first?.y)
        await fixture.pressUpArrow()
        #expect(await fixture.settle { (fixture.session.interaction.placements.first?.y ?? clicked) < clicked },
                "after the row click the arrow no longer nudged the widget")
        #expect(fixture.session.selection == .widget(id), "the arrow moved the list's selection instead of the widget")
    }

    private static func swipeView(_ view: NSView) -> DetailSwipeNavigator.SwipeView? {
        view as? DetailSwipeNavigator.SwipeView ?? view.subviews.lazy.compactMap(swipeView).first
    }

    @Test("A scroll that begins on the expanded Layers list never swipes; one on the canvas beside it does")
    func swipeSkipsTheLayersList() async throws {
        let fixture = try DragWindowFixture(size: Self.size, layersVisible: true)
        defer { fixture.close() }
        let host = try #require(fixture.window.contentView)
        let listRow = CGPoint(
            x: OverlayGeometry.canvasInset + 60,
            y: OverlayGeometry.canvasInset + OverlayWorkspaceLayout.panelTitleHeight + 7 + OverlayWorkspaceLayout.rowHeight * 2.5
        )
        #expect(listRow.y > OverlayWorkspaceLayout.topBarHeight, "the probed row sits in the top strip, off the canvas")
        await fixture.settle { Self.swipeView(host).map { !$0.startsSwipe(at: host.convert(listRow, to: nil)) } ?? false }
        let navigator = try #require(Self.swipeView(host), "the canvas mounted no swipe navigator")
        #expect(!navigator.startsSwipe(at: host.convert(listRow, to: nil)), "a scroll over the Layers list at \(listRow) counted as a swipe")
        #expect(navigator.startsSwipe(at: host.convert(Self.onCanvas, to: nil)), "a scroll over the canvas no longer swipes")
    }

    @Test("Covering the workspace, as automation, an information overlay or a modal does, turns its swipes off")
    func coveredWorkspaceNeverSwipes() async throws {
        let fixture = try DragWindowFixture(size: Self.size)
        defer { fixture.close() }
        let host = try #require(fixture.window.contentView)
        #expect(await fixture.settle { Self.swipeView(host)?.enabled == true }, "the open canvas does not swipe, so this harness proves nothing")
        fixture.covered = true
        #expect(await fixture.settle { Self.swipeView(host)?.enabled == false }, "an upward swipe under a cover still opens the widget library")
    }

    /// Starts a tile drag onto the canvas, runs `end`, then checks the drag let go of everything it held.
    private static func dragThenEndSession(_ fixture: DragWindowFixture, _ end: () -> Void) async {
        NSCursor.crosshair.push()
        defer { NSCursor.pop() }
        await openLibrary(fixture)
        await fixture.press(overviewMedium)
        await fixture.drag(through: [CGPoint(x: overviewMedium.x + 20, y: overviewMedium.y + 20), onCanvas])
        #expect(await fixture.settle { fixture.dragController.ghost != nil }, "the drag never started")
        #expect(NSCursor.current == NSCursor.closedHand, "the drag never took the cursor")
        end()
        await fixture.settle { fixture.dragController.ghost == nil }
        #expect(fixture.dragController.ghost == nil, "the ghost outlived its session")
        #expect(NSCursor.current == NSCursor.crosshair, "the drag's cursor was not popped exactly once")
        fixture.escape()
        #expect(await fixture.settle { fixture.closes == 1 }, "the drag's Escape monitor was still installed")
        let placements = fixture.session.interaction.placements.count
        await fixture.release(onCanvas)
        #expect(fixture.session.interaction.placements.count == placements, "the ended drag still dropped a widget")
        #expect(NSCursor.current == NSCursor.crosshair, "the release popped the cursor a second time")
    }
}

/// Observable so a test can hand the workspace another display's session, the way the detail host's `onShow` does.
@MainActor
@Observable
private final class DragWindowFixture {
    let screen = Screen(nsScreen: DragWindowTestScreen())
    let manager: ScreenManager
    let store: DragWindowStore
    let otherStore = DragWindowStore(identity: OverlayEditorIdentity(displayID: 0xAD0D_0002, fingerprint: "add-drag-window-2"))
    var session: OverlayEditorSession
    let dragController = OverlayAddDragController()
    let window: NSWindow
    @ObservationIgnored var closes = 0
    var covered = false
    let layersVisible: Bool
    private let size: CGSize
    private let suite: TestScratch.DefaultsSuite

    init(size: CGSize, widgets: [MonitorWidgetPlacement] = DragWindowStore.defaultWidgets, layersVisible: Bool = false,
         function: String = #function) throws {
        suite = try TestScratch.defaultsSuite(prefix: "OverlayAddDragWindowTests", function: function)
        self.size = size
        self.layersVisible = layersVisible
        store = DragWindowStore(widgets: widgets)
        manager = ScreenManager(startupOptions: ScreenManagerStartupOptions(
            restoreSavedWallpapers: false, startAutomation: false,
            powerMonitor: FakePowerMonitor(), fullScreenDetector: FakeFullScreenDetector(),
            playableVideoLoader: FakePlayableVideoLoader(), displayRegistry: FakeDisplayRegistry(screens: [screen]),
            featureCatalog: FeatureCatalog(capabilities: .lite), originReconciler: PreservingOriginReconciler()
        ))
        let session = OverlayEditorSession(defaults: suite.defaults)
        session.transition(to: store.identity, store: store, editing: true)
        self.session = session
        window = ParkedTestWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: DragWindowHost(fixture: self))
        host.frame = CGRect(origin: .zero, size: size)
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -30000, y: -30000))
        window.orderBack(nil)
        // Without it a synthesized key press reaches no key-equivalent handler, and the Escape control group stays silent.
        window.makeKey()
        host.layoutSubtreeIfNeeded()
    }

    func close() {
        session.detach()
        window.orderOut(nil)
        window.contentView = nil
        window.close()
        manager.tearDownForTermination()
        suite.discard()
    }

    /// Polls for up to two seconds; a condition that stays false just waits it out.
    @discardableResult
    func settle(_ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + (condition() ? .zero : .seconds(2))
        for _ in 0 ..< 5 {
            try? await Task.sleep(for: .milliseconds(10))
        }
        while !condition(), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    func type(_ text: String) async {
        guard let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text,
            isARepeat: false, keyCode: 0
        ) else { return }
        window.sendEvent(event)
        try? await Task.sleep(for: .milliseconds(20))
    }

    func pressUpArrow() async {
        let characters = String(Character(UnicodeScalar(UInt16(NSUpArrowFunctionKey))!))
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: [.numericPad, .function],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: 126
            ) else { return }
            window.sendEvent(event)
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    func click(_ point: CGPoint) async {
        await press(point)
        await release(point)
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

/// The detail page's Escape, next to the workspace the way `DisplayDetailHost` mounts it.
private struct DragWindowHost: View {
    let fixture: DragWindowFixture

    var body: some View {
        ZStack {
            OverlayWorkspace(
                session: fixture.session, cover: nil, screen: fixture.screen,
                size: CGSize(width: 1280, height: 764),
                layersVisible: .constant(fixture.layersVisible),
                recapture: {}, swipe: { _ in }, switchEdge: .trailing, dragController: fixture.dragController
            )
            .disabled(fixture.covered)
            Button { fixture.closes += 1 } label: { EmptyView() }
                .keyboardShortcut(.cancelAction)
                .opacity(0)
                .frame(width: 0, height: 0)
        }
        .environment(fixture.manager)
        .frame(width: 1280, height: 764)
    }
}

@MainActor
private final class DragWindowStore: OverlayEditorStore {
    static let defaultWidgets = [MonitorWidgetPlacement(kind: .cpu, size: .small, x: 0.02, y: 0.7)]
    let identity: OverlayEditorIdentity
    var snapshot: OverlayEditorSnapshot

    init(identity: OverlayEditorIdentity = OverlayEditorIdentity(displayID: 0xAD0D_0001, fingerprint: "add-drag-window"),
         widgets: [MonitorWidgetPlacement] = defaultWidgets) {
        self.identity = identity
        let configuration = ScreenConfiguration(
            screenID: identity.displayID, wallpaper: .html(source: .inline("Test"), config: .default)
        )
        snapshot = OverlayEditorSnapshot(
            overlay: MonitorOverlayConfiguration(
                enabled: true,
                board: MonitorBoardConfiguration(widgets: widgets)
            ),
            configuration: configuration, logicalSize: CGSize(width: 1728, height: 1117), safeArea: .none,
            weather: WeatherOverlayConfiguration(particleEffect: .snow)
        )
    }

    var displays: [OverlayEditorIdentity] {
        [identity]
    }

    func read(_ identity: OverlayEditorIdentity) -> OverlayEditorSnapshot? {
        identity == self.identity ? snapshot : nil
    }

    func writeBoard(_ board: MonitorBoardConfiguration, for _: OverlayEditorIdentity) {
        snapshot.overlay.board = board
    }

    func writeOverlayEnabled(_ enabled: Bool, for _: OverlayEditorIdentity) {
        snapshot.overlay.enabled = enabled
    }

    func writeMusic(_ music: MusicOverlayConfiguration, for _: OverlayEditorIdentity) {
        snapshot.overlay.music = music
    }

    func writeClock(_ clock: ClockOverlayConfiguration, for _: OverlayEditorIdentity) {
        snapshot.overlay.clock = clock
    }

    func writeEffect(_ effect: ParticleEffect, for _: OverlayEditorIdentity) {
        snapshot.weather.particleEffect = effect
    }

    func copy(_: OverlayKind, from _: OverlayEditorIdentity) {}
}

private final class DragWindowTestScreen: NSScreen {
    override var frame: NSRect {
        NSRect(x: 0, y: 0, width: 1728, height: 1117)
    }

    override var visibleFrame: NSRect {
        frame
    }

    override var deviceDescription: [NSDeviceDescriptionKey: Any] {
        [NSDeviceDescriptionKey("NSScreenNumber"): UInt32(0xAD0D_0001)]
    }

    override var localizedName: String {
        "Add drag test"
    }

    /// `getScreenRefreshRate` falls back to this; AppKit traps when an `init()`-built screen is asked.
    override var maximumFramesPerSecond: Int {
        60
    }
}
