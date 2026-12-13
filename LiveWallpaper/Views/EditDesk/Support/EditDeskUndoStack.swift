import AppKit
import CoreGraphics
import Foundation
import LiveWallpaperCore
import Observation

/// What undo needs from `ScreenManager` besides applying.
@MainActor
protocol UndoRestoring: WallpaperApplying {
    /// Commits `configuration`, and `overlay` with it when set, the way an explicit pick does.
    func restoreRecordedConfiguration(
        _ configuration: ScreenConfiguration, overlay: MonitorOverlayConfiguration?, on screen: Screen
    )
    func clearWallpaperForScreen(_ screen: Screen)
    func monitorOverlay(for screen: Screen) -> MonitorOverlayConfiguration
    func setMonitorOverlayBoard(_ board: MonitorBoardConfiguration, for screen: Screen)
    func setMonitorOverlay(_ overlay: MonitorOverlayConfiguration, for screen: Screen)
    func updateParticleEffect(_ effect: ParticleEffect, for screen: Screen)
    func weatherOverlay(for screen: Screen) -> WeatherOverlayConfiguration
    func updateSceneDescriptor(_ descriptor: SceneDescriptor, for screen: Screen) async
    func automaticSwitchMark(for fingerprint: String) -> AutomaticSwitchMark?
    @discardableResult
    func updateWallpaperAutomation(
        queue: [WallpaperQueueEntry], slots: [ScheduleSlot], fallback: WallpaperQueueEntry?, mode: WallpaperMode,
        rotationMinutes: Int?, autoAdvance: Bool, loops: Bool, alignsToClock: Bool,
        shuffle: Bool, libraryShuffleRotationMinutes: Int?, libraryShuffleExcludedIDs: [String]?,
        previewedEntryID: WallpaperQueueEntry.ID?, for screen: Screen
    ) -> Bool
}

/// The Edit Desk window's undo history: what each change replaced, put back through the product restore path.
/// Commands run one at a time. Text fields keep their own undo in the window's `UndoManager`.
@MainActor
@Observable
final class EditDeskUndoStack {
    enum Action: Equatable {
        case applyWallpaper, applyToAllDisplays, clearWallpaper, resetDisplaySettings, moveOverlayObject
        case removeFromSaved, renameWallpaper, removeWidget, removeAllObjects, changePreset, resetSceneSettings
        case editAutomation

        var name: String {
            switch self {
            case .moveOverlayObject:
                String(localized: "Move Overlay Object", bundle: .appLanguage)
            case .applyWallpaper:
                String(
                    localized: "Apply Wallpaper", bundle: .appLanguage,
                    comment: "Name of an undoable step in the Edit Desk: a wallpaper was applied to a display."
                )
            case .applyToAllDisplays:
                String(localized: "Apply to All Displays", bundle: .appLanguage)
            case .clearWallpaper:
                String(localized: "Clear Wallpaper", bundle: .appLanguage)
            case .resetDisplaySettings:
                String(
                    localized: "Reset Display Settings", bundle: .appLanguage,
                    comment: "Name of an undoable step in the Edit Desk: a display's settings went back to the defaults."
                )
            case .removeFromSaved:
                String(localized: "Remove from Wallpaper Library", bundle: .appLanguage)
            case .renameWallpaper:
                String(
                    localized: "Rename Wallpaper", bundle: .appLanguage,
                    comment: "Title of the alert that renames a Wallpaper Library entry, and the name of that undoable step."
                )
            case .removeWidget:
                String(localized: "Remove Widget", bundle: .appLanguage)
            case .removeAllObjects:
                String(localized: "Remove All", bundle: .appLanguage)
            case .changePreset:
                String(
                    localized: "Change Preset", bundle: .appLanguage,
                    comment: "Name of an undoable step in the Edit Desk: a scene's preset was changed, or set to none."
                )
            case .resetSceneSettings:
                String(
                    localized: "Reset Scene Settings", bundle: .appLanguage,
                    comment: "Name of an undoable step in the Edit Desk: a scene's custom settings were reset."
                )
            case .editAutomation:
                String(localized: "Wallpaper Automation", bundle: .appLanguage)
            }
        }
    }

    /// What running a step changes.
    enum Change {
        /// Each display's whole configuration.
        case displays([Display])
        /// Puts the entry back at `index`; a nil index takes it out again.
        case bookmark(WallpaperBookmark, index: Int?)
        case bookmarks([(bookmark: WallpaperBookmark, index: Int?)])
        /// Gives the entry with this ID this label.
        case bookmarkLabel(id: UUID, label: String)
        case widgets(WidgetEdit)
        case movement(MovementEdit)
        case objects(ObjectsEdit)
        case scene(SceneEdit)
        case automation(AutomationEdit)
    }

    struct AutomationSettings: Equatable {
        let mode: WallpaperMode
        let queue: [WallpaperQueueEntry]
        let slots: [ScheduleSlot]
        let fallback: WallpaperQueueEntry?
        let rotationMinutes: Int?
        let autoAdvance: Bool
        let loops: Bool
        let alignsToClock: Bool
        let shuffle: Bool
        let libraryShuffleRotationMinutes: Int
        let libraryShuffleExcludedIDs: [String]

        init(_ configuration: ScreenConfiguration) {
            mode = configuration.wallpaperMode
            queue = configuration.effectiveWallpaperQueue
            slots = configuration.scheduleSlots ?? []
            fallback = configuration.scheduleFallback
            rotationMinutes = configuration.playlistRotationMinutes
            autoAdvance = configuration.playlistAutoAdvance
            loops = configuration.playlistLoops
            alignsToClock = configuration.playlistAlignsToClock
            shuffle = configuration.shufflePlaylist
            libraryShuffleRotationMinutes = configuration.libraryShuffleRotationMinutes
            libraryShuffleExcludedIDs = configuration.libraryShuffleExcludedIDs
        }
    }

    struct AutomationEdit {
        let fingerprint: String
        let name: String
        /// What running the step commits.
        let settings: AutomationSettings
        let expected: AutomationSettings
    }

    struct MovementEdit {
        let fingerprint: String
        let name: String
        let move: OverlayPositionMove
        let flush: @MainActor () async -> Void
    }

    /// Widgets on one display's overlay board.
    struct WidgetEdit {
        let fingerprint: String
        let name: String
        /// Each widget with the board index it goes back to.
        let widgets: [(placement: MonitorWidgetPlacement, index: Int)]
        /// True puts the widgets back; false takes them off again.
        let inserts: Bool
        /// Lands the editor's debounced board edit first, which would otherwise write over this change.
        let flush: @MainActor () async -> Void
    }

    /// All of one display's overlay objects at once: its widgets, clock and music switches, and effect.
    struct ObjectsEdit {
        let fingerprint: String
        let name: String
        /// What running the step writes back.
        let objects: OverlayObjects
        /// Lands the editor's debounced board edit first, which would otherwise write over this change.
        let flush: @MainActor () async -> Void
    }

    /// The scene descriptor on one display.
    struct SceneEdit {
        let fingerprint: String
        let name: String
        let descriptor: SceneDescriptor
        /// `AutomaticSwitchMark.serial` when recorded; nil when the display had none.
        let switchSerial: Int?
        /// Lands the settings owner's pending edit first, which would otherwise write over this change.
        let flush: @MainActor () async -> Void
    }

    /// One display's side of a step.
    struct Display: Equatable {
        let fingerprint: String
        let name: String
        /// What running the step commits; nil clears the display.
        let configuration: ScreenConfiguration?
        /// Committed with `configuration`; nil leaves the display's overlay alone.
        let overlay: MonitorOverlayConfiguration?
        /// The content right after the change; anything else there means the step no longer fits this display.
        var shown: WallpaperContent?
        /// `AutomaticSwitchMark.serial` right after the change; nil when the display had none.
        var switchSerial: Int?
    }

    struct Step: Identifiable {
        let id: UUID
        let action: Action
        let change: Change
    }

    struct Outcome: Equatable {
        enum Reason: Equatable {
            case disconnected
            case automaticSwitch(AutomaticSwitchMark.Source)
            case changedAfterward
        }

        struct Skipped: Equatable {
            let name: String
            let reason: Reason
        }

        let stepID: UUID
        let isRedo: Bool
        let action: Action
        /// Names of the displays put back, or of the Wallpaper Library entry.
        let restored: [String]
        let skipped: [Skipped]
        /// Names of the displays whose restore was not confirmed in time.
        let failed: [String]
    }

    static let limit = 20

    private(set) var undoSteps: [Step] = []
    private(set) var redoSteps: [Step] = []
    var commandsSuppressed = false
    private(set) var pageRevert: (@MainActor () -> Void)?
    @ObservationIgnored private var pageRevertOwner: UUID?
    /// Posts the line announcing a step a `record…` call added, with that step's Undo button.
    @ObservationIgnored var onRecord: (@MainActor (_ text: String, _ stepID: UUID) -> Void)?
    @ObservationIgnored private let manager: any UndoRestoring
    @ObservationIgnored private let router: ApplyRouter
    @ObservationIgnored private let bookmarks: BookmarkStore
    @ObservationIgnored private let libraryBookmarks: LibraryBookmarkStore
    /// Removed Wallpaper Library entries whose library bookmark goes back with them.
    @ObservationIgnored private var markedRemovals: Set<UUID> = []
    /// Displays named by recordings that have not settled them yet; an undo waits for these.
    @ObservationIgnored private var unsettledDisplays = 0
    /// Moves with every recorded step and with `removeAll`; an undo that sees it move keeps its result off the redo stack.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored weak var overlayEditor: OverlayEditorSession?
    @ObservationIgnored private var movementCoalescingStep: UUID?
    @ObservationIgnored private var lastCommand: Task<Outcome?, Never>?
    @ObservationIgnored private var settleWaiter: CheckedContinuation<Void, Never>?

    /// `router` confirms each restore as it confirms an apply, with the same timeout.
    init(
        manager: any UndoRestoring, router: ApplyRouter, bookmarks: BookmarkStore,
        libraryBookmarks: LibraryBookmarkStore = .shared
    ) {
        self.manager = manager
        self.router = router
        self.bookmarks = bookmarks
        self.libraryBookmarks = libraryBookmarks
    }

    /// Covers of Wallpaper Library entries a step can still bring back; the cover sweep has to keep them.
    var retainedCoverFileNames: Set<String> {
        Set((undoSteps + redoSteps).flatMap { step -> [String] in
            switch step.change {
            case let .bookmark(bookmark, _): [bookmark.coverFileName].compactMap(\.self)
            case let .bookmarks(entries): entries.compactMap(\.bookmark.coverFileName)
            default: []
            }
        })
    }

    /// Snapshots `displays` before a change; `includesOverlay` snapshots their overlays too, which a scheme replaces.
    func begin(
        _ action: Action, displays: [Screen], includesOverlay: Bool = false, requiresConfigurationCommit: Bool = false
    ) -> UndoRecording {
        movementCoalescingStep = nil
        let recording = UndoRecording(stack: self, action: action, displays: displays.map { screen in
            (screen.id, Display(
                fingerprint: screen.displayFingerprint, name: screen.name,
                configuration: manager.getConfiguration(for: screen),
                overlay: includesOverlay ? manager.monitorOverlay(for: screen) : nil
            ))
        }, committedAfter: requiresConfigurationCommit ? Dictionary(uniqueKeysWithValues: displays.map {
            ($0.id, manager.configurationRevision(for: $0))
        }) : [:])
        unsettledDisplays += recording.outstanding.count
        return recording
    }

    /// Puts back the newest step; nothing happens when `stepID` is given and is no longer the newest.
    @discardableResult
    func undo(expecting stepID: UUID? = nil) async -> Outcome? {
        guard !commandsSuppressed else { return nil }
        if stepID == nil, let pageRevert {
            pageRevert()
            return nil
        }
        return await enqueue { await self.run(isRedo: false, expecting: stepID) }
    }

    @discardableResult
    func redo() async -> Outcome? {
        guard !commandsSuppressed, pageRevert == nil else { return nil }
        return await enqueue { await self.run(isRedo: true, expecting: nil) }
    }

    func perform(redo: Bool, announcingTo toasts: EditDeskToastCenter) {
        Task {
            guard let outcome = redo ? await self.redo() : await self.undo() else { return }
            toasts.post(outcome)
        }
    }

    func setPageRevert(_ revert: (@MainActor () -> Void)?, owner: UUID) {
        if let revert {
            pageRevert = revert
            pageRevertOwner = owner
        } else if pageRevertOwner == owner {
            pageRevert = nil
            pageRevertOwner = nil
        }
    }

    func removeAll() {
        movementCoalescingStep = nil
        undoSteps.removeAll()
        redoSteps.removeAll()
        markedRemovals.removeAll()
        generation += 1
    }

    var canUndo: Bool {
        !commandsSuppressed && (pageRevert != nil || !undoSteps.isEmpty || overlayEditor?.hasUnrecordedMovement == true)
    }

    var canRedo: Bool {
        !commandsSuppressed && pageRevert == nil && !redoSteps.isEmpty
    }

    /// Appends immediately, so Undo is available before the board's disk debounce runs.
    /// Only consecutive repeats from the same physical press may amend the last step.
    func recordMove(_ move: OverlayPositionMove, from screen: Screen, flush: @escaping @MainActor () async -> Void) {
        guard move.before != move.after else { return }
        let edit = MovementEdit(fingerprint: screen.displayFingerprint, name: screen.name, move: move, flush: flush)
        if let group = move.keyboardGroup, let last = undoSteps.last, movementCoalescingStep == last.id,
           case let .movement(previous) = last.change,
           previous.fingerprint == edit.fingerprint, previous.move.selection == move.selection,
           previous.move.keyboardGroup == group, previous.move.after == move.before {
            let merged = OverlayPositionMove(selection: move.selection, before: previous.move.before,
                                             after: move.after, keyboardGroup: group)
            undoSteps[undoSteps.count - 1] = Step(id: last.id, action: .moveOverlayObject,
                                                  change: .movement(MovementEdit(fingerprint: edit.fingerprint, name: edit.name, move: merged, flush: flush)))
            redoSteps.removeAll()
            generation += 1
            return
        }
        let step = Step(id: UUID(), action: .moveOverlayObject, change: .movement(edit))
        append(step)
        movementCoalescingStep = move.keyboardGroup == nil ? nil : step.id
    }

    // MARK: Recording changes that are already done

    /// `bookmark` and `index` as they were before the entry left the Wallpaper Library; `marked`: it had a library bookmark.
    func recordRemoval(of bookmark: WallpaperBookmark, at index: Int, marked: Bool = false) {
        if marked {
            markedRemovals.insert(bookmark.id)
        }
        record(.removeFromSaved, .bookmark(bookmark, index: index), announcing: String(
            localized: "Removed from Wallpaper Library", bundle: .appLanguage,
            comment: "Toast after an entry left the Wallpaper Library in the Edit Desk; it offers Undo."
        ))
    }

    func recordRemovals(of removals: [(bookmark: WallpaperBookmark, index: Int, marked: Bool)]) {
        for removal in removals where removal.marked {
            markedRemovals.insert(removal.bookmark.id)
        }
        record(.removeFromSaved, .bookmarks(removals.map { ($0.bookmark, $0.index) }), announcing: String(
            localized: "Removed \(removals.count) wallpapers from Wallpaper Library", bundle: .appLanguage,
            comment: "Toast after several selected entries left the Wallpaper Library in the Edit Desk; it offers Undo."
        ))
    }

    /// `bookmark` as it was before the rename.
    func recordRename(of bookmark: WallpaperBookmark) {
        record(.renameWallpaper, .bookmarkLabel(id: bookmark.id, label: bookmark.label), announcing: String(
            localized: "Wallpaper renamed", bundle: .appLanguage,
            comment: "Toast after a Wallpaper Library entry was renamed in the Edit Desk; it offers Undo."
        ))
    }

    /// Widgets just taken off `screen`'s board, each with its index there.
    func recordRemoval(
        of widgets: [(placement: MonitorWidgetPlacement, index: Int)], from screen: Screen,
        flush: @escaping @MainActor () async -> Void
    ) {
        let edit = WidgetEdit(
            fingerprint: screen.displayFingerprint, name: screen.name, widgets: widgets, inserts: true, flush: flush
        )
        record(.removeWidget, .widgets(edit), announcing: String(
            localized: "Widget removed", bundle: .appLanguage,
            comment: "Toast after a widget was removed from a display's overlay in the Edit Desk; it offers Undo."
        ))
    }

    /// What Remove All just took off `screen`, as it was before.
    func recordRemoveAll(of objects: OverlayObjects, from screen: Screen, flush: @escaping @MainActor () async -> Void) {
        let edit = ObjectsEdit(fingerprint: screen.displayFingerprint, name: screen.name, objects: objects, flush: flush)
        record(.removeAllObjects, .objects(edit), announcing: String(localized: "Remove All", bundle: .appLanguage))
    }

    /// A `.changePreset` or `.resetSceneSettings` on `screen` once it has landed; `before` is the descriptor it replaced.
    func recordSceneChange(
        _ action: Action, from before: SceneDescriptor, on screen: Screen, flush: @escaping @MainActor () async -> Void
    ) {
        let edit = SceneEdit(
            fingerprint: screen.displayFingerprint, name: screen.name, descriptor: before,
            switchSerial: manager.automaticSwitchMark(for: screen.displayFingerprint)?.serial, flush: flush
        )
        let text = action == .resetSceneSettings
            ? String(
                localized: "Scene settings reset", bundle: .appLanguage,
                comment: "Toast after a scene's custom settings were reset in the Edit Desk; it offers Undo."
            )
            : String(
                localized: "Preset changed", bundle: .appLanguage,
                comment: "Toast after a scene's preset was changed, or set to none, in the Edit Desk; it offers Undo."
            )
        record(action, .scene(edit), announcing: text)
    }

    func recordAutomationEdit(restoring before: ScreenConfiguration, on screen: Screen) {
        guard let after = manager.getConfiguration(for: screen) else { return }
        append(Step(id: UUID(), action: .editAutomation, change: .automation(AutomationEdit(
            fingerprint: screen.displayFingerprint, name: screen.name,
            settings: AutomationSettings(before), expected: AutomationSettings(after)
        ))))
    }

    private func record(_ action: Action, _ change: Change, announcing text: String) {
        let step = Step(id: UUID(), action: action, change: change)
        append(step)
        onRecord?(text, step.id)
    }

    // MARK: Recording

    fileprivate func settle(_ recording: UndoRecording, _ displayID: CGDirectDisplayID, applied: Bool) -> UUID? {
        guard recording.outstanding.remove(displayID) != nil else { return nil }
        unsettledDisplays -= 1
        defer {
            if unsettledDisplays == 0 {
                settleWaiter?.resume()
                settleWaiter = nil
            }
        }
        if applied, let index = recording.displays.firstIndex(where: { $0.id == displayID }),
           let screen = manager.screen(withID: displayID) {
            recording.displays[index].state.shown = manager.getConfiguration(for: screen)?.activeWallpaper
            recording.displays[index].state.switchSerial = manager.automaticSwitchMark(for: screen.displayFingerprint)?.serial
            recording.landed.insert(displayID)
        }
        guard recording.outstanding.isEmpty else { return nil }
        return finish(recording)
    }

    fileprivate func settle(_ recording: UndoRecording, showing content: WallpaperContent?) async -> UUID? {
        // All waits start now: a preparation failure is posted once, so a wait that started after it would sit out the timeout.
        let waits = recording.outstanding.map { displayID in
            (displayID, Task { await confirm(content, on: displayID, committedAfter: recording.committedAfter[displayID]) })
        }
        var stepID: UUID?
        for (displayID, wait) in waits {
            stepID = await settle(recording, displayID, applied: wait.value) ?? stepID
        }
        return stepID
    }

    private func confirm(
        _ content: WallpaperContent?, on displayID: CGDirectDisplayID, committedAfter revision: UInt64?
    ) async -> Bool {
        guard let content else {
            return manager.screen(withID: displayID).map { manager.getConfiguration(for: $0) == nil } ?? false
        }
        return await router.awaitApplied(
            matching: content, on: displayID, committedAfter: revision, timeout: router.confirmationTimeout
        )
    }

    private func finish(_ recording: UndoRecording) -> UUID? {
        let displays = recording.displays.filter { recording.landed.contains($0.id) }.map(\.state)
        guard !displays.isEmpty else { return nil }
        append(Step(id: recording.id, action: recording.action, change: .displays(displays)))
        return recording.id
    }

    private func append(_ step: Step) {
        movementCoalescingStep = nil
        push(step)
        redoSteps.removeAll()
        generation += 1
    }

    // MARK: Commands

    private func enqueue(_ command: @escaping @MainActor @Sendable () async -> Outcome?) async -> Outcome? {
        let previous = lastCommand
        let task = Task { @MainActor in
            _ = await previous?.value
            return await command()
        }
        lastCommand = task
        return await task.value
    }

    private func run(isRedo: Bool, expecting stepID: UUID?) async -> Outcome? {
        overlayEditor?.prepareForUndo()
        movementCoalescingStep = nil
        await waitForPendingRecordings()
        guard let step = isRedo ? redoSteps.last : undoSteps.last, stepID == nil || stepID == step.id else { return nil }
        if isRedo {
            redoSteps.removeLast()
        } else {
            undoSteps.removeLast()
        }
        let startGeneration = generation
        let ran = switch step.change {
        case let .displays(displays):
            await restore(displays)
        case let .bookmark(bookmark, index):
            restore(bookmark, at: index)
        case let .bookmarks(entries):
            restore(entries)
        case let .bookmarkLabel(id, label):
            relabel(id, to: label)
        case let .widgets(edit):
            await restore(edit)
        case let .movement(edit):
            await restore(edit)
        case let .objects(edit):
            await restore(edit)
        case let .scene(edit):
            await restore(edit)
        case let .automation(edit):
            restore(edit)
        }
        if let change = ran.inverse {
            let inverse = Step(id: UUID(), action: step.action, change: change)
            if isRedo {
                push(inverse)
            } else if generation == startGeneration {
                redoSteps.append(inverse)
            }
        }
        overlayEditor?.refreshAppliedConfiguration()
        return Outcome(
            stepID: step.id, isRedo: isRedo, action: step.action, restored: ran.restored, skipped: ran.skipped,
            failed: ran.failed
        )
    }

    /// What running a step did: the change that reverses it, and what its outcome reports.
    private struct Ran {
        var inverse: Change?
        var restored: [String] = []
        var skipped: [Outcome.Skipped] = []
        var failed: [String] = []
    }

    /// By fingerprint: a reconnected display can come back under another display ID.
    private func connectedScreen(_ fingerprint: String) -> Screen? {
        manager.screens.first { $0.displayFingerprint == fingerprint }
    }

    private func restore(_ displays: [Display]) async -> Ran {
        let group = displays.count > 1 ? WallpaperSwitchGroup.forManualAction() : nil
        return await WallpaperSwitchGroup.$current.withValue(group) {
            await restoreEach(displays)
        }
    }

    private func restoreEach(_ displays: [Display]) async -> Ran {
        var ran = Ran()
        var replaced: [Display] = []
        for display in displays {
            guard let screen = connectedScreen(display.fingerprint) else {
                ran.skipped.append(.init(name: display.name, reason: .disconnected))
                continue
            }
            if let mark = manager.automaticSwitchMark(for: display.fingerprint), mark.serial != display.switchSerial {
                ran.skipped.append(.init(name: screen.name, reason: .automaticSwitch(mark.source)))
                continue
            }
            let current = manager.getConfiguration(for: screen)
            guard !ApplyRouter.changedAway(current?.activeWallpaper, from: display.shown) else {
                ran.skipped.append(.init(name: screen.name, reason: .changedAfterward))
                continue
            }
            var inverse = Display(
                fingerprint: display.fingerprint, name: screen.name, configuration: current,
                overlay: display.overlay == nil ? nil : manager.monitorOverlay(for: screen)
            )
            guard await restore(display, on: screen) else {
                ran.failed.append(screen.name)
                continue
            }
            inverse.shown = manager.getConfiguration(for: screen)?.activeWallpaper
            inverse.switchSerial = manager.automaticSwitchMark(for: display.fingerprint)?.serial
            replaced.append(inverse)
            ran.restored.append(screen.name)
        }
        ran.inverse = replaced.isEmpty ? nil : .displays(replaced)
        return ran
    }

    private func restore(_ bookmark: WallpaperBookmark, at index: Int?) -> Ran {
        let itemID = "bookmark:\(bookmark.id)"
        guard let index else {
            guard let at = bookmarks.bookmarks.firstIndex(where: { $0.id == bookmark.id }) else {
                return Ran(skipped: [.init(name: bookmark.label, reason: .changedAfterward)])
            }
            let current = bookmarks.bookmarks[at]
            bookmarks.remove(current.id)
            if libraryBookmarks.contains(itemID) {
                libraryBookmarks.remove(itemID)
                markedRemovals.insert(current.id)
            }
            return Ran(inverse: .bookmark(current, index: at), restored: [current.label])
        }
        // An entry already back under its ID counts as restored: `insert` leaves it where it is.
        bookmarks.insert(bookmark, at: index)
        if markedRemovals.remove(bookmark.id) != nil {
            libraryBookmarks.add(itemID)
        }
        return Ran(inverse: .bookmark(bookmark, index: nil), restored: [bookmark.label])
    }

    private func restore(_ entries: [(bookmark: WallpaperBookmark, index: Int?)]) -> Ran {
        var ran = Ran()
        var inverse: [(bookmark: WallpaperBookmark, index: Int?)] = []
        for entry in entries.reversed() {
            let one = restore(entry.bookmark, at: entry.index)
            if case let .bookmark(bookmark, index)? = one.inverse {
                inverse.append((bookmark, index))
            }
            ran.restored += one.restored
            ran.skipped += one.skipped
        }
        ran.inverse = inverse.isEmpty ? nil : .bookmarks(inverse)
        return ran
    }

    private func relabel(_ id: UUID, to label: String) -> Ran {
        guard let current = bookmarks.bookmarks.first(where: { $0.id == id }) else {
            return Ran(skipped: [.init(name: label, reason: .changedAfterward)])
        }
        bookmarks.rename(id, to: label)
        return Ran(inverse: .bookmarkLabel(id: id, label: current.label), restored: [label])
    }

    private func restore(_ edit: MovementEdit) async -> Ran {
        guard let screen = connectedScreen(edit.fingerprint) else {
            return Ran(skipped: [.init(name: edit.name, reason: .disconnected)])
        }
        await edit.flush()
        let current = manager.monitorOverlay(for: screen)
        guard OverlayObjectPosition.read(edit.move.selection, in: current) == edit.move.after,
              let next = edit.move.before.applying(to: edit.move.selection, in: current) else {
            return Ran(skipped: [.init(name: screen.name, reason: .changedAfterward)])
        }
        manager.setMonitorOverlay(next, for: screen)
        guard OverlayObjectPosition.read(edit.move.selection, in: manager.monitorOverlay(for: screen)) == edit.move.before else {
            return Ran(failed: [screen.name])
        }
        let inverse = OverlayPositionMove(selection: edit.move.selection, before: edit.move.after,
                                          after: edit.move.before, keyboardGroup: nil)
        return Ran(inverse: .movement(MovementEdit(fingerprint: edit.fingerprint, name: screen.name,
                                                   move: inverse, flush: edit.flush)), restored: [screen.name])
    }

    private func restore(_ edit: WidgetEdit) async -> Ran {
        guard let screen = connectedScreen(edit.fingerprint) else {
            return Ran(skipped: [.init(name: edit.name, reason: .disconnected)])
        }
        await edit.flush()
        var board = manager.monitorOverlay(for: screen).board
        var changed: [(placement: MonitorWidgetPlacement, index: Int)] = []
        if edit.inserts {
            // Ascending, so each widget lands at the index it had while the ones before it were there.
            for widget in edit.widgets.sorted(by: { $0.index < $1.index })
                where !board.widgets.contains(where: { $0.id == widget.placement.id }) {
                board.widgets.insert(widget.placement, at: min(widget.index, board.widgets.count))
                changed.append(widget)
            }
        } else {
            changed = edit.widgets.compactMap { widget in
                board.widgets.firstIndex { $0.id == widget.placement.id }.map { (placement: board.widgets[$0], index: $0) }
            }
            for index in changed.map(\.index).sorted(by: >) {
                board.widgets.remove(at: index)
            }
        }
        guard !changed.isEmpty else {
            return Ran(skipped: [.init(name: screen.name, reason: .changedAfterward)])
        }
        manager.setMonitorOverlayBoard(board, for: screen)
        let inverse = WidgetEdit(
            fingerprint: edit.fingerprint, name: screen.name, widgets: changed, inserts: !edit.inserts, flush: edit.flush
        )
        return Ran(inverse: .widgets(inverse), restored: [screen.name])
    }

    private func restore(_ edit: ObjectsEdit) async -> Ran {
        guard let screen = connectedScreen(edit.fingerprint) else {
            return Ran(skipped: [.init(name: edit.name, reason: .disconnected)])
        }
        await edit.flush()
        var overlay = manager.monitorOverlay(for: screen)
        let replaced = OverlayObjects(overlay: overlay)
        overlay.board.widgets = edit.objects.widgets
        overlay.clock.enabled = edit.objects.clockEnabled
        overlay.music.enabled = edit.objects.musicEnabled
        manager.setMonitorOverlay(overlay, for: screen)
        let inverse = ObjectsEdit(fingerprint: edit.fingerprint, name: screen.name, objects: replaced, flush: edit.flush)
        return Ran(inverse: .objects(inverse), restored: [screen.name])
    }

    private func restore(_ edit: SceneEdit) async -> Ran {
        guard let screen = connectedScreen(edit.fingerprint) else {
            return Ran(skipped: [.init(name: edit.name, reason: .disconnected)])
        }
        if let mark = manager.automaticSwitchMark(for: edit.fingerprint), mark.serial != edit.switchSerial {
            return Ran(skipped: [.init(name: screen.name, reason: .automaticSwitch(mark.source))])
        }
        guard activeScene(on: screen)?.workshopID == edit.descriptor.workshopID else {
            return Ran(skipped: [.init(name: screen.name, reason: .changedAfterward)])
        }
        await edit.flush()
        guard let replaced = activeScene(on: screen), replaced.workshopID == edit.descriptor.workshopID else {
            return Ran(skipped: [.init(name: screen.name, reason: .changedAfterward)])
        }
        await manager.updateSceneDescriptor(edit.descriptor, for: screen)
        let inverse = SceneEdit(
            fingerprint: edit.fingerprint, name: screen.name, descriptor: replaced,
            switchSerial: manager.automaticSwitchMark(for: edit.fingerprint)?.serial, flush: edit.flush
        )
        return Ran(inverse: .scene(inverse), restored: [screen.name])
    }

    private func restore(_ edit: AutomationEdit) -> Ran {
        guard let screen = connectedScreen(edit.fingerprint) else {
            return Ran(skipped: [.init(name: edit.name, reason: .disconnected)])
        }
        guard let configuration = manager.getConfiguration(for: screen), AutomationSettings(configuration) == edit.expected else {
            return Ran(skipped: [.init(name: screen.name, reason: .changedAfterward)])
        }
        let settings = edit.settings
        manager.updateWallpaperAutomation(
            queue: settings.queue, slots: settings.slots, fallback: settings.fallback, mode: settings.mode,
            rotationMinutes: settings.rotationMinutes, autoAdvance: settings.autoAdvance, loops: settings.loops,
            alignsToClock: settings.alignsToClock, shuffle: settings.shuffle,
            libraryShuffleRotationMinutes: settings.libraryShuffleRotationMinutes,
            libraryShuffleExcludedIDs: settings.libraryShuffleExcludedIDs, previewedEntryID: nil, for: screen
        )
        let inverse = AutomationEdit(
            fingerprint: edit.fingerprint, name: screen.name, settings: AutomationSettings(configuration),
            expected: AutomationSettings(manager.getConfiguration(for: screen) ?? configuration)
        )
        return Ran(inverse: .automation(inverse), restored: [screen.name])
    }

    private func activeScene(on screen: Screen) -> SceneDescriptor? {
        guard case let .scene(descriptor)? = manager.getConfiguration(for: screen)?.activeWallpaper else { return nil }
        return descriptor
    }

    private func restore(_ display: Display, on screen: Screen) async -> Bool {
        guard let configuration = display.configuration else {
            if let overlay = display.overlay {
                manager.setMonitorOverlay(overlay, for: screen)
            }
            manager.clearWallpaperForScreen(screen)
            return true
        }
        // The recorded content can still be on screen with other settings, so only this restore's commit confirms it.
        let revision = manager.configurationRevision(for: screen)
        manager.restoreRecordedConfiguration(
            configuration.reboundToDisplay(screen.id, fingerprint: screen.displayFingerprint),
            overlay: display.overlay, on: screen
        )
        return await router.awaitApplied(
            matching: configuration.activeWallpaper, on: screen.id, committedAfter: revision, timeout: router.confirmationTimeout
        )
    }

    /// An undo pressed while a change is still settling undoes that change, so it waits for it, up to one confirmation.
    private func waitForPendingRecordings() async {
        guard unsettledDisplays > 0 else { return }
        let deadline = Task { @MainActor [weak self, timeout = router.confirmationTimeout] in
            do {
                try await Task.sleep(for: timeout)
            } catch {
                return
            }
            // Cancelled once its wait ends; the waiter here now can only be the next command's.
            guard !Task.isCancelled else { return }
            self?.settleWaiter?.resume()
            self?.settleWaiter = nil
        }
        await withCheckedContinuation { settleWaiter = $0 }
        deadline.cancel()
    }

    private func push(_ step: Step) {
        undoSteps.append(step)
        if undoSteps.count > Self.limit {
            undoSteps.removeFirst(undoSteps.count - Self.limit)
        }
    }
}

extension EditDeskUndoStack.Outcome {
    /// The toasts that report this outcome, in posting order.
    var notices: [(text: String, style: EditDeskToastCenter.Toast.Style)] {
        var notices: [(text: String, style: EditDeskToastCenter.Toast.Style)] = []
        if !restored.isEmpty {
            let text = isRedo
                ? String(
                    localized: "Redone: \(action.name)", bundle: .appLanguage,
                    comment: "Toast after Redo in the Edit Desk. Placeholder is the name of the step, such as Apply Wallpaper."
                )
                : String(
                    localized: "Undone: \(action.name)", bundle: .appLanguage,
                    comment: "Toast after Undo in the Edit Desk. Placeholder is the name of the step, such as Apply Wallpaper."
                )
            notices.append((text, .success))
        }
        if skipped.count > 1 {
            notices.append((String(
                localized: "Skipped \(skipped.count) displays that changed afterward.", bundle: .appLanguage,
                comment: "Toast after Undo or Redo left several displays alone because they changed later. Placeholder is the count."
            ), .info))
        } else if let skip = skipped.first {
            notices.append((skip.text, .info))
        }
        for name in failed {
            notices.append((String(
                localized: "Couldn't restore \(name).", bundle: .appLanguage,
                comment: "Toast when Undo or Redo could not bring a display's wallpaper back. Placeholder is a display name."
            ), .failure))
        }
        return notices
    }
}

extension EditDeskUndoStack.Outcome.Skipped {
    var text: String {
        switch reason {
        case .disconnected:
            String(
                localized: "\(name) isn't connected. Skipped.", bundle: .appLanguage,
                comment: "Toast when Undo or Redo left a display alone because it is unplugged. Placeholder is a display name."
            )
        case .automaticSwitch(.schedule):
            String(
                localized: "\(name) was changed by the schedule afterward. Skipped.", bundle: .appLanguage,
                comment: "Toast when Undo or Redo left a display alone because its schedule switched the wallpaper later. Placeholder is a display name."
            )
        case .automaticSwitch(.playlist):
            String(
                localized: "\(name) was switched by the playlist afterward. Skipped.", bundle: .appLanguage,
                comment: "Toast when Undo or Redo left a display alone because its playlist moved on later. Placeholder is a display name."
            )
        case .automaticSwitch(.libraryShuffle):
            String(localized: "\(name) was switched by library shuffle afterward. Skipped.", bundle: .appLanguage)
        case .changedAfterward:
            String(
                localized: "\(name) was changed afterward. Skipped.", bundle: .appLanguage,
                comment: "Toast when Undo or Redo left a display alone because its wallpaper was changed later. Placeholder is a display name."
            )
        }
    }
}

/// A change under way. Each display it names settles once; the change becomes a step when any display took it.
@MainActor
final class UndoRecording {
    let id = UUID()
    fileprivate let action: EditDeskUndoStack.Action
    fileprivate var displays: [(id: CGDirectDisplayID, state: EditDeskUndoStack.Display)]
    fileprivate var outstanding: Set<CGDirectDisplayID>
    fileprivate var landed: Set<CGDirectDisplayID> = []
    fileprivate let committedAfter: [CGDirectDisplayID: UInt64]
    private let stack: EditDeskUndoStack

    fileprivate init(
        stack: EditDeskUndoStack, action: EditDeskUndoStack.Action,
        displays: [(id: CGDirectDisplayID, state: EditDeskUndoStack.Display)], committedAfter: [CGDirectDisplayID: UInt64]
    ) {
        self.stack = stack
        self.action = action
        self.displays = displays
        self.committedAfter = committedAfter
        outstanding = Set(displays.map(\.id))
    }

    /// The call that settles the last display returns the step's ID, when any display took the change.
    @discardableResult
    func settle(_ displayID: CGDirectDisplayID, applied: Bool) -> UUID? {
        stack.settle(self, displayID, applied: applied)
    }

    /// Settles every display once it shows `content` (nil: has no configuration) or the confirmation times out.
    func settle(showing content: WallpaperContent?) async -> UUID? {
        await stack.settle(self, showing: content)
    }

    /// Settles as `settle(showing:)` does, then posts `text` with an Undo button for the step.
    func announce(_ text: String, showing content: WallpaperContent?, to toasts: EditDeskToastCenter) {
        Task {
            guard let stepID = await settle(showing: content) else { return }
            toasts.post(text, style: .success, undoStepID: stepID)
        }
    }
}

/// Where ⌘Z and ⇧⌘Z go: a text field being edited keeps its own undo, and a sheet, panel or popover
/// that is key takes neither from the window behind it.
enum EditDeskUndoKeyRoute: Equatable {
    case text, stack, ignore

    /// `keyWindowIsMain`: the key window is also the main window, the Edit Desk's own.
    static func route(firstResponder: NSResponder?, keyWindowIsMain: Bool) -> EditDeskUndoKeyRoute {
        if firstResponder is NSText {
            return .text
        }
        return keyWindowIsMain ? .stack : .ignore
    }

    @MainActor static var current: EditDeskUndoKeyRoute {
        let key = NSApp.keyWindow
        return route(firstResponder: key?.firstResponder, keyWindowIsMain: key != nil && key === NSApp.mainWindow)
    }
}
