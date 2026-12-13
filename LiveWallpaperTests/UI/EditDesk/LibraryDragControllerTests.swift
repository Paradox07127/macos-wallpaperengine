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
        let frames = [(id: CGDirectDisplayID(1), frame: CGRect(x: 0, y: 0, width: 1920, height: 1080))]
        #expect(FloatLayerGeometry.layout(window: .zero, frames: frames).displays.isEmpty)
        #expect(FloatLayerGeometry.layout(window: CGSize(width: 60, height: 60), frames: frames).displays.isEmpty)
        #expect(FloatLayerGeometry.layout(window: CGSize(width: 1200, height: 800), frames: frames).displays.count == 1,
                "control: a window-sized panel lays the display out")
    }

    @Test("Six displays in a row still give the smallest window drop targets big enough to hit, in shortcut order")
    func wideArrangementFallsBackToAGrid() {
        let frames = (0 ..< 6).map {
            (id: CGDirectDisplayID($0 + 1), frame: CGRect(x: CGFloat($0) * 1920, y: 0, width: 1920, height: 1080))
        }
        let layout = FloatLayerGeometry.layout(window: StageGeometry.minimumWindow, frames: frames)
        let rects = frames.compactMap { layout.displays[$0.id] }
        #expect(rects.count == frames.count)
        for (index, rect) in rects.enumerated() {
            #expect(min(rect.width, rect.height) >= FloatLayerGeometry.minimumTileSide,
                    "display \(index + 1) is laid out at \(rect.size), too small to drop on")
            #expect(layout.panel.contains(rect), "display \(index + 1) at \(rect) spills out of the panel \(layout.panel)")
            for other in rects[(index + 1)...] {
                #expect(!rect.intersects(other), "display \(index + 1) at \(rect) overlaps \(other)")
            }
        }
        #expect(rects == rects.sorted { ($0.minY, $0.minX) < ($1.minY, $1.minX) },
                "the targets read in a different order from the ⌘ shortcuts")
    }

    @Test("Two side-by-side displays keep the arrangement layout they had before the grid fallback existed")
    func roomyArrangementKeepsItsLayout() {
        let frames = [
            (id: CGDirectDisplayID(1), frame: CGRect(x: 0, y: 0, width: 1920, height: 1080)),
            (id: CGDirectDisplayID(2), frame: CGRect(x: 1920, y: 0, width: 1920, height: 1080)),
        ]
        let layout = FloatLayerGeometry.layout(window: StageGeometry.minimumWindow, frames: frames)
        let expected: [CGDirectDisplayID: CGRect] = [
            1: CGRect(x: 112, y: 232.4375, width: 398, height: 215.125),
            2: CGRect(x: 530, y: 232.4375, width: 398, height: 215.125),
        ]
        let isClose = { (actual: CGRect, rect: CGRect) in
            [actual.minX - rect.minX, actual.minY - rect.minY, actual.width - rect.width, actual.height - rect.height]
                .allSatisfy { abs($0) < 0.001 }
        }
        #expect(isClose(layout.panel, CGRect(x: 78, y: 122.5, width: 884, height: 455)), "the panel moved to \(layout.panel)")
        #expect(layout.displays.count == expected.count)
        for (id, rect) in expected {
            let actual = layout.displays[id] ?? .null
            #expect(isClose(actual, rect), "display \(id) moved to \(actual) from \(rect)")
        }
    }
}
