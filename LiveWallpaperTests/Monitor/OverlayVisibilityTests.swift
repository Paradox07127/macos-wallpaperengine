import AppKit
import CoreGraphics
import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import Testing

@Suite("RR-15 Monitor overlay visibility lifecycle")
struct OverlayVisibilityLifecycleCharacterizationTests {
    @Test("same-level stacking puts Music above Monitor regardless of insertion order")
    func stackingOrderIsIndependentOfCreationOrder() {
        #expect(OverlayController.stackingOrder([.monitor, .music]) == [.monitor, .music])
        #expect(OverlayController.stackingOrder([.music, .monitor]) == [.monitor, .music])
    }

    @Test("host removal transitions active to paused to released")
    func hostRemovalLifecycle() {
        let both = MonitorOverlayVisibilityPolicy.resolve(
            hosts: [
                input(1, level: .desktop, occluded: true),
                input(2, level: .front, occluded: true),
            ],
            isUserAbsent: false
        )
        #expect(
            both
                == decision(
                    disposition: .active,
                    visible: [key(2)],
                    suspended: [key(1)]
                )
        )

        let visibleRemoved = MonitorOverlayVisibilityPolicy.resolve(
            hosts: [input(1, level: .desktop, occluded: true)],
            isUserAbsent: false
        )
        #expect(
            visibleRemoved
                == decision(
                    disposition: .paused,
                    visible: [],
                    suspended: [key(1)]
                )
        )

        let allRemoved = MonitorOverlayVisibilityPolicy.resolve(
            hosts: [],
            isUserAbsent: false
        )
        #expect(
            allRemoved
                == decision(
                    disposition: .released,
                    visible: [],
                    suspended: []
                )
        )
    }

    @MainActor
    @Test("music hosts its own window while the Monitor board stays off")
    func musicModuleRunsWithTheMonitorBoardOff() async {
        let runtime = makeRuntime()
        let controller = OverlayController(runtime: runtime)
        controller.apply(
            overlay: MonitorOverlayConfiguration(
                enabled: false,
                level: .desktop,
                music: MusicOverlayConfiguration(enabled: true, level: .front),
                board: MonitorBoardConfiguration(widgets: [Self.cpuWidget])
            ),
            screenID: 401,
            screenFrame: NSRect(x: 0, y: 0, width: 800, height: 600)
        )
        await controller.waitUntilRuntimeSettled()

        #expect(controller.activeHostKeys == [key(401, .music)])
        #expect(controller.music(screenID: 401)?.enabled == true)
        #expect(controller.board(screenID: 401, module: .monitor) == nil)

        controller.teardownAll()
        await controller.waitUntilRuntimeSettled()
        await runtime.shutdown()
    }

    private static let cpuWidget = MonitorWidgetPlacement(kind: .cpu, size: .medium, x: 0, y: 0)


    /// nil factory override → the real MainActor registry, same as production.
    private func makeRuntime() -> Runtime {
        Runtime(
            grants: MonitorGrantAccess(
                resolveRoots: { (claude: nil, codex: nil) },
                release: {}
            ),
            sourceFactories: nil
        )
    }

    private func input(
        _ id: CGDirectDisplayID,
        module: MonitorOverlayModule = .monitor,
        level: MonitorOverlayLevel,
        occluded: Bool
    ) -> MonitorOverlayVisibilityInput {
        MonitorOverlayVisibilityInput(
            key: key(id, module),
            level: level,
            isDesktopOccluded: occluded
        )
    }

    private func key(
        _ id: CGDirectDisplayID,
        _ module: MonitorOverlayModule = .monitor
    ) -> MonitorOverlayHostKey {
        MonitorOverlayHostKey(screenID: id, module: module)
    }

    private func decision(
        disposition: MonitorOverlayVisibilityDecision.RuntimeDisposition,
        visible: Set<MonitorOverlayHostKey>,
        suspended: Set<MonitorOverlayHostKey>
    ) -> MonitorOverlayVisibilityDecision {
        MonitorOverlayVisibilityDecision(
            runtimeDisposition: disposition,
            visibleHostKeys: visible,
            suspendedHostKeys: suspended
        )
    }

    @Test("The overlay window is click-through unless it is made interactive")
    @MainActor
    func windowStartsClickThrough() {
        let window = OverlayWindow(screenFrame: NSRect(x: 0, y: 0, width: 400, height: 300), level: .desktop)
        #expect(window.ignoresMouseEvents, "a fresh overlay must not eat desktop clicks")
        window.setInteractive(true)
        #expect(!window.ignoresMouseEvents)
        window.setInteractive(false)
        #expect(window.ignoresMouseEvents)
    }

    @Test("Reframing a parked overlay keeps it off every display")
    @MainActor
    func applyFrameKeepsParkedOverlayOffDisplays() {
        let window = OverlayWindow(screenFrame: NSRect(x: 0, y: 0, width: 400, height: 300), level: .desktop)
        TestHostWindowParking.park(window)
        let target = NSRect(x: 100, y: 50, width: 800, height: 600)

        window.applyFrame(target)
        #expect(NSScreen.screens.allSatisfy { !$0.frame.intersects(window.frame) })
        #expect(TestHostWindowParking.logicalFrame(window) == target)
    }

}
