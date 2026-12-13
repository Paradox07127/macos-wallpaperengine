import AppKit
@testable import LiveWallpaper
import LiveWallpaperCore
import SwiftUI
import Testing

/// A hidden board widget: off the desktop and out of sampling, a dashed placeholder in the editor.
/// Renders and clicks run in windows parked off screen; the editor canvas draws the 1728×1117 board at half size.
@Suite("Overlay hidden widgets", .serialized)
@MainActor
struct OverlayHiddenWidgetTests {
    private static let shown = MonitorWidgetPlacement(kind: .cpu, size: .small, x: 0.1, y: 0.2)
    private static let hidden: MonitorWidgetPlacement = {
        var placement = MonitorWidgetPlacement(kind: .processes, size: .medium, x: 0.5, y: 0.2)
        placement.isHidden = true
        return placement
    }()

    @Test("A widget row's switch in the Layers panel hides the widget, the board saves it, and it shows it again")
    func layerSwitchTogglesHidden() async throws {
        let fixture = try LayersFixture(widgets: [Self.shown])
        defer { fixture.close() }
        let before = await fixture.switches()
        #expect(before.count == 3, "the panel shows \(before.count) switches, not one per row")
        try #require(before.count == 3)
        before[1].performClick(nil)
        #expect(await fixture.settle { fixture.session.interaction.placements.first?.isHidden == true }, "the switch did not hide the widget")
        fixture.session.flushPendingEdits()
        #expect(fixture.store.snapshot.overlay.board.widgets.first?.isHidden == true, "the hidden widget was not saved")
        let after = await fixture.switches()
        try #require(after.count == 3)
        after[1].performClick(nil)
        #expect(await fixture.settle { fixture.session.interaction.placements.first?.isHidden == false }, "the switch did not show the widget again")
    }

    // MARK: Sampling

    @Test("The overlay samples only for the widgets that are shown")
    func demandSkipsHiddenKinds() async {
        let runtime = Runtime()
        let controller = OverlayController(runtime: runtime)
        controller.apply(
            overlay: MonitorOverlayConfiguration(enabled: true, board: MonitorBoardConfiguration(widgets: [Self.shown, Self.hidden])),
            screenID: 731, screenFrame: NSRect(x: 0, y: 0, width: 800, height: 600)
        )
        await controller.waitUntilRuntimeSettled()
        let options = await runtime.debugActiveOptions
        #expect(options?.activeWidgetKinds == [.cpu], "a hidden widget's kind is still sampled")
        controller.teardownAll()
        await controller.waitUntilRuntimeSettled()
        await runtime.shutdown()
    }

    @MainActor
    private final class LayersFixture {
        let session: OverlayEditorSession
        let store: HiddenWidgetStore
        private let suite: String
        private let defaults: UserDefaults
        private let manager: ScreenManager
        private let window: NSWindow
        private let host: NSView

        init(widgets: [MonitorWidgetPlacement], function: String = #function) throws {
            suite = "OverlayHiddenWidgetTests.\(function)"
            defaults = try #require(UserDefaults(suiteName: suite))
            session = OverlayEditorSession(defaults: defaults)
            store = HiddenWidgetStore(board: MonitorBoardConfiguration(widgets: widgets), logicalSize: CGSize(width: 1728, height: 1117))
            session.transition(to: store.identity, store: store, editing: true)
            manager = ScreenManager(startupOptions: ScreenManagerStartupOptions(
                restoreSavedWallpapers: false, startAutomation: false,
                powerMonitor: FakePowerMonitor(), fullScreenDetector: FakeFullScreenDetector(),
                playableVideoLoader: FakePlayableVideoLoader(), displayRegistry: FakeDisplayRegistry(screens: []),
                featureCatalog: FeatureCatalog(capabilities: .pro), originReconciler: PreservingOriginReconciler()
            ))
            let rows = OverlayLayerList.rows(placements: session.interaction.placements, boardEnabled: true,
                                             clockEnabled: false, musicEnabled: false, effectEnabled: false, selection: nil)
            let size = CGSize(width: 220, height: CGFloat(rows.count) * OverlayWorkspaceLayout.rowHeight)
            let host = NSHostingView(rootView: LayerNavigator(session: session, rows: rows, height: size.height)
                .frame(width: size.width, height: size.height)
                .environment(manager))
            host.frame = CGRect(origin: .zero, size: size)
            self.host = host
            window = ParkedTestWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            window.parkOffScreen()
            host.layoutSubtreeIfNeeded()
        }

        func close() {
            session.detach()
            window.orderOut(nil)
            window.contentView = nil
            window.close()
            manager.tearDownForTermination()
            defaults.removePersistentDomain(forName: suite)
        }

        /// Every switch in the panel, top row first.
        func switches() async -> [NSSwitch] {
            host.layoutSubtreeIfNeeded()
            var found: [NSSwitch] = []
            func collect(_ view: NSView) {
                if let control = view as? NSSwitch {
                    found.append(control)
                }
                view.subviews.forEach(collect)
            }
            collect(host)
            return found.sorted { $0.convert($0.bounds, to: nil).midY > $1.convert($1.bounds, to: nil).midY }
        }

        func settle(_ condition: () -> Bool) async -> Bool {
            let deadline = ContinuousClock.now + .seconds(2)
            while !condition(), ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(10))
            }
            return condition()
        }
    }
}

@MainActor
private final class HiddenWidgetStore: OverlayEditorStore {
    let identity = OverlayEditorIdentity(displayID: 0x41DD_0001, fingerprint: "hidden-widget")
    var snapshot: OverlayEditorSnapshot

    init(board: MonitorBoardConfiguration, logicalSize: CGSize) {
        snapshot = OverlayEditorSnapshot(overlay: MonitorOverlayConfiguration(enabled: true, board: board), configuration: nil,
                                         logicalSize: logicalSize, safeArea: .none)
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

    func writeEffect(_: ParticleEffect, for _: OverlayEditorIdentity) {}

    func copy(_: OverlayKind, from _: OverlayEditorIdentity) {}
}

private extension CGRect {
    var centre: CGPoint {
        CGPoint(x: midX, y: midY)
    }
}
