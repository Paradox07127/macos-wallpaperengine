import AppKit
@testable import LiveWallpaper
import Testing

@MainActor
@Suite("Edit Desk stage touch")
struct EditDeskStageTouchTests {
    private func makeView() -> (EditDeskStageModel, EditDeskStageView) {
        let model = EditDeskStageModel()
        model.reduceMotion = true
        model.displays = [
            StageDisplay(
                id: 1, fingerprint: "external", frame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                isBuiltin: false, name: "External", badgeText: "External", statusText: "Active", cover: nil, state: .ok,
                hasConfiguration: true
            ),
            StageDisplay(
                id: 2, fingerprint: "builtin", frame: CGRect(x: 96, y: -1117, width: 1728, height: 1117),
                isBuiltin: true, name: "Builtin", badgeText: "Builtin", statusText: "Paused", cover: nil, state: .empty
            ),
        ]
        model.shelfItems = (0 ..< 14).map {
            StageCard(id: "card-\($0)", title: "Card \($0)", metaLine: "Meta", thumbnail: nil, nowPlaying: nil, isDraggable: true)
        }
        let view = EditDeskStageView(model: model)
        view.frame = CGRect(origin: .zero, size: StageGeometry.designWindow)
        view.layoutSubtreeIfNeeded()
        return (model, view)
    }

    private func mouse(_ type: NSEvent.EventType, at point: CGPoint, in view: EditDeskStageView) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(
            with: type, location: view.convert(point, to: nil), modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ))
    }

    private func screenCentre(_ id: StageDisplay.ID, in view: EditDeskStageView) throws -> CGPoint {
        let shell = try #require(view.displayLayers[id])
        let layer = try #require(view.layer)
        return shell.content.convert(CGPoint(x: shell.content.bounds.midX, y: shell.content.bounds.midY), to: layer)
    }

    /// A finger's tap as AppKit delivers it: the observer sees the touch land, then a simulated click follows.
    private func fingerTap(_ point: CGPoint, landing: CGPoint? = nil, in view: EditDeskStageView) throws {
        view.touchLanded(atWindowLocation: view.convert(landing ?? point, to: nil))
        try click(point, in: view)
    }

    private func click(_ point: CGPoint, in view: EditDeskStageView) throws {
        try view.mouseDown(with: mouse(.leftMouseDown, at: point, in: view))
        try view.mouseUp(with: mouse(.leftMouseUp, at: point, in: view))
    }

    /// Reads the buffered events up to a marker, so an event that never comes cannot hang the test.
    private func drain(_ model: EditDeskStageModel) async -> [StageEvent] {
        model.emit(.cardTapped("end"))
        var events = model.events.makeAsyncIterator()
        var seen: [StageEvent] = []
        while let event = await events.next(), event != .cardTapped("end") {
            seen.append(event)
        }
        return seen
    }

    private func cardPoint(_ index: Int, in view: EditDeskStageView, model: EditDeskStageModel) -> CGPoint {
        let hit = StageGeometry.hitRect(
            StageGeometry.cardPlacement(
                style: model.shelfStyle, index: index, count: 14, progress: 1, focus: 0, windowSize: view.bounds.size
            ),
            style: model.shelfStyle
        )
        return CGPoint(x: hit.minX + 8, y: hit.midY)
    }

    @Test("A finger's tap on a display shows its playback controls, and a second tap opens it", .timeLimit(.minutes(1)))
    func tapRevealsThenOpens() async throws {
        let (model, view) = makeView()
        defer { view.detach() }
        let centre = try screenCentre(1, in: view)
        try #require(model.hoveredPlayback == nil)

        try fingerTap(centre, in: view)
        #expect(model.hoveredPlayback?.displayID == 1, "a tap must stand in for the hover touch never produces")
        try fingerTap(centre, in: view)
        #expect(await drain(model) == [.displayTapped(1)])
    }

    @Test("A finger pressed on a shelf card and moved onto a display drops the card there, as the mouse does", .timeLimit(.minutes(1)))
    func fingerDragDropsCard() async throws {
        let (model, view) = makeView()
        defer { view.detach() }
        model.setProgress(1, animated: false)
        let point = cardPoint(5, in: view, model: model)
        try #require(view.cardIndex(at: point) == 5)
        let target = try screenCentre(1, in: view)

        try view.mouseDown(with: mouse(.leftMouseDown, at: point, in: view))
        try view.mouseDragged(with: mouse(.leftMouseDragged, at: target, in: view))
        try view.mouseUp(with: mouse(.leftMouseUp, at: target, in: view))
        try #require(await drain(model) == [.snapped(1), .dropped(card: "card-5", onto: 1)], "control: the mouse drop")

        view.touchPress(.began, at: point)
        view.touchPress(.changed, at: CGPoint(x: point.x + StageGeometry.dragThreshold / 2, y: point.y))
        #expect(!view.debugDragging, "a finger still within the drag threshold carries nothing")
        view.touchPress(.changed, at: target)
        #expect(view.debugDragging)
        #expect(model.dropTarget == 1)
        view.touchPress(.ended, at: target)
        #expect(!view.debugDragging)
        #expect(model.dropTarget == nil)
        #expect(await drain(model) == [.dropped(card: "card-5", onto: 1)])
    }

    @Test("On a screen without touch, neither the touch observer nor the stage's press recognizer is installed")
    func noTouchRecognizersOnScreenWithoutTouch() throws {
        guard #available(macOS 27, *) else { return }
        let screen = try #require(NSScreen.main)
        try #require(screen.touchCapabilities.isEmpty, "this host's main screen takes touch")
        let (_, view) = makeView()
        defer { view.detach() }
        let window = NSWindow(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        try #require(window.screen === screen)
        window.contentView = view

        #expect(TouchObserver.install(in: window) { _ in } == nil)
        #expect(view.gestureRecognizers.isEmpty)
    }

    @Test("A finger's press on the stage turns off the system's touch gestures until it ends")
    func pressDisablesSystemTouchGestures() {
        guard #available(macOS 27.3, *) else { return }
        let (model, view) = makeView()
        defer { view.detach() }
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = view
        model.setProgress(1, animated: false)
        let point = cardPoint(5, in: view, model: model)

        view.touchPress(.began, at: point)
        #expect(window.disablesDirectTouchSystemGestures)
        view.touchPress(.changed, at: CGPoint(x: point.x + 40, y: point.y))
        #expect(window.disablesDirectTouchSystemGestures)
        view.touchPress(.ended, at: point)
        #expect(!window.disablesDirectTouchSystemGestures)

        view.touchPress(.began, at: point)
        view.touchPress(.cancelled, at: point)
        #expect(!window.disablesDirectTouchSystemGestures)
    }

    @Test("A finger dragging a card when the window changes screen has its drag cancelled, and lifting it drops nothing", .timeLimit(.minutes(1)))
    func screenChangeCancelsDrag() async throws {
        let (model, view) = makeView()
        defer { view.detach() }
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = view
        model.setProgress(1, animated: false)
        let point = cardPoint(5, in: view, model: model)
        let target = try screenCentre(1, in: view)
        view.touchPress(.began, at: point)
        view.touchPress(.changed, at: target)
        try #require(view.debugDragging)

        NotificationCenter.default.post(name: NSWindow.didChangeScreenNotification, object: window)
        #expect(!view.debugDragging, "the drag must not outlive the screen change")
        #expect(model.dropTarget == nil)
        view.touchPress(.changed, at: target)
        #expect(!view.debugDragging, "the press must not pick the drag back up")
        view.touchPress(.ended, at: target)
        let events = await drain(model)
        #expect(!events.contains(.dropped(card: "card-5", onto: 1)))
    }

    @Test("A press still on a card when the stage is detached cannot start a drag afterwards")
    func detachReleasesPress() throws {
        let (model, view) = makeView()
        model.setProgress(1, animated: false)
        let point = cardPoint(5, in: view, model: model)
        let target = try screenCentre(1, in: view)
        view.touchPress(.began, at: point)

        view.detach()
        view.touchPress(.changed, at: target)
        #expect(!view.debugDragging)
    }

    @Test("A window takes touch when any screen it spans does, not only the screen holding most of it")
    func windowSpanningTouchScreenTakesTouch() {
        guard #available(macOS 27, *) else { return }
        let screens: [(frame: CGRect, takesTouch: Bool)] = [
            (CGRect(x: 0, y: 0, width: 1920, height: 1080), false),
            (CGRect(x: 1920, y: 0, width: 1440, height: 900), true),
        ]
        #expect(NSWindow.spansTouchScreen(frame: CGRect(x: 1000, y: 100, width: 1200, height: 600), screens: screens))
        #expect(!NSWindow.spansTouchScreen(frame: CGRect(x: 100, y: 100, width: 1200, height: 600), screens: screens))
        #expect(!NSWindow.spansTouchScreen(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080), screens: screens))
    }
}
