#if !LITE_BUILD
import AppKit
@testable import LiveWallpaper
import LiveWallpaperCore
import Testing

@MainActor
struct SceneHotZoneControllerTests {
    @MainActor
    private final class Recorder {
        var events: [SceneHotZoneEvent] = []
    }

    private let zoneA = CGRect(x: 100, y: 200, width: 300, height: 150)
    private let zoneB = CGRect(x: 600, y: 50, width: 80, height: 40)

    private func makeController() -> (SceneHotZoneController, Recorder) {
        let recorder = Recorder()
        let controller = SceneHotZoneController { recorder.events.append($0) }
        return (controller, recorder)
    }

    private func visiblePanels(_ controller: SceneHotZoneController) -> [NSPanel] {
        controller.panelsForTesting.filter(\.isVisible)
    }

    @Test func panelCountFollowsZones() {
        let (controller, _) = makeController()
        defer { controller.tearDown() }

        controller.update(zones: [zoneA, zoneB, CGRect(x: 0, y: 0, width: 0.5, height: 50)])
        #expect(visiblePanels(controller).map(TestHostWindowParking.logicalFrame) == [zoneA, zoneB])
        for panel in controller.panelsForTesting {
            #expect(!NSScreen.screens.contains { $0.frame.intersects(panel.frame) }, "panel would be on a real display")
        }

        controller.update(zones: [zoneB])
        #expect(controller.panelsForTesting.count == 1)
        #expect(visiblePanels(controller).map(TestHostWindowParking.logicalFrame) == [zoneB])

        controller.update(zones: [])
        #expect(visiblePanels(controller).isEmpty)
    }

    @Test func cancelledTouchPanReleasesThePress() throws {
        let (controller, recorder) = makeController()
        defer { controller.tearDown() }
        controller.update(zones: [zoneA])
        let panel = try #require(controller.panelsForTesting.first as? SceneHotZonePanel)

        controller.touchPan(.began, atWindowLocation: CGPoint(x: 5, y: 5), from: panel)
        controller.touchPan(.cancelled, atWindowLocation: CGPoint(x: 9, y: 5), from: panel)

        #expect(!controller.isPressed, "the scene would keep the button down after an interrupted touch")
        #expect(recorder.events.last?.kind == .up)
    }
}
#endif
