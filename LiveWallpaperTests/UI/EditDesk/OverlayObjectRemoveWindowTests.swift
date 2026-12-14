import AppKit
@testable import LiveWallpaper
import LiveWallpaperCore
import SwiftUI
import Testing

/// The canvas objects' corner remove button, clicked with real mouse events in a window parked off screen.
/// The canvas draws the 1728×1117 board at half size, so one board point is half a window point.
@Suite("Overlay object remove button in a window", .serialized)
@MainActor
struct OverlayObjectRemoveWindowTests {
    enum Object: CaseIterable, Sendable {
        case widget, clock, music
    }

    enum Path: CaseIterable, Sendable {
        case removeButton, voiceOver
    }

    @Test("The corner button and the accessible Remove action update the selected object",
          .timeLimit(.minutes(1)), arguments: Object.allCases, Path.allCases)
    func removes(_ object: Object, _ path: Path) async throws {
        let fixture = try RemoveWindowFixture(
            overlay: object == .widget ? RemoveWindowFixture.widget : RemoveWindowFixture.layers, variant: "\(object).\(path)"
        )
        defer { fixture.close() }
        let selection = try fixture.selection(object)
        fixture.session.select(selection)
        switch path {
        case .removeButton:
            await fixture.click(board: fixture.button(corner: fixture.corner(of: selection)))
        case .voiceOver:
            let action = try await fixture.requireRemoveAction(object)
            try #require(action.handler?() == true)
        }
        if object == .widget {
            try #require(await fixture.settle { fixture.store.snapshot.overlay.board.widgets.isEmpty }, "the removal never reached the store")
            #expect(fixture.session.interaction.placements.isEmpty)
            #expect(fixture.stack.undoSteps.map(\.action) == [.removeWidget])
            #expect(fixture.notices == [RemoveWindowFixture.widgetRemoved])
        } else {
            try #require(await fixture.settle { !fixture.isOn(selection, in: fixture.session.overlay) })
            #expect(fixture.store.snapshot.overlay.clock.enabled == (selection != .clock))
            #expect(fixture.store.snapshot.overlay.music.enabled == (selection != .music))
        }
    }

    @Test("With the session inactive, neither the corner button nor VoiceOver's Remove changes anything",
          .timeLimit(.minutes(1)), arguments: Object.allCases, Path.allCases)
    func inactiveSessionKeepsObjects(_ object: Object, _ path: Path) async throws {
        let overlay = object == .widget ? RemoveWindowFixture.widget : RemoveWindowFixture.layers
        let fixture = try RemoveWindowFixture(overlay: overlay, editing: path == .voiceOver, variant: "\(object).\(path)")
        defer { fixture.close() }
        let selection = try fixture.selection(object)
        fixture.session.select(selection)
        switch path {
        case .removeButton:
            await fixture.click(board: fixture.button(corner: fixture.corner(of: selection)))
        case .voiceOver:
            let action = try await fixture.requireRemoveAction(object)
            let invoke = try #require(action.handler)
            fixture.session.transition(to: fixture.store.identity, store: fixture.store, editing: false)
            fixture.window.contentView?.layoutSubtreeIfNeeded()
            _ = invoke()
            _ = fixture.removeAction(object)?.handler?()
        }
        // Past the canvas's debounced board write.
        try await Task.sleep(for: .milliseconds(400))
        #expect(fixture.store.snapshot.overlay == overlay)
        #expect(fixture.session.overlay == overlay)
        #expect(fixture.session.interaction.placements.map(\.id) == overlay.board.widgets.map(\.id))
        #expect(fixture.stack.undoSteps.isEmpty && fixture.notices.isEmpty)
    }
}

@MainActor
private final class RemoveWindowFixture {
    private static let logicalSize = CGSize(width: 1728, height: 1117)
    private static let scale: CGFloat = 0.5
    let store: RemoveWindowStore
    let session: OverlayEditorSession
    private let suite: TestScratch.DefaultsSuite
    let stack: EditDeskUndoStack
    private(set) var notices: [String] = []
    let window: NSWindow
    private let size = CGSize(width: logicalSize.width * scale, height: logicalSize.height * scale)

    static var widget: MonitorOverlayConfiguration {
        MonitorOverlayConfiguration(
            enabled: true, board: MonitorBoardConfiguration(widgets: [MonitorWidgetPlacement(kind: .cpu, size: .small, x: 0.3, y: 0.4)])
        )
    }

    static var layers: MonitorOverlayConfiguration {
        MonitorOverlayConfiguration(
            enabled: true, music: MusicOverlayConfiguration(enabled: true, x: 0.1, y: 0.1), clock: ClockOverlayConfiguration(enabled: true),
            board: MonitorBoardConfiguration(widgets: [])
        )
    }

    static var widgetRemoved: String {
        String(localized: "Widget removed", bundle: .appLanguage)
    }

    init(overlay: MonitorOverlayConfiguration, editing: Bool = true, variant: String, function: String = #function) throws {
        suite = try TestScratch.defaultsSuite(prefix: "OverlayObjectRemoveWindowTests.\(variant)", function: function)
        session = OverlayEditorSession(defaults: suite.defaults)
        store = RemoveWindowStore(overlay: overlay, logicalSize: Self.logicalSize)
        let manager = UndoTestManager()
        let bookmarks = BookmarkStore(persistence: InMemoryBookmarkPersistence())
        stack = EditDeskUndoStack(
            manager: manager, router: ApplyRouter(manager: manager, bookmarks: bookmarks, sceneCapable: true), bookmarks: bookmarks
        )
        session.transition(to: store.identity, store: store, editing: editing)
        // Wired as `DisplayDetailHost` wires it.
        let screen = manager.left
        session.onWidgetsRemoved = { [weak session, stack] removed in
            stack.recordRemoval(of: removed, from: screen) { session?.flushPendingEdits() }
        }
        window = ParkedTestWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: OverlayCanvas(session: session, cover: nil, size: size)
            .environment(\.accessibilityEnabled, true))
        host.frame = CGRect(origin: .zero, size: size)
        window.contentView = host
        window.parkOffScreen()
        // A click in a window that is not key only activates it and never reaches the button.
        window.makeKey()
        host.layoutSubtreeIfNeeded()
        stack.onRecord = { [weak self] text, _ in self?.notices.append(text) }
    }

    func close() {
        session.detach()
        window.orderOut(nil)
        window.contentView = nil
        window.close()
        suite.discard()
    }

    /// Polls for up to two seconds; a condition that stays false just waits it out.
    @discardableResult
    func settle(_ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + (condition() ? .zero : .seconds(2))
        for _ in 0 ..< 5 {
            try? await Task.sleep(for: .milliseconds(10))
        }
        while !condition(), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    var renderScale: CGFloat {
        Self.scale
    }

    func selection(_ object: OverlayObjectRemoveWindowTests.Object) throws -> OverlaySelection {
        switch object {
        case .widget: try .widget(#require(session.interaction.placements.first).id)
        case .clock: .clock
        case .music: .music
        }
    }

    func requireRemoveAction(_ object: OverlayObjectRemoveWindowTests.Object) async throws -> NSAccessibilityCustomAction {
        var action: NSAccessibilityCustomAction?
        _ = await settle {
            window.contentView?.layoutSubtreeIfNeeded()
            action = removeAction(object)
            return action != nil
        }
        return try #require(action, "No Remove action on the hosted \(object)")
    }

    func removeAction(_ object: OverlayObjectRemoveWindowTests.Object) -> NSAccessibilityCustomAction? {
        let language = AppLanguagePreference.current(in: .appScoped()).localizationBundle()
        let remove = String(localized: "Remove", bundle: language)
        let label: String? = switch object {
        case .clock: String(localized: "Drag to move the Clock layer", bundle: language)
        case .music: String(localized: "Drag to move the Music layer", bundle: language)
        case .widget: nil
        }
        func visit(_ node: AnyObject) -> NSAccessibilityCustomAction? {
            if label == nil || node.accessibilityLabel?() == label,
               let actions = node.accessibilityCustomActions?(),
               let action = actions.first(where: { $0.name == remove }) {
                return action
            }
            for child in node.accessibilityChildren?() ?? [] {
                if let remove = visit(child as AnyObject) {
                    return remove
                }
            }
            return nil
        }
        return window.contentView.flatMap { visit($0) }
    }

    func isOn(_ selection: OverlaySelection, in overlay: MonitorOverlayConfiguration) -> Bool {
        selection == .music ? overlay.music.enabled : overlay.clock.enabled
    }

    /// The top-right corner of the object as drawn, in board points.
    func corner(of selection: OverlaySelection) -> CGPoint {
        var rect = session.rect(for: selection)
        if case let .widget(id) = selection, let widget = session.interaction.placements.first(where: { $0.id == id }) {
            let geometry = session.interaction.geometry
            let footprint = session.interaction.footprint(for: widget)
            let origin = geometry.clampOrigin(session.interaction.pixelOrigin(for: widget), footprint: footprint)
            rect = geometry.renderRect(forRawRect: CGRect(origin: origin, size: footprint))
        }
        return CGPoint(x: rect.maxX, y: rect.minY)
    }

    /// The remove button's centre, in board points: 4pt on screen left of and below the object's top-right `corner`.
    func button(corner: CGPoint) -> CGPoint {
        CGPoint(x: corner.x - 4 / Self.scale, y: corner.y + 4 / Self.scale)
    }

    /// `point` is in board points with a top-left origin; window coordinates start bottom-left.
    func click(board point: CGPoint) async {
        // Commits a selection made just before the click, or the click lands on the object before its remove button is drawn.
        window.contentView?.layoutSubtreeIfNeeded()
        let location = NSPoint(x: point.x * Self.scale, y: size.height - point.y * Self.scale)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(
                with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            ) else {
                Issue.record("could not build a \(type) event")
                return
            }
            window.sendEvent(event)
            try? await Task.sleep(for: .milliseconds(20))
        }
    }
}

@MainActor
private final class RemoveWindowStore: OverlayEditorStore {
    let identity = OverlayEditorIdentity(displayID: 0xAD0D_0101, fingerprint: "object-remove-window")
    var snapshot: OverlayEditorSnapshot

    init(overlay: MonitorOverlayConfiguration, logicalSize: CGSize) {
        snapshot = OverlayEditorSnapshot(overlay: overlay, configuration: nil, logicalSize: logicalSize, safeArea: .none)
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
