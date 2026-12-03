import CoreGraphics
import Foundation
@testable import LiveWallpaper
import Testing

@MainActor
@Suite("Edit Desk shelf gestures")
struct ShelfGestureControllerTests {
    /// A reference clock: passing a captured `var` as `inout` as well trips exclusive access.
    private final class Clock {
        var now = 0.0
    }

    @Test("The deadband is a 2D radius, and its travel is paid out after the lock rather than dropped")
    func deadZone() {
        var now = 0.0
        let gesture = ShelfGestureController(clock: { now })
        _ = gesture.scroll(deltaX: 0, deltaY: 0, progress: 0, phase: .began)
        now += 0.008
        #expect(gesture.scroll(deltaX: 0, deltaY: -10, progress: 0, phase: .changed) == nil)
        var progress = 0.0
        var steps: [Double] = []
        for _ in 0 ..< 20 {
            now += 0.008
            let next = gesture.scroll(deltaX: 0, deltaY: -10, progress: progress, phase: .changed) ?? progress
            steps.append((next - progress) * StageGeometry.scrollPointsPerProgress)
            progress = next
        }
        // The lock applies its own 10pt and part of the deadband's; by the end all 210pt have arrived,
        // not just the travel past the threshold.
        #expect(steps[0] > 10 && steps[0] < 20, Comment(rawValue: "the lock applied \(steps[0])pt"))
        let travelled = progress * StageGeometry.scrollPointsPerProgress
        #expect(abs(travelled - 210) < 0.001, Comment(rawValue: "\(travelled)pt of a 210pt swipe arrived"))
    }

    @Test("A swipe held still before lifting gets no momentum, so its release alone leaves nothing behind for the next wheel notch")
    func wheelAfterAStillReleaseStartsFromTheLanding() throws {
        let clock = Clock()
        let gesture = ShelfGestureController(clock: { clock.now })
        var progress = 1.0
        _ = gesture.scroll(deltaX: 0, deltaY: 0, progress: progress, phase: .began)
        for _ in 0 ..< 4 {
            clock.now += 0.008
            if let next = gesture.scroll(deltaX: 0, deltaY: -80, progress: progress, phase: .changed) {
                progress = next
            }
        }
        // Still for a second before lifting: no speed at the release, so the OS sends no momentum after it.
        clock.now += 1
        _ = gesture.scroll(deltaX: 0, deltaY: 0, progress: progress, phase: .ended)
        let release = try #require(gesture.consumeRelease())
        try #require(release.target == 2 && abs(release.velocity) < StageGeometry.flickVelocity, Comment(rawValue: "\(release)"))
        // The landing's spring reaches the grid.
        progress = 2
        clock.now += 1
        if let next = gesture.scroll(deltaX: 0, deltaY: 24, progress: progress, phase: .changed, precise: false) {
            progress = next
        }
        clock.now += StageGeometry.snapDelay
        let landed = gesture.consumeSnap(progress: progress)
        #expect(landed == 1, Comment(rawValue: "after the notch progress \(progress); landed on \(String(describing: landed))"))
    }

    @Test("Shelf arrows select adjacent cards and stop at the library boundaries")
    func cardKeys() {
        #expect(ShelfGestureController.nextCardIndex(right: true, focusedIndex: nil, count: 4) == 0)
        #expect(ShelfGestureController.nextCardIndex(right: true, focusedIndex: 1, count: 4) == 2)
        #expect(ShelfGestureController.nextCardIndex(right: false, focusedIndex: 1, count: 4) == 0)
        #expect(ShelfGestureController.nextCardIndex(right: false, focusedIndex: 0, count: 4) == 0)
        #expect(ShelfGestureController.nextCardIndex(right: true, focusedIndex: 3, count: 4) == 3)
        #expect(ShelfGestureController.nextCardIndex(right: true, focusedIndex: nil, count: 0) == nil)
    }
}
