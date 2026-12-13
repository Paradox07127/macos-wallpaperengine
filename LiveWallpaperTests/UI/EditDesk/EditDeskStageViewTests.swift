import AppKit
@testable import LiveWallpaper
import LiveWallpaperCore
import SwiftUI
import Testing

@MainActor
@Suite("Edit Desk stage layers")
struct EditDeskStageViewTests {
    private func makeModel() -> EditDeskStageModel {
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
        return model
    }

    private func sameRect(_ actual: CGRect, _ expected: CGRect) -> Bool {
        // CALayer reconstructs frame from bounds and position, introducing sub-ULP origin differences.
        abs(actual.minX - expected.minX) < 0.00000001
            && abs(actual.minY - expected.minY) < 0.00000001
            && abs(actual.width - expected.width) < 0.00000001
            && abs(actual.height - expected.height) < 0.00000001
    }

    /// Yields the main actor until `condition` holds; past the deadline a task that never ran fails the test instead of spinning it forever.
    private func yielding(until condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(10)
        while !condition(), ContinuousClock.now < deadline {
            await Task.yield()
        }
        return condition()
    }

    @Test("A large library shares its identity lookup across frames and presentation updates")
    func cardLookupStaysColdAcrossFrames() throws {
        let model = makeModel()
        model.shelfItems = (0 ..< 512).map {
            StageCard(id: "card-\($0)", title: "Card \($0)", metaLine: "Meta", thumbnail: nil, nowPlaying: nil, isDraggable: true)
        }
        let view = EditDeskStageView(model: model)
        defer { view.detach() }
        view.frame = CGRect(origin: .zero, size: StageGeometry.designWindow)
        view.layoutSubtreeIfNeeded()
        model.setProgress(1, animated: false)
        model.report(hoveredCard: "card-511")
        let rebuilds = view.debugCardLookupRebuildCount
        #expect(rebuilds == 1)

        for _ in 0 ..< 120 {
            view.advance(dt: 1.0 / 60)
            #expect(view.debugHoveredCardIndex == 511)
        }
        for _ in 0 ..< 8 {
            view.needsLayout = true
            view.layoutSubtreeIfNeeded()
        }
        model.shelfItems[0].title = "Updated title"
        view.needsLayout = true
        view.layoutSubtreeIfNeeded()
        #expect(try #require(view.cardLayers["card-0"]).card?.title == "Updated title")
        #expect(view.debugCardLookupRebuildCount == rebuilds)
    }

    @Test("Emptying the shelf reports empty visible ranges instead of keeping the old ones")
    func emptiedShelfReportsEmptyRanges() {
        let model = makeModel()
        let view = EditDeskStageView(model: model)
        defer { view.detach() }
        view.frame = CGRect(origin: .zero, size: StageGeometry.designWindow)
        view.layoutSubtreeIfNeeded()
        model.setProgress(1, animated: false)
        view.advance(dt: 1.0 / 60)
        #expect(!model.visibleShelfRange.isEmpty)

        model.shelfItems = []
        view.needsLayout = true
        view.layoutSubtreeIfNeeded()
        view.advance(dt: 1.0 / 60)
        #expect(model.visibleShelfRange.isEmpty, "the stage left \(model.visibleShelfRange) reported for an empty shelf")
        #expect(model.visibleGridRange.isEmpty)
    }

    @Test("⌥-click on a shelf card asks to apply it; a plain click still opens it", .timeLimit(.minutes(1)))
    func optionClickAppliesTheCard() async throws {
        let model = makeModel()
        let view = EditDeskStageView(model: model)
        defer { view.detach() }
        view.frame = CGRect(origin: .zero, size: StageGeometry.designWindow)
        model.setProgress(1, animated: false)
        var events = model.events.makeAsyncIterator()
        #expect(await events.next() == .snapped(1))
        let frame = StageGeometry.hitRect(
            StageGeometry.cardPlacement(
                style: model.shelfStyle, index: 3, count: 14, progress: 1, focus: 0, windowSize: view.bounds.size
            ),
            style: model.shelfStyle
        )
        let point = CGPoint(x: frame.minX + 8, y: frame.midY)
        try #require(view.cardIndex(at: point) == 3)
        try view.mouseDown(with: mouse(.leftMouseDown, at: point, in: view, modifiers: .option))
        try view.mouseUp(with: mouse(.leftMouseUp, at: point, in: view, modifiers: .option))
        // Bound first: an awaited operand is not printed when the expectation fails.
        let optionClick = await events.next()
        #expect(optionClick == .cardApplyRequested("card-3"))
        try view.mouseDown(with: mouse(.leftMouseDown, at: point, in: view))
        try view.mouseUp(with: mouse(.leftMouseUp, at: point, in: view))
        let plainClick = await events.next()
        #expect(plainClick == .cardTapped("card-3"))
    }

    @Test("A swipe the stage started keeps its end once the grid is under the pointer, so it lands instead of freezing")
    func stageKeepsTheSwipeItStarted() throws {
        let model = makeModel()
        model.reduceMotion = false
        let view = EditDeskStageView(model: model)
        defer { view.detach() }
        view.frame = CGRect(origin: .zero, size: StageGeometry.designWindow)
        view.layoutSubtreeIfNeeded()
        model.setProgress(1, animated: false)
        // AppKit hands the start of the swipe to the stage…
        try view.scrollWheel(with: scroll(phase: .began))
        for _ in 0 ..< 4 {
            try view.scrollWheel(with: scroll(y: -80, phase: .changed))
        }
        try #require(model.progress > StageGeometry.libraryHandoffProgress, Comment(rawValue: "the swipe only reached \(model.progress)"))
        // …and the rest to whatever is under the pointer by then, which only the monitor still sees.
        #expect(try view.forwardGridScroll(scroll(y: -20, phase: .changed)) == nil, "the rest of the swipe left the stage")
        #expect(try view.forwardGridScroll(scroll(phase: .ended)) == nil, "the release left the stage")
        for _ in 0 ..< 480 {
            view.advance(dt: 1 / 120)
        }
        #expect(
            model.progress == 2 && model.snappedIndex == 2,
            Comment(rawValue: "stuck at \(model.progress), last snapped to \(model.snappedIndex)")
        )
    }

    @Test("Reduced-motion fly and return finish synchronously and restore content ownership")
    func reducedMotionFlight() async throws {
        let model = makeModel()
        let view = EditDeskStageView(model: model)
        defer { view.detach() }
        view.frame = CGRect(origin: .zero, size: StageGeometry.designWindow)
        view.layoutSubtreeIfNeeded()
        let shell = try #require(view.displayLayers[1])
        let original = shell.content.frame
        #expect(shell.content.cornerCurve == .continuous)
        #expect(shell.content.cornerRadius == 3)
        model.setTileConcealed(display: 1, true)
        #expect(shell.content.opacity == 1)
        #expect(shell.content.superlayer === shell.layer)
        #expect(sameRect(shell.content.frame, original))
        let destination = CGRect(x: 100, y: 100, width: 800, height: 450)
        await model.flyTile(display: 1, to: destination)
        let flightLayer = try #require(shell.content.superlayer)
        #expect(flightLayer !== shell.layer)
        #expect(shell.content.cornerRadius == 12)
        #expect(shell.content.cornerCurve == .continuous)
        model.setTileConcealed(display: 1, true)
        expectFlightContent(shell, on: flightLayer, at: destination, opacity: 0)
        #expect(!view.debugNeedsDisplayLink)
        model.setTileConcealed(display: 1, false)
        expectFlightContent(shell, on: flightLayer, at: destination, opacity: 1)
        model.setTileConcealed(display: 1, true)
        await model.returnTile(display: 1)
        #expect(shell.content.opacity == 1)
        #expect(shell.content.superlayer === shell.layer)
        #expect(sameRect(shell.content.frame, original))
        #expect(shell.content.cornerRadius == 3)
        #expect(flightLayer.sublayers?.isEmpty != false)
    }

    private func expectFlightContent(_ shell: DisplayShellLayer, on layer: CALayer, at frame: CGRect, opacity: Float) {
        #expect(shell.content.opacity == opacity)
        #expect(shell.content.animation(forKey: "opacity") == nil)
        #expect(shell.content.superlayer === layer)
        #expect(sameRect(shell.content.frame, frame))
    }

    @Test("Unplug, detach and window removal restore concealed content and release an awaiting flight", arguments: ["unplug", "detach", "window"])
    func interruptedFlightRestoresOwnership(exit: String) async throws {
        let model = makeModel()
        model.reduceMotion = false
        let view = EditDeskStageView(model: model)
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: StageGeometry.designWindow), styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = view
        defer {
            view.detach()
            window.contentView = nil
        }
        try #require(window.screen != nil)
        view.layoutSubtreeIfNeeded()
        let shell = try #require(view.displayLayers[1])
        let original = shell.content.frame
        let flight = Task { await model.flyTile(display: 1, to: CGRect(x: 100, y: 100, width: 800, height: 450)) }
        try #require(await yielding(until: { shell.content.superlayer !== shell.layer }), "the flight never took off")
        let flightLayer = try #require(shell.content.superlayer)
        #expect(!view.debugSpringsSettled)
        model.setTileConcealed(display: 1, true)
        switch exit {
        case "unplug":
            model.displays.removeFirst()
            view.needsLayout = true
            view.layoutSubtreeIfNeeded()
            #expect(view.displayLayers[1] == nil)
        case "detach":
            view.detach()
            #expect(model.engine == nil)
        default:
            window.contentView = nil
        }
        await flight.value
        #expect(shell.content.superlayer === shell.layer)
        #expect(shell.content.opacity == 1)
        #expect(sameRect(shell.content.frame, original))
        #expect(flightLayer.sublayers?.isEmpty != false)
        view.setTileConcealed(display: 1, true)
        #expect(shell.content.opacity == 1, "the exit must also drop the flight")
    }

    @Test("A covered stage passes clicks, hover and scroll through to the display editor")
    func blockedStageDoesNotSwallowEditorInput() {
        let model = makeModel()
        let view = EditDeskStageView(model: model)
        view.frame = CGRect(origin: .zero, size: StageGeometry.designWindow)
        view.layoutSubtreeIfNeeded()
        model.interactionBlocked = true
        for point in [CGPoint(x: 1100, y: 28), CGPoint(x: 400, y: 300)] {
            #expect(!view.ownsPoint(point, clicking: true))
            #expect(!view.ownsPoint(point, clicking: false))
            #expect(view.hitTest(point) == nil)
        }
        model.interactionBlocked = false
        #expect(view.ownsPoint(CGPoint(x: 400, y: 300), clicking: false))
    }

    private func key(_ code: UInt16) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
            context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code
        ))
    }

    /// `phase` rides the CGEvent field `NSEvent.phase` is built from; without one the event is a
    /// mouse wheel, which is what the stage reads as `.changed`.
    private func scroll(
        x: Int32 = 0, y: Int32 = 0, phase: CGScrollPhase? = nil, momentum: CGMomentumScrollPhase? = nil
    ) throws -> NSEvent {
        let event = try #require(CGEvent(
            scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: y, wheel2: x, wheel3: 0
        ))
        if let phase {
            event.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase.rawValue))
        }
        if let momentum {
            event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: Int64(momentum.rawValue))
        }
        return try #require(NSEvent(cgEvent: event))
    }

    private func mouse(
        _ type: NSEvent.EventType, at point: CGPoint, in view: EditDeskStageView, modifiers: NSEvent.ModifierFlags = []
    ) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(
            with: type, location: view.convert(point, to: nil), modifierFlags: modifiers, timestamp: 0,
            windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ))
    }

    @Test(
        "A Finder file over a display lights it, a drop emits filesDropped, a covered stage neither registers nor targets",
        .timeLimit(.minutes(1))
    )
    func finderFileDropTargetsTheDisplayUnderIt() async throws {
        let model = makeModel()
        let view = EditDeskStageView(model: model)
        defer { view.detach() }
        view.frame = CGRect(origin: .zero, size: StageGeometry.designWindow)
        view.layoutSubtreeIfNeeded()
        #expect(view.registeredDraggedTypes.contains(.fileURL))
        // Display 2 is the empty one: a screen with no wallpaper takes a file as well.
        let root = try #require(view.layer)
        let shell = try #require(view.displayLayers[2])
        let point = shell.layer.convert(CGPoint(x: shell.layer.bounds.midX, y: shell.layer.bounds.midY), to: root)
        #expect(view.trackFileDrag(at: point) == .display(2))
        #expect(model.dropTarget == 2)
        #expect(view.trackFileDrag(at: CGPoint(x: 4, y: 4)) == nil, "off the displays nothing lights")
        #expect(model.dropTarget == nil)
        let file = URL(fileURLWithPath: "/private/tmp/loomscreen-drop/clip.mp4")
        let accepted = view.acceptFileDrop([file], at: point)
        #expect(accepted)
        if accepted {
            var events = model.events.makeAsyncIterator()
            #expect(await events.next() == .filesDropped([file], onto: 2))
        }
        #expect(model.dropTarget == nil)

        model.interactionBlocked = true
        view.needsLayout = true
        view.layoutSubtreeIfNeeded()
        #expect(view.registeredDraggedTypes.isEmpty, "a covered stage would take the detail page's drops")
        #expect(view.trackFileDrag(at: point) == nil)
        #expect(!view.acceptFileDrop([file], at: point))
    }

    @Test("Esc cancels a drag first, then returns the shelf and the library to the overview", .timeLimit(.minutes(1)))
    func escapeStepsBackOneLevel() async throws {
        let model = makeModel()
        let view = EditDeskStageView(model: model)
        defer { view.detach() }
        view.frame = CGRect(origin: .zero, size: StageGeometry.designWindow)
        view.layoutSubtreeIfNeeded()
        var events = model.events.makeAsyncIterator()
        #expect(!view.escape(), "at rest there is nothing to leave")
        model.setProgress(1, animated: false)
        let placement = StageGeometry.cardPlacement(
            style: model.shelfStyle, index: 5, count: 14, progress: 1, focus: 0, windowSize: view.bounds.size
        )
        let hit = StageGeometry.hitRect(placement, style: model.shelfStyle)
        let point = CGPoint(x: hit.minX + 8, y: hit.midY)
        try view.mouseDown(with: mouse(.leftMouseDown, at: point, in: view))
        try view.mouseDragged(with: mouse(.leftMouseDragged, at: CGPoint(x: point.x + 20, y: point.y - 20), in: view))
        #expect(view.debugDragging)
        try view.keyDown(with: key(53))
        #expect(!view.debugDragging)
        #expect(model.progress == 1, "the first Esc only drops the card")
        #expect(view.escape())
        #expect(model.progress == 0)
        model.setProgress(2, animated: false)
        #expect(view.escape())
        #expect(model.progress == 0)
        // The host turns the snap back to 0 into the home page; read up to a marker so a missing snap cannot hang.
        model.emit(.cardTapped("end"))
        var seen: [StageEvent] = []
        while let event = await events.next(), event != .cardTapped("end") {
            seen.append(event)
        }
        #expect(seen == [.snapped(1), .dropCancelled(card: "card-5"), .snapped(0), .snapped(2), .snapped(0)])
    }

    private func screenCentre(_ id: StageDisplay.ID, in view: EditDeskStageView) throws -> CGPoint {
        let shell = try #require(view.displayLayers[id])
        let layer = try #require(view.layer)
        return shell.content.convert(
            CGPoint(x: shell.content.bounds.midX, y: shell.content.bounds.midY), to: layer
        )
    }

    @Test("Disconnecting a display being dragged cancels the drop and clears the destination", .timeLimit(.minutes(1)))
    func disconnectedDragClearsItsDestination() async throws {
        let model = makeModel()
        let view = EditDeskStageView(model: model)
        defer { view.detach() }
        view.frame = CGRect(origin: .zero, size: StageGeometry.designWindow)
        view.layoutSubtreeIfNeeded()
        let source = try screenCentre(1, in: view)
        let target = try screenCentre(2, in: view)
        try view.mouseDown(with: mouse(.leftMouseDown, at: source, in: view))
        try view.mouseDragged(with: mouse(.leftMouseDragged, at: target, in: view))
        try #require(view.debugDragging && model.dropTarget == 2)

        model.displays.removeFirst()
        await Task.yield()
        view.layoutSubtreeIfNeeded()
        #expect(!view.debugDragging)
        #expect(model.dropTarget == nil, "the disconnected source left the surviving display highlighted")
    }

    @Test("Card actions retain identity and shelf arrows move a visible focus ring, except during drag or grid focus")
    func cardAccessibilityAndKeyboardFocus() async throws {
        let model = makeModel()
        let view = EditDeskStageView(model: model)
        defer { view.detach() }
        view.frame = CGRect(origin: .zero, size: StageGeometry.designWindow)
        view.layoutSubtreeIfNeeded()
        model.setProgress(1, animated: false)
        var events = model.events.makeAsyncIterator()
        #expect(await events.next() == .snapped(1))
        let children = try #require(view.accessibilityChildren() as? [NSAccessibilityElement])
        let card = try #require(children.first { $0.accessibilityLabel() == "Card 1 Meta" })
        let actions = try #require(card.accessibilityCustomActions())
        #expect(actions.map(\.name) == [String(localized: "Apply", bundle: .appLanguage), String(localized: "Preview", bundle: .appLanguage)])
        try #require(actions[0].handler?() == true)
        #expect(await events.next() == .cardApplyRequested("card-1"))
        try #require(actions[1].handler?() == true)
        #expect(await events.next() == .cardTapped("card-1"))
        try expectCardKeyboardFocus(view, model: model, card: card)
    }

    private func expectCardKeyboardFocus(_ view: EditDeskStageView, model: EditDeskStageModel, card: NSAccessibilityElement) throws {
        try view.keyDown(with: key(124))
        #expect(view.debugFocusedCardIndex == 0)
        try view.keyDown(with: key(124))
        #expect(view.debugFocusedCardIndex == 1)
        let focusedTile = try #require(view.cardLayers["card-1"])
        #expect(view.debugFocusRing.superlayer === focusedTile.face)
        #expect(view.debugFocusRing.frame == focusedTile.face.bounds)
        #expect(card.isAccessibilityFocused())
        try view.keyDown(with: key(123))
        #expect(view.debugFocusedCardIndex == 0)
        try view.keyDown(with: key(124))
        model.shelfItems.swapAt(1, 2)
        view.needsLayout = true
        view.layoutSubtreeIfNeeded()
        #expect(view.debugFocusedCardIndex == 2)
        let reordered = try #require(view.accessibilityChildren() as? [NSAccessibilityElement])
        #expect(reordered.first { $0.accessibilityLabel() == "Card 1 Meta" } === card)
        try expectArrowsIgnoredOffTheShelfAndDuringDrag(view, model)
    }

    /// Kept out of `cardAccessibilityAndKeyboardFocus`: inline, it slows that body's type-check past the 300 ms warning in a full build.
    private func expectArrowsIgnoredOffTheShelfAndDuringDrag(_ view: EditDeskStageView, _ model: EditDeskStageModel) throws {
        model.setProgress(2, animated: false)
        try view.keyDown(with: key(124))
        #expect(view.debugFocusedCardIndex == 2)
        #expect(view.debugFocusRingFrame == nil)
        #expect(view.accessibilityChildren()?.isEmpty == true)
        model.setProgress(0, animated: false)
        try view.keyDown(with: key(123))
        #expect(view.debugFocusedCardIndex == 2)
        model.setProgress(1, animated: false)
        let hit = StageGeometry.hitRect(StageGeometry.cardPlacement(
            style: model.shelfStyle, index: 3, count: 14, progress: 1, focus: 0, windowSize: view.bounds.size
        ), style: model.shelfStyle)
        let point = CGPoint(x: hit.minX + 8, y: hit.midY)
        try view.mouseDown(with: mouse(.leftMouseDown, at: point, in: view))
        #expect(view.debugFocusedCardIndex == 3)
        try view.mouseDragged(with: mouse(.leftMouseDragged, at: CGPoint(x: point.x + 20, y: point.y - 20), in: view))
        try view.keyDown(with: key(124))
        try view.keyDown(with: key(126))
        #expect(view.debugFocusedCardIndex == 3)
        #expect(model.progress == 1)
    }

    @Test("Return, Enter and Space open the card the focus ring is on", .timeLimit(.minutes(1)))
    func returnAndSpaceActivateTheFocusedCard() async throws {
        let model = makeModel()
        let view = EditDeskStageView(model: model)
        defer { view.detach() }
        view.frame = CGRect(origin: .zero, size: StageGeometry.designWindow)
        view.layoutSubtreeIfNeeded()
        model.setProgress(1, animated: false)
        var events = model.events.makeAsyncIterator()
        #expect(await events.next() == .snapped(1))
        try view.keyDown(with: key(124))
        #expect(view.debugFocusedCardIndex == 0)
        try view.keyDown(with: key(36))
        #expect(await events.next() == .cardTapped("card-0"))
        try view.keyDown(with: key(124))
        try view.keyDown(with: key(49))
        #expect(await events.next() == .cardTapped("card-1"))
        try view.keyDown(with: key(76))
        #expect(await events.next() == .cardTapped("card-1"))
        // The arrows' own conditions, so the grid and the hidden shelf both refuse. Each refusal is
        // read through a snap that follows it: a leaked tap comes out of the stream ahead of it, and
        // a silent stream would otherwise be indistinguishable from a passing test.
        model.setProgress(2, animated: false)
        #expect(await events.next() == .snapped(2))
        try view.keyDown(with: key(36))
        model.setProgress(0, animated: false)
        #expect(await events.next() == .snapped(0), "the grid must not take Return")
        try view.keyDown(with: key(49))
        model.setProgress(1, animated: false)
        #expect(await events.next() == .snapped(1), "a hidden shelf must not take Space")
    }

    private func palette(_ appearance: NSAppearance.Name = .darkAqua, increasedContrast: Bool = false) -> StagePalette {
        StagePalette(appearance: NSAppearance(named: appearance)!, increasedContrast: increasedContrast)
    }

    /// The face's corners taken through what `ShelfCardLayer` set on its layers — anchor, position,
    /// face transform and the host's perspective about its own centre — in stage space, at unit
    /// points (0,0), (1,0), (0,1), (1,1).
    private func drawnCorners(_ tile: ShelfCardLayer) -> [CGPoint] {
        let size = tile.face.bounds.size
        return [CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 0), CGPoint(x: 0, y: 1), CGPoint(x: 1, y: 1)].map {
            drawnPoint(tile, CGPoint(x: $0.x * size.width, y: $0.y * size.height))
        }
    }

    /// `point`, in the face's own coordinates, taken to stage space the same way.
    private func drawnPoint(_ tile: ShelfCardLayer, _ point: CGPoint) -> CGPoint {
        let face = tile.face
        let host = tile.layer
        let t = face.transform
        let p = host.sublayerTransform
        let centre = CGPoint(x: host.bounds.midX, y: host.bounds.midY)
        // Row vectors, as Core Animation multiplies them.
        let x = point.x - face.anchorPoint.x * face.bounds.width
        let y = point.y - face.anchorPoint.y * face.bounds.height
        let fw = x * t.m14 + y * t.m24 + t.m44
        let hx = face.position.x + (x * t.m11 + y * t.m21 + t.m41) / fw - centre.x
        let hy = face.position.y + (x * t.m12 + y * t.m22 + t.m42) / fw - centre.y
        let hz = (x * t.m13 + y * t.m23 + t.m43) / fw
        let pw = hx * p.m14 + hy * p.m24 + hz * p.m34 + p.m44
        return CGPoint(
            x: host.frame.minX + centre.x + (hx * p.m11 + hy * p.m21 + hz * p.m31 + p.m41) / pw,
            y: host.frame.minY + centre.y + (hx * p.m12 + hy * p.m22 + hz * p.m32 + p.m42) / pw
        )
    }

    @Test("The centred styles' hit shapes are the corners their layers actually draw", arguments: [
        ShelfStyle.facingIn, .fan, .focusRow,
    ])
    func hitRectsMatchTheDrawnCorners(style: ShelfStyle) {
        let tile = ShelfCardLayer()
        tile.update(
            card: StageCard(id: "a", title: "A", metaLine: "", thumbnail: nil, nowPlaying: nil, isDraggable: true),
            palette: palette()
        )
        for focus in [6.0, 6.4] {
            for index in [2, 4, 5, 6, 7, 9] {
                let placement = StageGeometry.cardPlacement(
                    style: style, index: index, count: 13, progress: 1, focus: focus, windowSize: StageGeometry.designWindow
                )
                for hover in [0.0, 0.5, 1] {
                    tile.hover.jump(to: hover)
                    tile.place(placement, style: style, gridMix: 0, dragged: false, reduceMotion: false)
                    let corners = drawnCorners(tile)
                    let xs = corners.map(\.x)
                    let ys = corners.map(\.y)
                    let hit = tile.hitRect
                    let label = "\(style) card \(index), focus \(focus), hover \(hover): hit \(hit), drawn \(corners)"
                    #expect(
                        abs(hit.minX - (xs.min() ?? 0)) < 0.01 && abs(hit.maxX - (xs.max() ?? 0)) < 0.01
                            && abs(hit.minY - (ys.min() ?? 0)) < 0.01 && abs(hit.maxY - (ys.max() ?? 0)) < 0.01,
                        Comment(rawValue: label)
                    )
                    // Only a card turned in the plane is a rectangle on screen, so only there does the
                    // shape have to match corner for corner.
                    if style == .fan {
                        let turned = zip(tile.hitShape.corners, corners).map { hypot($0.x - $1.x, $0.y - $1.y) }
                        #expect(turned.allSatisfy { $0 < 0.01 }, Comment(rawValue: "\(label), shape \(tile.hitShape.corners)"))
                    }
                }
            }
        }
    }

    /// A point given in fan card `index`'s own unturned frame, relative to its centre, in stage space.
    private func point(onFanCard index: Int, x: CGFloat, y: CGFloat, focus: Double, in view: EditDeskStageView) -> CGPoint {
        let card = StageGeometry.cardPlacement(
            style: .fan, index: index, count: 14, progress: 1, focus: focus, windowSize: view.bounds.size
        )
        let turn = card.rotationZDegrees * .pi / 180
        return CGPoint(
            x: card.frame.midX + x * cos(turn) - y * sin(turn), y: card.frame.midY + x * sin(turn) + y * cos(turn)
        )
    }

    @Test("Grid handoff stays within half a point after reversing a flight", arguments: [60.0, 120.0])
    func gridTakesOverWhenTheCardsHaveLanded(hz: Double) throws {
        let model = makeModel()
        model.reduceMotion = false
        let view = EditDeskStageView(model: model)
        defer { view.detach() }
        view.frame = CGRect(origin: .zero, size: StageGeometry.designWindow)
        view.layoutSubtreeIfNeeded()
        model.setProgress(1, animated: false)
        model.setProgress(2, animated: true)
        for _ in 0 ..< Int(hz / 8) {
            view.advance(dt: 1 / hz)
        }
        let frames = view.cardLayers.mapValues(\.frame)
        model.setProgress(1, animated: true)
        for (id, frame) in frames {
            #expect(view.cardLayers[id]?.frame == frame)
        }
        for _ in 0 ..< Int(hz / 15) {
            view.advance(dt: 1 / hz)
        }
        model.setProgress(2, animated: true)
        var elapsed = 0.0
        while model.snappedIndex != 2, elapsed < 4 {
            view.advance(dt: 1 / hz)
            elapsed += 1 / hz
        }
        try #require(model.snappedIndex == 2)
        #expect(elapsed < 0.7, Comment(rawValue: "the grid waited \(elapsed)s after the release"))
        let atHandover = Dictionary(uniqueKeysWithValues: view.cardLayers.map { ($0.key, $0.value.frame) })
        for _ in 0 ..< Int(hz * 2) {
            view.advance(dt: 1 / hz)
        }
        for (id, frame) in atHandover {
            let settled = try #require(view.cardLayers[id]).frame
            let moved = max(abs(settled.minX - frame.minX), abs(settled.minY - frame.minY), abs(settled.width - frame.width))
            #expect(moved <= 0.5, Comment(rawValue: "\(id) moved \(moved)pt under the grid after the handover"))
        }
    }

    @Test("VoiceOver reaches both entry points on an empty display, and a wallpapered one offers only Clear Wallpaper")
    func emptyScreenAccessibilityActions() async throws {
        let model = makeModel()
        let view = EditDeskStageView(model: model)
        defer { view.detach() }
        view.frame = CGRect(origin: .zero, size: StageGeometry.designWindow)
        view.layoutSubtreeIfNeeded()
        let children = try #require(view.accessibilityChildren())
        let empty = try #require(children.first { ($0 as? NSAccessibilityElement)?.accessibilityLabel()?.hasPrefix("Builtin") == true })
        let filled = try #require(children.first { ($0 as? NSAccessibilityElement)?.accessibilityLabel()?.hasPrefix("External") == true })
        let actions = try #require((empty as? NSAccessibilityElement)?.accessibilityCustomActions())
        #expect(actions.map(\.name) == [
            String(localized: "Choose File", bundle: .appLanguage),
            String(localized: "Paste URL", bundle: .appLanguage),
        ])
        #expect((filled as? NSAccessibilityElement)?.accessibilityCustomActions()?.map(\.name) == [
            String(localized: "Clear Wallpaper", bundle: .appLanguage),
        ])
        var events = model.events.makeAsyncIterator()
        #expect(actions[1].handler?() == true)
        #expect(await events.next() == .emptyActionTapped(2, .pasteURL))
    }

    @Test("VoiceOver offers each transport button the display can use, and runs it as a click would", .timeLimit(.minutes(1)))
    func playbackAccessibilityActionsFollowCapability() async throws {
        let model = makeModel()
        model.displays[0].showsPlaylistControls = true
        model.displays[0].canChangePlaylistEntry = true
        model.displays[0].canTogglePlayback = true
        model.displays[0].intendsToPlay = true
        let view = EditDeskStageView(model: model)
        defer { view.detach() }
        view.frame = CGRect(origin: .zero, size: StageGeometry.designWindow)
        view.layoutSubtreeIfNeeded()
        func actions() throws -> [NSAccessibilityCustomAction] {
            let children = try #require(view.accessibilityChildren() as? [NSAccessibilityElement])
            let display = try #require(children.first { $0.accessibilityLabel()?.hasPrefix("External") == true })
            return display.accessibilityCustomActions() ?? []
        }
        let offered = try actions()
        #expect(offered.map(\.name) == [
            String(localized: "Previous Wallpaper", bundle: .appLanguage),
            String(localized: "Pause", bundle: .appLanguage),
            String(localized: "Next Wallpaper", bundle: .appLanguage),
            String(localized: "Clear Wallpaper", bundle: .appLanguage),
        ])
        var events = model.events.makeAsyncIterator()
        for (action, expected) in zip(offered, [StagePlaybackAction.previous, .toggle, .next]) {
            try #require(action.handler?() == true)
            #expect(await events.next() == .playbackTapped(1, expected))
        }
        try #require(offered[3].handler?() == true)
        #expect(await events.next() == .clearWallpaperTapped(1))
        // Control: all three transport buttons still drawn, but dimmed, so only Clear Wallpaper is offered.
        model.displays[0].canChangePlaylistEntry = false
        model.displays[0].canTogglePlayback = false
        view.needsLayout = true
        view.layoutSubtreeIfNeeded()
        #expect(try actions().map(\.name) == [String(localized: "Clear Wallpaper", bundle: .appLanguage)])
    }
}
