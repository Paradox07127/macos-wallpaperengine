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

    private static let onCanvas = CGPoint(x: 640, y: 300)

    private static func openLibrary(_ fixture: DragWindowFixture) async {
        await fixture.click(addButton)
        try? await Task.sleep(for: .milliseconds(400))
    }

    @Test("A preview dragged out of the library lands on the canvas under the release point")
    func dropOnCanvas() async throws {
        let fixture = DragWindowFixture(size: Self.size)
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
        let fixture = DragWindowFixture(size: Self.size)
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

    @Test("Escape closes the open library without reaching the page's Escape")
    func escapeClosesLibrary() async {
        let fixture = DragWindowFixture(size: Self.size)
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
    func escapeCancelsDrag() async {
        let fixture = DragWindowFixture(size: Self.size)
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
    func sessionSwapEndsDrag() async {
        let fixture = DragWindowFixture(size: Self.size)
        defer { fixture.close() }
        let other = OverlayEditorSession(defaults: UserDefaults(suiteName: "OverlayAddDragWindowTests") ?? .standard)
        other.transition(to: fixture.otherStore.identity, store: fixture.otherStore, editing: true)
        // Detach and swap in one step, as `request` then a synchronous `onShow` would: both sessions now carry the same
        // generation, so only the session's identity tells the workspace anything changed.
        await Self.dragThenEndSession(fixture) {
            fixture.session.detach()
            fixture.session = other
        }
        other.detach()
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
    let store = DragWindowStore()
    let otherStore = DragWindowStore(identity: OverlayEditorIdentity(displayID: 0xAD0D_0002, fingerprint: "add-drag-window-2"))
    var session: OverlayEditorSession
    let dragController = OverlayAddDragController()
    let window: NSWindow
    @ObservationIgnored var closes = 0
    private let size: CGSize

    init(size: CGSize) {
        self.size = size
        manager = ScreenManager(startupOptions: ScreenManagerStartupOptions(
            restoreSavedWallpapers: false, startAutomation: false,
            powerMonitor: FakePowerMonitor(), fullScreenDetector: FakeFullScreenDetector(),
            playableVideoLoader: FakePlayableVideoLoader(), displayRegistry: FakeDisplayRegistry(screens: [screen]),
            featureCatalog: FeatureCatalog(capabilities: .lite), originReconciler: PreservingOriginReconciler()
        ))
        let session = OverlayEditorSession(defaults: UserDefaults(suiteName: "OverlayAddDragWindowTests") ?? .standard)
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
                layersVisible: .constant(false), inspectorVisible: .constant(false),
                inspectorWidth: .constant(372), liveInspectorWidth: .constant(nil),
                recapture: {}, swipe: { _ in }, switchEdge: .trailing, dragController: fixture.dragController
            )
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
    let identity: OverlayEditorIdentity
    var snapshot: OverlayEditorSnapshot

    init(identity: OverlayEditorIdentity = OverlayEditorIdentity(displayID: 0xAD0D_0001, fingerprint: "add-drag-window")) {
        self.identity = identity
        let configuration = ScreenConfiguration(
            screenID: identity.displayID, wallpaper: .html(source: .inline("Test"), config: .default)
        )
        snapshot = OverlayEditorSnapshot(
            overlay: MonitorOverlayConfiguration(
                enabled: true,
                board: MonitorBoardConfiguration(widgets: [MonitorWidgetPlacement(kind: .cpu, size: .small, x: 0.02, y: 0.7)])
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
