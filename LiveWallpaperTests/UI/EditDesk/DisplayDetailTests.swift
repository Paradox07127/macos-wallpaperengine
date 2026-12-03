import CoreGraphics
import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import Testing

/// The design's boxes, held on the test side only: `DisplayDetail` lays out from its measured columns, not from these.
extension DetailGeometry {
    static let sideMargin: CGFloat = 24
    /// Fixed 16:9, never the display's own ratio.
    static let heroAspect: CGFloat = 16 / 9

    /// Everything left of the inspector and below the top bar.
    static func stageRect(in windowSize: CGSize, inspectorWidth: CGFloat = Self.inspectorWidth) -> CGRect {
        CGRect(
            x: 0, y: topBarHeight,
            width: windowSize.width - inspectorWidth,
            height: windowSize.height - topBarHeight
        )
    }

    static func heroFrame(in windowSize: CGSize, inspectorWidth: CGFloat = Self.inspectorWidth) -> CGRect {
        let stage = stageRect(in: windowSize, inspectorWidth: inspectorWidth)
        let verticalBudget = max(1, stage.height - 2 * sideMargin)
        let width = max(1, min(stage.width - 2 * sideMargin, verticalBudget * heroAspect))
        let height = width / heroAspect
        return CGRect(
            x: stage.minX + (stage.width - width) / 2,
            y: stage.minY + (stage.height - height) / 2,
            width: width, height: height
        )
    }
}

/// User interaction, attempt presentation and facts for the detail page.
@Suite("Display detail shell")
struct DisplayDetailTests {
    /// `events` scroll events 10ms apart from `start`; the first one carries `.began` when `began` is set.
    private func swipe(
        _ tracker: inout DetailSwipeTracker, dx: CGFloat, dy: CGFloat = 0, events: Int, from start: TimeInterval,
        began: Bool = true, hasPhase: Bool = true, startsInside: Bool = true
    ) -> [DetailSwipeStep] {
        (0 ..< events).compactMap { index in
            tracker.handle(
                hasPhase: hasPhase, began: began && index == 0, ended: false, timestamp: start + Double(index) * 0.01,
                startsInside: startsInside, dx: dx, dy: dy
            )
        }
    }

    @Test("One gesture takes one step, however far it travels; the next gesture takes the next")
    func swipeStepsOncePerGesture() {
        var tracker = DetailSwipeTracker()
        #expect(swipe(&tracker, dx: 20, events: 13, from: 1) == [.previous], "260pt of travel is still one step")
        _ = tracker.handle(hasPhase: true, began: false, ended: true, timestamp: 1.2, startsInside: true, dx: 0, dy: 0)
        #expect(swipe(&tracker, dx: -20, events: 6, from: 2) == [.next])
    }

    @Test("The overlay canvas reports its drop frame from outside its per-display identity, so a switch's slide cannot skew a landing")
    func dropFrameOutlivesDisplaySwitches() throws {
        let source = try RepositoryRoot.source("LiveWallpaper/Views/EditDesk/Overlay/OverlayWorkspace.swift")
        let start = try #require(source.range(of: "private var canvas: some View {"))
        let canvas = try #require(String(source[start.upperBound...]).components(separatedBy: "\n    }").first)
        let identity = try #require(canvas.range(of: ".id(screen.id)"), "the canvas lost its per-display identity")
        #expect(canvas.components(separatedBy: "addDrag.canvasFrame =").count - 1 == 1, "one writer, or the old and new canvas race")
        let report = try #require(canvas.range(of: "addDrag.canvasFrame ="), "the canvas no longer reports its frame for drops")
        #expect(identity.upperBound <= report.lowerBound, "inside `.id` both canvases report mid-switch, one of them still offset")
    }

    // MARK: Preview state

    private func attempt(_ phase: WallpaperLoadAttempt.Phase, inspecting: Bool) -> WallpaperLoadAttempt {
        WallpaperLoadAttempt(
            id: UUID(), screenID: 1, screenIdentity: ObjectIdentifier(DisplayDetailTests.self),
            displayFingerprint: "", title: "", phase: phase, isInspecting: inspecting
        )
    }

    @Test("A runtime error keeps its own banner under a failed attempt's notice")
    func runtimeErrorShowsUnderTheFailedAttempt() {
        #expect(DetailPreviewState.lastAttemptFailed.showsRuntimeError)
        #expect(DetailPreviewState.runtimeError.showsRuntimeError)
        // Control: an attempt's page fills the column, so no banner sits over it.
        #expect(!DetailPreviewState.prepareFailed.showsRuntimeError)
    }

}
