import AppKit
@testable import LiveWallpaper
import LiveWallpaperCore
import SwiftUI
import Testing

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

    @Test("An upward swipe steps up only where the page asks for it; a downward or horizontal one never does")
    func upwardSwipeStepsUpWhenAllowed() {
        var tracker = DetailSwipeTracker(allowsUp: true)
        #expect(swipe(&tracker, dx: 0, dy: 20, events: 6, from: 1) == [.up])
        #expect(swipe(&tracker, dx: 0, dy: -20, events: 6, from: 2).isEmpty, "fingers moving down opened the library")
        #expect(swipe(&tracker, dx: 20, dy: 0, events: 6, from: 3) == [.previous])
        var horizontalOnly = DetailSwipeTracker()
        #expect(swipe(&horizontalOnly, dx: 0, dy: 20, events: 6, from: 1).isEmpty, "the display page stepped on a vertical scroll")
    }

    @Test("A downward swipe steps down only where the page asks for it, and a gesture that turns back never takes the other way")
    func downwardSwipeStepsDownWhenAllowed() {
        var tracker = DetailSwipeTracker(allowsDown: true)
        #expect(swipe(&tracker, dx: 0, dy: -20, events: 6, from: 1) == [.down])
        #expect(swipe(&tracker, dx: 0, dy: 20, events: 6, from: 2).isEmpty, "fingers moving up closed the library")
        var upOnly = DetailSwipeTracker(allowsUp: true)
        let turned = swipe(&upOnly, dx: 0, dy: 10, events: 2, from: 1) + swipe(&upOnly, dx: 0, dy: -20, events: 8, from: 1.02, began: false)
        #expect(turned.isEmpty, "a swipe that started up and came back down stepped down where only up is allowed")
    }

    @Test("A cancelled gesture never steps, even when its last delta would cross the threshold")
    func cancelledSwipeNeverSteps() {
        var tracker = DetailSwipeTracker()
        #expect(swipe(&tracker, dx: 18, events: 5, from: 1).isEmpty, "90pt of travel stays under the threshold")
        let step = tracker.handle(
            hasPhase: true, began: false, ended: false, cancelled: true, timestamp: 1.06, startsInside: true, dx: 20, dy: 0
        )
        #expect(step == nil, "the system's cancellation counted as a completed swipe")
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

    @Test("A runtime error keeps its own banner under a failed attempt's notice")
    func runtimeErrorShowsUnderTheFailedAttempt() {
        #expect(DetailPreviewState.lastAttemptFailed.showsRuntimeError)
        #expect(DetailPreviewState.runtimeError.showsRuntimeError)
        // Control: an attempt's page fills the column, so no banner sits over it.
        #expect(!DetailPreviewState.prepareFailed.showsRuntimeError)
    }

    private final class PanelRecord {
        var hero: CGRect = .zero
        var content: CGRect = .zero
    }

    @Test("The wallpaper options panel sits inside the preview's top-trailing corner, one margin in from both edges", .timeLimit(.minutes(1)))
    @MainActor
    func optionsPanelSitsInsideThePreview() async throws {
        let record = PanelRecord()
        let detail = DisplayDetail(
            displayName: "Display",
            tags: [DetailDisplayTag(id: 1, name: "Display", thumbnail: nil, isCurrent: true)],
            hero: DetailHeroStatus(title: "Wallpaper", kindLine: "", intendsToPlay: true),
            heroImage: nil,
            section: .constant(.wallpaper),
            heroVisible: true,
            actions: DetailActions(
                back: {}, selectDisplay: { _ in }, saveAsScheme: {}, applyToAll: {},
                playback: { _ in }, recapture: {}, copyOverlays: {}
            ),
            hud: { Color.clear.frame(width: 200, height: 30) },
            inspector: { _ in
                Color.clear.frame(height: 100)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(DetailPreviewSpace.name)) } action: { record.content = $0 }
            },
            overlayCanvas: { _ in Color.clear },
            wallpaperStatus: { EmptyView() },
            optionsPanel: .constant(.small)
        )
        .coordinateSpace(name: DetailPreviewSpace.name)
        .onPreferenceChange(DetailPreviewFrameKey.self) { record.hero = $0[1] ?? .zero }
        let window = ParkedTestWindow(
            contentRect: CGRect(x: 0, y: 0, width: 1000, height: 700), styleMask: [.titled, .closable],
            backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        let hosting = NSHostingView(rootView: detail)
        hosting.sizingOptions = []
        window.contentView = hosting
        window.parkOffScreen()
        defer {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
        let deadline = Date().addingTimeInterval(2)
        while Date() < deadline, record.hero == .zero || record.content == .zero {
            hosting.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(10))
        }
        let hero = try #require(record.hero == .zero ? nil : record.hero, "the preview never reported its frame")
        let content = record.content
        let margin = WallpaperOptionsPanelMode.margin
        let header = DesignTokens.Spacing.md + DesignTokens.iconButtonDiameter(.regular)
        #expect(abs(content.maxX - (hero.maxX - margin)) <= 0.5, "the panel's trailing edge is at \(content.maxX), the preview's at \(hero.maxX)")
        #expect(abs(content.minY - header - (hero.minY + margin)) <= 0.5, "the panel's top is at \(content.minY - header), the preview's at \(hero.minY)")
        #expect(content.minX >= hero.minX + margin && content.maxY <= hero.maxY - margin, "the panel \(content) spills out of the preview \(hero)")
    }

    @Test("A scroll that begins on the wallpaper options panel never swipes; one on the preview beside it does", .timeLimit(.minutes(1)))
    @MainActor
    func swipeSkipsTheOptionsPanel() async throws {
        let record = PanelRecord()
        let detail = DisplayDetail(
            displayName: "Display",
            tags: [DetailDisplayTag(id: 1, name: "Display", thumbnail: nil, isCurrent: true)],
            hero: DetailHeroStatus(title: "Wallpaper", kindLine: "", intendsToPlay: true),
            heroImage: nil,
            section: .constant(.wallpaper),
            heroVisible: true,
            actions: DetailActions(
                back: {}, selectDisplay: { _ in }, saveAsScheme: {}, applyToAll: {},
                playback: { _ in }, recapture: {}, copyOverlays: {}
            ),
            hud: { Color.clear.frame(width: 200, height: 30) },
            inspector: { _ in
                Color.clear.frame(height: 100)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(DetailPreviewSpace.name)) } action: { record.content = $0 }
            },
            overlayCanvas: { _ in Color.clear },
            wallpaperStatus: { EmptyView() },
            optionsPanel: .constant(.small)
        )
        .coordinateSpace(name: DetailPreviewSpace.name)
        .onPreferenceChange(DetailPreviewFrameKey.self) { record.hero = $0[1] ?? .zero }
        let window = ParkedTestWindow(
            contentRect: CGRect(x: 0, y: 0, width: 1000, height: 700), styleMask: [.titled, .closable],
            backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        let hosting = NSHostingView(rootView: detail)
        hosting.sizingOptions = []
        window.contentView = hosting
        window.parkOffScreen()
        defer {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
        func swipeView(_ view: NSView) -> DetailSwipeNavigator.SwipeView? {
            view as? DetailSwipeNavigator.SwipeView ?? view.subviews.lazy.compactMap(swipeView).first
        }
        let deadline = Date().addingTimeInterval(2)
        while Date() < deadline, record.hero == .zero || record.content == .zero || swipeView(hosting)?.excludedLocalFrames.isEmpty != false {
            hosting.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(10))
        }
        let navigator = try #require(swipeView(hosting), "the preview mounted no swipe navigator")
        let panel = CGPoint(x: record.content.midX, y: record.content.midY)
        let preview = CGPoint(x: record.hero.minX + 40, y: record.hero.maxY - 40)
        #expect(!navigator.startsSwipe(at: hosting.convert(panel, to: nil)), "a scroll over the options panel at \(panel) counted as a swipe")
        #expect(navigator.startsSwipe(at: hosting.convert(preview, to: nil)), "a scroll over the preview at \(preview) no longer swipes")
    }
}
