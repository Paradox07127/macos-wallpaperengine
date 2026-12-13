import CoreGraphics
@testable import LiveWallpaper
import Testing

@MainActor
@Suite("Library drag controller")
struct LibraryDragControllerTests {
    private final class Applied {
        var displays: [CGDirectDisplayID] = []
    }

    private func payload(_ applied: Applied) -> LibraryDragController.Payload {
        LibraryDragController.Payload(item: nil, image: nil) { applied.displays.append($0) }
    }

    @Test("A drop target the last drag laid out is gone by the next drag")
    func framesFromAnEarlierDragAreNotHit() {
        let drag = LibraryDragController()
        let applied = Applied()
        let left = CGRect(x: 0, y: 0, width: 100, height: 60)
        let right = CGRect(x: 120, y: 0, width: 100, height: 60)
        drag.begin(payload(applied), at: .zero)
        drag.thumbnailFrames[1] = left
        drag.thumbnailFrames[2] = right
        drag.cancel()
        drag.end(at: .zero)

        drag.begin(payload(applied), at: .zero)
        drag.thumbnailFrames[1] = left
        drag.end(at: CGPoint(x: right.midX, y: right.midY))
        #expect(applied.displays.isEmpty, "a drop where an earlier drag's display used to be applied there")
    }

    @Test("A target that lays out under a still pointer is highlighted at once")
    func frameArrivingUnderThePointerAimsTheDrag() {
        let drag = LibraryDragController()
        let point = CGPoint(x: 50, y: 30)
        drag.begin(payload(Applied()), at: point)
        #expect(drag.target == nil, "control: nothing is laid out yet")
        drag.thumbnailFrames[1] = CGRect(x: 0, y: 0, width: 100, height: 60)
        #expect(drag.target == 1, "the drag waited for the next pointer event to aim at the target under it")
    }

    @Test("A drop panel too small to hold its displays lays out none")
    func crampedPanelLaysOutNoDisplays() {
        let frames: [CGDirectDisplayID: CGRect] = [1: CGRect(x: 0, y: 0, width: 1920, height: 1080)]
        #expect(FloatLayerGeometry.layout(window: .zero, frames: frames).displays.isEmpty)
        #expect(FloatLayerGeometry.layout(window: CGSize(width: 60, height: 60), frames: frames).displays.isEmpty)
        #expect(FloatLayerGeometry.layout(window: CGSize(width: 1200, height: 800), frames: frames).displays.count == 1,
                "control: a window-sized panel lays the display out")
    }
}
