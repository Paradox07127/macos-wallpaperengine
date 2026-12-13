import AppKit
import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import Testing

@MainActor
@Suite("Edit Desk undo stack", .serialized)
struct EditDeskUndoStackTests {
    private let manager = UndoTestManager()
    private let bookmarks = BookmarkStore(persistence: UndoTestBookmarks())

    private func stack(timeout: Duration = .seconds(5)) -> EditDeskUndoStack {
        EditDeskUndoStack(
            manager: manager,
            router: ApplyRouter(manager: manager, bookmarks: bookmarks, sceneCapable: true, confirmationTimeout: timeout),
            bookmarks: bookmarks
        )
    }

    /// The displays a configuration step names; empty for the other kinds.
    private static func fingerprints(_ step: EditDeskUndoStack.Step?) -> [String] {
        guard case let .displays(displays)? = step?.change else { return [] }
        return displays.map(\.fingerprint)
    }

    private static func page(_ name: String) -> WallpaperContent {
        .html(source: .inline(name), config: .default)
    }

    /// Records a confirmed apply of `content` on `screens`.
    @discardableResult
    private func apply(_ content: WallpaperContent, on screens: [Screen], in stack: EditDeskUndoStack) -> UUID? {
        let recording = stack.begin(.applyWallpaper, displays: screens)
        var stepID: UUID?
        for screen in screens {
            manager.show(content, on: screen)
            stepID = recording.settle(screen.id, applied: true) ?? stepID
        }
        return stepID
    }

    private func waitUntil(_ condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(2)
        while !condition(), ContinuousClock.now < deadline {
            await Task.yield()
        }
        #expect(condition())
    }

    /// The window's Edit › Undo over `stack`, sending every command along `route`.
    private func menuUndo(_ route: EditDeskUndoKeyRoute, over stack: EditDeskUndoStack, toasts: EditDeskToastCenter) -> EditDeskMenuUndoManager {
        let menuUndo = EditDeskMenuUndoManager()
        menuUndo.stack = stack
        menuUndo.toasts = toasts
        menuUndo.route = { route }
        return menuUndo
    }

    @Test("Undo restores the rebound configuration from before the apply; redo restores the one undo replaced", .timeLimit(.minutes(1)))
    func undoRestoresBeforeAndRedoRestoresAfter() async throws {
        let stack = stack()
        let before = try #require(manager.configuration(on: manager.left))
        let stepID = try #require(apply(Self.page("B"), on: [manager.left], in: stack))
        let moved = manager.reconnect(manager.left)
        let applied = try #require(manager.configuration(on: moved))

        let undone = try #require(await stack.undo())
        #expect(undone.stepID == stepID)
        #expect(undone.restored == [moved.name])
        #expect(manager.restores.map(\.configuration) == [before.reboundToDisplay(moved.id, fingerprint: moved.displayFingerprint)])
        #expect(stack.undoSteps.isEmpty)
        #expect(stack.redoSteps.count == 1)

        _ = try #require(await stack.redo())
        #expect(manager.restores.last?.configuration == applied)
        #expect(stack.undoSteps.count == 1)
        #expect(stack.redoSteps.isEmpty)
    }

    @Test("Applying to every display is one step, holding only the displays that took it")
    func applyToAllIsOneStepOfConfirmedDisplays() throws {
        let stack = stack()
        let recording = stack.begin(.applyToAllDisplays, displays: [manager.left, manager.right])
        manager.show(Self.page("B"), on: manager.left)
        #expect(recording.settle(manager.left.id, applied: true) == nil, "recorded before every display had settled")
        let stepID = try #require(recording.settle(manager.right.id, applied: false))
        #expect(stack.undoSteps.map(\.id) == [stepID])
        #expect(Self.fingerprints(stack.undoSteps.first) == [manager.left.displayFingerprint])
    }

    @Test("A display changed from outside the stack is skipped without a restore, and the step is gone", .timeLimit(.minutes(1)))
    func outsideChangeIsSkipped() async throws {
        let stack = stack()
        let stepID = try #require(apply(Self.page("B"), on: [manager.left], in: stack))
        manager.show(Self.page("C"), on: manager.left)
        let outcome = try #require(await stack.undo())
        #expect(outcome.stepID == stepID)
        #expect(outcome.skipped == [.init(name: manager.left.name, reason: .changedAfterward)])
        #expect(manager.restores.isEmpty)
        #expect(stack.undoSteps.isEmpty)
        #expect(stack.redoSteps.isEmpty)
    }

    @Test("A disconnected display is skipped; a restore that never confirms fails and stays off the redo stack", .timeLimit(.minutes(1)))
    func disconnectedAndUnconfirmed() async throws {
        let stack = stack(timeout: .milliseconds(200))
        apply(Self.page("B"), on: [manager.right], in: stack)
        apply(Self.page("B2"), on: [manager.left], in: stack)
        manager.confirmsRestores = false
        let unconfirmed = try #require(await stack.undo())
        #expect(unconfirmed.failed == [manager.left.name])
        #expect(unconfirmed.restored.isEmpty)
        #expect(stack.redoSteps.isEmpty)

        let unplugged = manager.right
        manager.disconnect(unplugged)
        let skipped = try #require(await stack.undo())
        #expect(skipped.skipped == [.init(name: unplugged.name, reason: .disconnected)])
        #expect(manager.restores.map(\.screenID) == [manager.left.id], "a disconnected display was restored")
    }

    @Test("Two undos run one after the other, and a step recorded during an undo keeps its result off the redo stack", .timeLimit(.minutes(1)))
    func undosRunInOrder() async throws {
        let stack = stack()
        apply(Self.page("B"), on: [manager.left], in: stack)
        let newer = try #require(apply(Self.page("B2"), on: [manager.right], in: stack))
        manager.confirmsRestores = false
        let first = Task { await stack.undo() }
        let second = Task { await stack.undo() }
        await waitUntil { manager.restores.count == 1 }
        for _ in 0 ..< 20 {
            await Task.yield()
        }
        #expect(manager.restores.map(\.screenID) == [manager.right.id], "the second undo started before the first finished")

        let fresh = try #require(apply(Self.page("E"), on: [manager.left], in: stack))
        manager.commitHeldRestores()
        let firstOutcome = await first.value
        #expect(firstOutcome?.stepID == newer)
        await waitUntil { manager.restores.count == 2 }
        manager.commitHeldRestores()
        let secondOutcome = await second.value
        #expect(secondOutcome?.stepID == fresh)
        #expect(
            stack.redoSteps.map(Self.fingerprints) == [[manager.left.displayFingerprint]],
            "the first undo's result reached the redo stack after a newer step"
        )
    }

    @Test("Edit › Undo routed to a text field undoes the text edit and leaves the stack alone", .timeLimit(.minutes(1)))
    func menuUndoLeavesTheStackToATextField() async throws {
        let stack = stack()
        let toasts = EditDeskToastCenter()
        try stack.recordRename(of: #require(bookmarks.add(label: "Before", content: Self.page("T"))))
        let menuUndo = menuUndo(.text, over: stack, toasts: toasts)
        menuUndo.groupsByEvent = false
        var textUndone = 0
        menuUndo.beginUndoGrouping()
        menuUndo.registerUndo(withTarget: stack) { _ in textUndone += 1 }
        menuUndo.endUndoGrouping()

        #expect(menuUndo.canUndo)
        menuUndo.undo()
        #expect(textUndone == 1)
        try await Task.sleep(for: .milliseconds(200))
        #expect(stack.undoSteps.count == 1, "the stack's step was undone along with the text")
    }

    @Test("While a page holds its own revert, Undo runs it and leaves the stack's steps alone", .timeLimit(.minutes(1)))
    func undoGoesToThePageRevert() async throws {
        let stack = stack()
        let stepID = try #require(apply(Self.page("B"), on: [manager.left], in: stack))
        var reverted = 0
        let page = UUID()
        stack.setPageRevert({ reverted += 1 }, owner: page)

        #expect(await stack.undo() == nil)
        #expect(reverted == 1)
        #expect(stack.undoSteps.map(\.id) == [stepID], "Undo ran a step while the page held the revert")
        #expect(manager.restores.isEmpty)

        stack.setPageRevert(nil, owner: page)
        #expect(await stack.undo()?.stepID == stepID)
    }

    @Test("A page holding its own revert makes Edit › Undo available on an empty history")
    func pageRevertEnablesUndo() {
        let stack = stack()
        #expect(!stack.canUndo)
        stack.setPageRevert({}, owner: UUID())
        #expect(stack.canUndo, "Undo reads as unavailable while ⌘Z would run the page's revert")
    }

    @Test("A page clearing its revert leaves alone a revert another page set since")
    func pageRevertClearsOnlyForItsOwner() {
        let stack = stack()
        let older = UUID()
        let newer = UUID()
        stack.setPageRevert({}, owner: older)
        stack.setPageRevert({}, owner: newer)

        stack.setPageRevert(nil, owner: older)
        #expect(stack.canUndo, "the older page's clear dropped the newer page's revert")
        stack.setPageRevert(nil, owner: newer)
        #expect(!stack.canUndo)
    }

    @Test("While a page holds its own revert, Redo is unavailable and leaves the history alone", .timeLimit(.minutes(1)))
    func pageRevertBlocksRedo() async throws {
        let stack = stack()
        apply(Self.page("B"), on: [manager.left], in: stack)
        _ = try #require(await stack.undo())
        let restores = manager.restores.count
        stack.setPageRevert({}, owner: UUID())

        #expect(!stack.canRedo)
        #expect(await stack.redo() == nil)
        #expect(stack.redoSteps.count == 1, "Redo ran a step behind the page that owns editing")
        #expect(manager.restores.count == restores)
    }

    @Test("Undoing an automation edit puts back only the automation settings; a later playback change stays", .timeLimit(.minutes(1)))
    func automationUndoKeepsOtherSettings() async throws {
        let stack = stack()
        let before = try #require(manager.configuration(on: manager.left))
        manager.editAutomation(on: manager.left) { $0.shufflePlaylist.toggle() }
        stack.recordAutomationEdit(restoring: before, on: manager.left)
        manager.toggleMuted(on: manager.left)

        let undone = try #require(await stack.undo())
        #expect(undone.restored == [manager.left.name])
        let restored = try #require(manager.configuration(on: manager.left))
        #expect(restored.shufflePlaylist == before.shufflePlaylist)
        #expect(restored.muted != before.muted, "the undo rolled back a playback change made after the automation edit")

        _ = try #require(await stack.redo())
        #expect(manager.configuration(on: manager.left)?.shufflePlaylist != before.shufflePlaylist)
        #expect(manager.configuration(on: manager.left)?.muted != before.muted)
    }

    @Test("An automation edit recorded while a preview was on screen still undoes once the earlier wallpaper is back", .timeLimit(.minutes(1)))
    func automationUndoIgnoresTheClosingPreview() async throws {
        let stack = stack()
        let before = try #require(manager.configuration(on: manager.left))
        manager.editAutomation(on: manager.left) { $0.playlistLoops.toggle() }
        manager.show(Self.page("Preview"), on: manager.left)
        stack.recordAutomationEdit(restoring: before, on: manager.left)
        manager.show(before.activeWallpaper, on: manager.left)

        let undone = try #require(await stack.undo())
        #expect(undone.skipped.isEmpty, "the preview the page put back read as a later wallpaper change")
        #expect(manager.configuration(on: manager.left)?.playlistLoops == before.playlistLoops)
    }

    @Test("An automation edit whose settings changed again afterward is skipped", .timeLimit(.minutes(1)))
    func automationUndoSkipsLaterSettings() async throws {
        let stack = stack()
        let before = try #require(manager.configuration(on: manager.left))
        manager.editAutomation(on: manager.left) { $0.playlistLoops.toggle() }
        stack.recordAutomationEdit(restoring: before, on: manager.left)
        manager.editAutomation(on: manager.left) { $0.playlistAutoAdvance.toggle() }

        let undone = try #require(await stack.undo())
        #expect(undone.skipped == [.init(name: manager.left.name, reason: .changedAfterward)])
        #expect(manager.configuration(on: manager.left)?.playlistAutoAdvance != before.playlistAutoAdvance)
    }

    @Test("A deadline whose sleep ends after its wait did cannot resume the next command's wait")
    func deadlineResumesOnlyItsOwnWait() throws {
        let source = try RepositoryRoot.source("LiveWallpaper/Views/EditDesk/Support/EditDeskUndoStack.swift")
        let start = try #require(source.range(of: "private func waitForPendingRecordings()"))
        let body = try #require(source[start.upperBound...].components(separatedBy: "\n    }\n").first)
        let sleep = try #require(body.range(of: "try await Task.sleep(for: timeout)"))
        let resume = try #require(body.range(of: "settleWaiter?.resume()"))
        let check = body.range(of: "guard !Task.isCancelled else { return }")
        #expect(
            check.map { sleep.upperBound < $0.lowerBound && $0.upperBound < resume.lowerBound } == true,
            "a deadline already past its sleep when its wait ended resumes whichever wait is current"
        )
    }

    @Test("A removed library entry goes back at its old index with its ID; redo takes it out; its cover is kept meanwhile", .timeLimit(.minutes(1)))
    func removedBookmarkComesBack() async throws {
        let stack = stack()
        var announced: [UUID] = []
        stack.onRecord = { _, stepID in announced.append(stepID) }
        let first = try #require(bookmarks.add(label: "First", content: Self.page("1")))
        let middle = try #require(bookmarks.add(label: "Middle", content: Self.page("2")))
        let last = try #require(bookmarks.add(label: "Last", content: Self.page("3")))
        bookmarks.setCover("middle.png", for: middle.id)
        let removed = try #require(bookmarks.bookmarks.first { $0.id == middle.id })
        bookmarks.remove(middle.id)

        stack.recordRemoval(of: removed, at: 1)
        #expect(announced == stack.undoSteps.map(\.id))
        #expect(stack.retainedCoverFileNames == ["middle.png"])

        let undone = try #require(await stack.undo())
        #expect(undone.restored == ["Middle"])
        #expect(bookmarks.bookmarks.map(\.id) == [first.id, middle.id, last.id])
        #expect(bookmarks.bookmarks.dropFirst().first == removed)

        _ = try #require(await stack.redo())
        #expect(bookmarks.bookmarks.map(\.id) == [first.id, last.id])
        #expect(stack.retainedCoverFileNames == ["middle.png"], "undo can bring the entry back again")
    }

    @Test("A restore of the content already shown counts only once the restore itself is committed", .timeLimit(.minutes(1)))
    func sameContentRestoreWaitsForItsCommit() async throws {
        let stack = stack(timeout: .milliseconds(300))
        // A scheme that kept the page and changed only a setting.
        let recording = stack.begin(.applyWallpaper, displays: [manager.left], includesOverlay: true)
        manager.toggleMuted(on: manager.left)
        recording.settle(manager.left.id, applied: true)
        manager.confirmsRestores = false

        let unconfirmed = try #require(await stack.undo())
        #expect(unconfirmed.failed == [manager.left.name], "read as restored before the restore was committed")
        #expect(unconfirmed.restored.isEmpty)
    }

    @Test("Undoing a scene change lands the owner's pending edit, then commits the earlier descriptor; another scene there is skipped", .timeLimit(.minutes(1)))
    func sceneChangeUndoesAfterTheFlush() async throws {
        let stack = stack()
        let before = SceneDescriptor(workshopID: "123", cacheRelativePath: "123", entryFile: "scene.json", capabilityTier: .imageOnly)
        manager.show(.scene(before.withPresetLayer(id: "night", snapshot: [:])), on: manager.left)
        var events: [String] = []
        manager.onSceneUpdate = { events.append("update \($0.presetID ?? "none")") }
        stack.recordSceneChange(.changePreset, from: before, on: manager.left) { events.append("flush") }

        let undone = try #require(await stack.undo())
        #expect(undone.restored == [manager.left.name])
        #expect(events == ["flush", "update none"])
        #expect(manager.configuration(on: manager.left)?.activeWallpaper == .scene(before))

        let other = SceneDescriptor(workshopID: "456", cacheRelativePath: "456", entryFile: "scene.json", capabilityTier: .imageOnly)
        manager.show(.scene(other), on: manager.left)
        let redone = try #require(await stack.redo())
        #expect(redone.skipped == [.init(name: manager.left.name, reason: .changedAfterward)])
        #expect(events == ["flush", "update none"], "a scene that is no longer on the display was flushed or committed")
    }
}

@MainActor
private final class UndoTestBookmarks: BookmarkPersisting {
    func load() -> [WallpaperBookmark] {
        []
    }

    func save(_: [WallpaperBookmark]) -> Bool { true }
}

/// No display number, so the fingerprint comes from the name and the ID from the frame.
private final class UndoTestNSScreen: NSScreen {
    var name = ""
    var origin = CGPoint.zero

    override var frame: NSRect {
        NSRect(origin: origin, size: CGSize(width: 800, height: 600))
    }

    override var deviceDescription: [NSDeviceDescriptionKey: Any] {
        [:]
    }

    override var localizedName: String {
        name
    }

    /// AppKit's own description traps on a screen with no display behind it, and a failed
    /// expectation describes every `Screen` it captured.
    override var debugDescription: String {
        name
    }
}

/// Also drives the undo stack in `ModalActionsTests`.
@MainActor
final class UndoTestManager: UndoRestoring {
    struct Restore: Equatable {
        let screenID: CGDirectDisplayID
        let configuration: ScreenConfiguration
        let overlay: MonitorOverlayConfiguration?
    }

    private(set) var left = UndoTestManager.makeScreen("Undo Left", x: 0)
    private(set) var right = UndoTestManager.makeScreen("Undo Right", x: 800)
    private var unplugged: Set<CGDirectDisplayID> = []
    private var configurations: [CGDirectDisplayID: ScreenConfiguration] = [:]
    private var marks: [String: AutomaticSwitchMark] = [:]
    private var overlays: [String: MonitorOverlayConfiguration] = [:]
    private var weatherOverlays: [String: WeatherOverlayConfiguration] = [:]
    private var held: [Restore] = []
    private var revisions: [CGDirectDisplayID: UInt64] = [:]
    private(set) var restores: [Restore] = []
    /// The switch group each restore ran under, in restore order.
    private(set) var restoreGroups: [WallpaperSwitchGroup?] = []
    var cleared: [CGDirectDisplayID] = []
    /// When false a restore waits in `held` until `commitHeldRestores()`.
    var confirmsRestores = true
    var onSceneUpdate: (SceneDescriptor) -> Void = { _ in }

    init() {
        for (screen, name) in [(left, "A"), (right, "A2")] {
            configurations[screen.id] = ScreenConfiguration(screenID: screen.id, wallpaper: .html(source: .inline(name), config: .default))
        }
    }

    static func makeScreen(_ name: String, x: CGFloat) -> Screen {
        let nsScreen = UndoTestNSScreen()
        nsScreen.name = name
        nsScreen.origin = CGPoint(x: x, y: 0)
        return Screen(nsScreen: nsScreen)
    }

    var screens: [Screen] {
        [left, right].filter { !unplugged.contains($0.id) }
    }

    func configuration(on screen: Screen) -> ScreenConfiguration? {
        configurations[screen.id]
    }

    func show(_ content: WallpaperContent, on screen: Screen) {
        configurations[screen.id]?.activeWallpaper = content
    }

    /// The same panel back under another display ID.
    func reconnect(_ screen: Screen) -> Screen {
        let moved = Self.makeScreen(screen.name, x: screen.frame.minX + 4000)
        configurations[moved.id] = configurations.removeValue(forKey: screen.id)?
            .reboundToDisplay(moved.id, fingerprint: moved.displayFingerprint)
        if screen === left {
            left = moved
        } else {
            right = moved
        }
        return moved
    }

    func disconnect(_ screen: Screen) {
        unplugged.insert(screen.id)
    }

    func noteSwitch(on screen: Screen, _ source: AutomaticSwitchMark.Source) {
        let serial = (marks[screen.displayFingerprint]?.serial ?? 0) + 1
        marks[screen.displayFingerprint] = AutomaticSwitchMark(serial: serial, source: source)
    }

    func commitHeldRestores() {
        let committing = held
        held.removeAll()
        committing.forEach(commit)
    }

    private func commit(_ restore: Restore) {
        configurations[restore.screenID] = restore.configuration
        revisions[restore.screenID, default: 0] += 1
        NotificationCenter.default.post(name: .wallpaperConfigurationDidChange, object: nil, userInfo: ["screenID": restore.screenID])
    }

    // MARK: UndoRestoring

    func restoreRecordedConfiguration(
        _ configuration: ScreenConfiguration, overlay: MonitorOverlayConfiguration?, on screen: Screen
    ) {
        let restore = Restore(screenID: screen.id, configuration: configuration, overlay: overlay)
        restores.append(restore)
        restoreGroups.append(WallpaperSwitchGroup.current)
        if confirmsRestores {
            commit(restore)
        } else {
            held.append(restore)
        }
    }

    func clearWallpaperForScreen(_ screen: Screen) {
        cleared.append(screen.id)
        configurations[screen.id] = nil
    }

    func monitorOverlay(for screen: Screen) -> MonitorOverlayConfiguration {
        overlays[screen.displayFingerprint] ?? .default
    }

    func setMonitorOverlayBoard(_ board: MonitorBoardConfiguration, for screen: Screen) {
        var overlay = monitorOverlay(for: screen)
        overlay.board = board
        overlays[screen.displayFingerprint] = overlay
    }

    func setMonitorOverlay(_ overlay: MonitorOverlayConfiguration, for screen: Screen) {
        overlays[screen.displayFingerprint] = overlay
    }

    func updateParticleEffect(_ effect: ParticleEffect, for screen: Screen) {
        weatherOverlays[screen.displayFingerprint, default: .default].particleEffect = effect
    }

    func weatherOverlay(for screen: Screen) -> WeatherOverlayConfiguration {
        weatherOverlays[screen.displayFingerprint] ?? .default
    }

    func toggleMuted(on screen: Screen) {
        configurations[screen.id]?.muted.toggle()
    }

    func editAutomation(on screen: Screen, _ edit: (inout ScreenConfiguration) -> Void) {
        guard var configuration = configurations[screen.id] else { return }
        edit(&configuration)
        configurations[screen.id] = configuration
    }

    func updateWallpaperAutomation(
        queue: [WallpaperQueueEntry], slots: [ScheduleSlot], fallback: WallpaperQueueEntry?, mode: WallpaperMode,
        rotationMinutes: Int?, autoAdvance: Bool, loops: Bool, alignsToClock: Bool,
        shuffle: Bool, libraryShuffleRotationMinutes: Int?, libraryShuffleExcludedIDs: [String]?,
        previewedEntryID _: WallpaperQueueEntry.ID?, for screen: Screen
    ) -> Bool {
        guard configurations[screen.id] != nil else { return false }
        editAutomation(on: screen) { configuration in
            configuration.wallpaperQueue = queue
            configuration.scheduleSlots = slots.isEmpty ? nil : slots
            if let fallback {
                configuration.scheduleFallback = fallback
            }
            configuration.wallpaperMode = mode
            configuration.playlistRotationMinutes = rotationMinutes
            configuration.playlistAutoAdvance = autoAdvance
            configuration.playlistLoops = loops
            configuration.playlistAlignsToClock = alignsToClock
            configuration.shufflePlaylist = shuffle
            if let libraryShuffleRotationMinutes {
                configuration.libraryShuffleRotationMinutes = libraryShuffleRotationMinutes
            }
            if let libraryShuffleExcludedIDs {
                configuration.libraryShuffleExcludedIDs = libraryShuffleExcludedIDs
            }
        }
        return true
    }

    func updateSceneDescriptor(_ descriptor: SceneDescriptor, for screen: Screen) async {
        onSceneUpdate(descriptor)
        configurations[screen.id]?.activeWallpaper = .scene(descriptor)
    }

    func automaticSwitchMark(for fingerprint: String) -> AutomaticSwitchMark? {
        marks[fingerprint]
    }

    // MARK: WallpaperApplying

    func screen(withID id: CGDirectDisplayID) -> Screen? {
        screens.first { $0.id == id }
    }

    func getConfiguration(for screen: Screen) -> ScreenConfiguration? {
        configurations[screen.id]
    }

    func updateVideoDisplayMode(_: VideoDisplayMode, for _: Screen) {}
    func applyBookmark(_: WallpaperBookmark, to _: Screen) {}
    func setVideo(url _: URL, bookmarkData _: Data, packageEntryName _: String?, for _: Screen) {}
    func setHTMLWallpaperPreservingConfig(source _: HTMLSource, for _: Screen) {}
    func applyScheme(_: ScreenScheme, to _: Screen) {}
    func captureCover(forBookmark _: UUID, from _: Screen) {}
    func replaceWallpaperQueue(_: [WallpaperQueueEntry], for _: Screen) {}
    func cancelPreparation(for _: Screen) {}

    func isCurrentPreparation(generation _: Int?, attemptID _: UUID?, on _: Screen) -> Bool {
        false
    }

    func configurationRevision(for screen: Screen) -> UInt64 {
        revisions[screen.id] ?? 0
    }

    func noteManualWallpaperApplied() {}

    #if !LITE_BUILD
    func beginSceneApply(
        descriptor _: SceneDescriptor, origin _: WPEOrigin?, for _: Screen,
        completion: @escaping @MainActor (ApplyOutcome) -> Void
    ) -> RuntimePreparationWork? {
        completion(.failed(.applyNotConfirmed))
        return nil
    }

    func importWallpaperEngineProject(at _: URL, for _: Screen) async -> ScreenManager.WPEProjectApplyOutcome {
        .rejected(reason: "Not used by undo")
    }

    func activateWPEHistoryEntry(_: WPEHistoryEntry, for _: Screen) async -> WallpaperFailureSnapshot? {
        nil
    }

    func resetRotationClock(for _: Screen) {}
    #endif
}
