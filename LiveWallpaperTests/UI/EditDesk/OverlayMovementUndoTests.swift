import CoreGraphics
import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import Testing

@Suite("Overlay movement undo through the editor and window history", .serialized)
@MainActor
struct OverlayMovementUndoTests {
    @Test("CPU drag commits one step; immediate Undo beats debounce, Redo restores only its position")
    func cpuDragUndoRedo() async throws {
        let rig = try MovementRig(#function)
        defer { rig.close() }
        let cpu = rig.cpu
        let other = rig.overlay.board.widgets[1]
        rig.session.select(.widget(cpu.id))
        let start = rig.session.interaction.pixelOrigin(for: cpu)
        rig.session.interaction.beginDrag(cpu.id, grabOffset: .zero)
        for offset in [30.0, 60, 120] {
            rig.session.interaction.updateDrag(pointInBoard: CGPoint(x: start.x + offset, y: start.y), bypassSnap: true)
            #expect(rig.stack.undoSteps.isEmpty, "Mouse-move frames must not be history entries")
        }
        rig.session.interaction.endDrag(bypassSnap: true)
        #expect(rig.stack.undoSteps.count == 1)
        let landed = try #require(rig.session.interaction.placements.first { $0.id == cpu.id })
        #expect(landed.x != cpu.x)
        let undone = await rig.stack.undo()
        #expect(undone?.restored == [rig.manager.left.name])
        #expect(rig.overlay.board.widgets.first { $0.id == cpu.id } == cpu)
        #expect(rig.overlay.board.widgets[1] == other)
        #expect(rig.session.interaction.placements.first { $0.id == cpu.id } == cpu)
        #expect(rig.session.selection == .widget(cpu.id))
        _ = await rig.stack.redo()
        #expect(rig.overlay.board.widgets.first { $0.id == cpu.id } == landed)
        #expect(rig.overlay.board.widgets[1] == other)
    }

    @Test("Undo restores only x/y, preserving later clock size/opacity and other object settings")
    func positionPatchPreservesStyle() async throws {
        let rig = try MovementRig(#function)
        defer { rig.close() }
        let before = rig.overlay.clock.x
        rig.session.select(.clock)
        rig.session.moveSelection(.right)
        var edited = rig.overlay
        edited.clock.width = 600
        edited.clock.opacity = 0.4
        edited.music.x = 0.7
        rig.manager.setMonitorOverlay(edited, for: rig.manager.left)
        _ = await rig.stack.undo()
        #expect(rig.overlay.clock.x == before)
        #expect(rig.overlay.clock.width == 600)
        #expect(rig.overlay.clock.opacity == 0.4)
        #expect(rig.overlay.music.x == 0.7)
        _ = await rig.stack.redo()
        #expect(rig.overlay.clock.width == 600 && rig.overlay.clock.opacity == 0.4)
    }

    @Test("An externally moved or absent object is skipped rather than overwritten or resurrected")
    func refusesChangedPosition() async throws {
        let rig = try MovementRig(#function)
        defer { rig.close() }
        rig.session.select(.clock)
        rig.session.moveSelection(.right)
        var edited = rig.overlay
        edited.clock.x = 0.1
        rig.manager.setMonitorOverlay(edited, for: rig.manager.left)
        let outcome = await rig.stack.undo()
        #expect(outcome?.skipped.first?.reason == .changedAfterward)
        #expect(rig.overlay.clock.x == 0.1)
        #expect(rig.stack.redoSteps.isEmpty)
        rig.session.refreshAppliedConfiguration()
        rig.session.moveSelection(.right)
        edited = rig.overlay
        edited.clock.enabled = false
        rig.manager.setMonitorOverlay(edited, for: rig.manager.left)
        let missing = await rig.stack.undo()
        #expect(missing?.skipped.first?.reason == .changedAfterward)
        #expect(!rig.overlay.clock.enabled)
    }
}

@MainActor
private final class MovementRig {
    let manager: UndoTestManager
    let cpu: MonitorWidgetPlacement
    let bookmarks: BookmarkStore
    let stack: EditDeskUndoStack
    let session: OverlayEditorSession
    let store: MovementStore
    let defaults: TestScratch.DefaultsSuite
    var overlay: MonitorOverlayConfiguration {
        manager.monitorOverlay(for: manager.left)
    }

    init(_ name: String) throws {
        let manager = UndoTestManager()
        let cpu = MonitorWidgetPlacement(kind: .cpu, size: .small, x: 0.1, y: 0.1)
        let defaults = try TestScratch.defaultsSuite(prefix: "LiveWallpaperTests.MovementUndo", function: name)
        let bookmarks = BookmarkStore(persistence: MovementBookmarks())
        let stack = EditDeskUndoStack(manager: manager,
                                      router: ApplyRouter(manager: manager, bookmarks: bookmarks, sceneCapable: true), bookmarks: bookmarks)
        let store = MovementStore(manager: manager)
        manager.setMonitorOverlay(MonitorOverlayConfiguration(enabled: true,
                                                              music: MusicOverlayConfiguration(enabled: true, x: 0.1, y: 0.7),
                                                              clock: ClockOverlayConfiguration(enabled: true),
                                                              board: MonitorBoardConfiguration(widgets: [cpu,
                                                                                                         MonitorWidgetPlacement(kind: .gpu, size: .small, x: 0.65, y: 0.1)])), for: manager.left)
        let session = OverlayEditorSession(defaults: defaults.defaults)
        session.transition(to: store.identity, store: store, editing: true)
        stack.overlayEditor = session
        self.manager = manager
        self.cpu = cpu
        self.defaults = defaults
        self.bookmarks = bookmarks
        self.stack = stack
        self.store = store
        self.session = session
        let screen = manager.left
        session.onObjectMoved = { [weak session] identity, move in
            guard identity.fingerprint == screen.displayFingerprint else { return }
            stack.recordMove(move, from: screen) { session?.flushPendingEdits() }
        }
        session.onWidgetsRemoved = { [weak session] removed in
            stack.recordRemoval(of: removed, from: screen) { session?.flushPendingEdits() }
        }
    }

    func close() {
        session.detach(); defaults.discard()
    }
}

@MainActor
private final class MovementStore: OverlayEditorStore {
    let manager: UndoTestManager
    init(manager: UndoTestManager) {
        self.manager = manager
    }

    var identity: OverlayEditorIdentity {
        OverlayEditorIdentity(displayID: manager.left.id, fingerprint: manager.left.displayFingerprint)
    }

    var displays: [OverlayEditorIdentity] {
        [identity]
    }

    func read(_ identity: OverlayEditorIdentity) -> OverlayEditorSnapshot? {
        guard identity == self.identity else { return nil }
        return OverlayEditorSnapshot(overlay: manager.monitorOverlay(for: manager.left),
                                     configuration: manager.getConfiguration(for: manager.left),
                                     logicalSize: CGSize(width: 1920, height: 1080), safeArea: .none,
                                     weather: manager.weatherOverlay(for: manager.left))
    }

    func writeBoard(_ board: MonitorBoardConfiguration, for _: OverlayEditorIdentity) {
        manager.setMonitorOverlayBoard(board, for: manager.left)
    }

    func writeOverlayEnabled(_ enabled: Bool, for _: OverlayEditorIdentity) {
        var overlay = manager.monitorOverlay(for: manager.left); overlay.enabled = enabled
        manager.setMonitorOverlay(overlay, for: manager.left)
    }

    func writeMusic(_ music: MusicOverlayConfiguration, for _: OverlayEditorIdentity) {
        var overlay = manager.monitorOverlay(for: manager.left); overlay.music = music
        manager.setMonitorOverlay(overlay, for: manager.left)
    }

    func writeClock(_ clock: ClockOverlayConfiguration, for _: OverlayEditorIdentity) {
        var overlay = manager.monitorOverlay(for: manager.left); overlay.clock = clock
        manager.setMonitorOverlay(overlay, for: manager.left)
    }

    func writeEffect(_ effect: ParticleEffect, for _: OverlayEditorIdentity) {
        manager.updateParticleEffect(effect, for: manager.left)
    }

    func copy(_: OverlayKind, from _: OverlayEditorIdentity) {}
}

@MainActor
private final class MovementBookmarks: BookmarkPersisting {
    var entries: [WallpaperBookmark] = []
    func load() -> [WallpaperBookmark] {
        entries
    }

    func save(_ bookmarks: [WallpaperBookmark]) -> Bool {
        entries = bookmarks
        return true
    }
}
