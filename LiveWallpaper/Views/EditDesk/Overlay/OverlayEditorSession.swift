import CoreGraphics
import Foundation
import LiveWallpaperCore
import Observation

enum OverlaySelection: Hashable {
    case board, widget(UUID), music, clock, effect
}

/// Position-only history: restoring a move must not revert style, size, enable state or other objects.
struct OverlayObjectPosition: Equatable {
    let x: Double
    let y: Double

    static func read(_ selection: OverlaySelection, in overlay: MonitorOverlayConfiguration) -> Self? {
        switch selection {
        case .board, .effect: return nil
        case let .widget(id):
            guard overlay.enabled, let item = overlay.board.widgets.first(where: { $0.id == id }), !item.isHidden else { return nil }
            return Self(x: item.x, y: item.y)
        case .music:
            return overlay.music.enabled ? Self(x: overlay.music.x, y: overlay.music.y) : nil
        case .clock:
            return overlay.clock.enabled ? Self(x: overlay.clock.x, y: overlay.clock.y) : nil
        }
    }

    func applying(to selection: OverlaySelection, in overlay: MonitorOverlayConfiguration) -> MonitorOverlayConfiguration? {
        guard Self.read(selection, in: overlay) != nil else { return nil }
        var next = overlay
        switch selection {
        case .board, .effect: return nil
        case let .widget(id):
            guard let index = next.board.widgets.firstIndex(where: { $0.id == id }) else { return nil }
            next.board.widgets[index].x = x
            next.board.widgets[index].y = y
        case .music:
            next.music.x = x
            next.music.y = y
        case .clock:
            next.clock.x = x
            next.clock.y = y
        }
        return next
    }
}

struct OverlayPositionMove {
    let selection: OverlaySelection
    let before: OverlayObjectPosition
    let after: OverlayObjectPosition
    /// One physical key-down/repeat/up sequence. Pointer gestures never merge.
    var keyboardGroup: UUID?

    static func widgetMove(from before: MonitorBoardConfiguration, to after: MonitorBoardConfiguration) -> Self? {
        guard before.widgets.count == after.widgets.count else { return nil }
        var changed: Int?
        for index in before.widgets.indices where before.widgets[index] != after.widgets[index] {
            guard changed == nil else { return nil }
            changed = index
        }
        guard let index = changed else { return nil }
        let old = before.widgets[index], new = after.widgets[index]
        var expected = before
        expected.widgets[index].x = new.x
        expected.widgets[index].y = new.y
        // Reject add/delete/reorder/resize/style changes, including resize-induced repositioning.
        guard expected == after else { return nil }
        return Self(selection: .widget(old.id), before: .init(x: old.x, y: old.y),
                    after: .init(x: new.x, y: new.y))
    }
}

struct OverlayEditorIdentity: Hashable {
    let displayID: CGDirectDisplayID
    let fingerprint: String
}

struct OverlayEditorSnapshot {
    var overlay: MonitorOverlayConfiguration
    var configuration: ScreenConfiguration?
    var logicalSize: CGSize
    var safeArea: MonitorSafeAreaInsets
    var weather: WeatherOverlayConfiguration = .default
}

/// What Remove All takes off one display, and what undoing it puts back.
struct OverlayObjects: Equatable {
    var widgets: [MonitorWidgetPlacement]
    var clockEnabled: Bool
    var musicEnabled: Bool
    /// `.none` when the effect layer is off.
    var effect: ParticleEffect

    init(overlay: MonitorOverlayConfiguration, weather: WeatherOverlayConfiguration) {
        widgets = overlay.board.widgets
        clockEnabled = overlay.clock.enabled
        musicEnabled = overlay.music.enabled
        effect = weather.particleEffect
    }
}

@MainActor
protocol OverlayEditorStore: AnyObject {
    var displays: [OverlayEditorIdentity] { get }
    func read(_ identity: OverlayEditorIdentity) -> OverlayEditorSnapshot?
    func writeBoard(_ board: MonitorBoardConfiguration, for identity: OverlayEditorIdentity)
    func writeOverlayEnabled(_ enabled: Bool, for identity: OverlayEditorIdentity)
    func writeMusic(_ music: MusicOverlayConfiguration, for identity: OverlayEditorIdentity)
    func writeClock(_ clock: ClockOverlayConfiguration, for identity: OverlayEditorIdentity)
    func writeEffect(_ effect: ParticleEffect, for identity: OverlayEditorIdentity)
    func copy(_ kind: OverlayKind, from identity: OverlayEditorIdentity)
}

@MainActor
final class OverlayEditorScreenStore: OverlayEditorStore {
    let manager: ScreenManager

    init(manager: ScreenManager) {
        self.manager = manager
    }

    var displays: [OverlayEditorIdentity] {
        manager.screens.map { OverlayEditorIdentity(displayID: $0.id, fingerprint: $0.displayFingerprint) }
    }

    private func screen(_ identity: OverlayEditorIdentity) -> Screen? {
        manager.screens.first { $0.id == identity.displayID && $0.displayFingerprint == identity.fingerprint }
    }

    func read(_ identity: OverlayEditorIdentity) -> OverlayEditorSnapshot? {
        guard let screen = screen(identity) else { return nil }
        return OverlayEditorSnapshot(
            overlay: manager.monitorOverlay(for: screen), configuration: manager.getConfiguration(for: screen),
            logicalSize: CGSize(width: max(screen.frame.width, 1), height: max(screen.frame.height, 1)),
            safeArea: MonitorSafeAreaInsets.of(screen.nsScreen),
            weather: manager.weatherOverlay(for: screen)
        )
    }

    func writeBoard(_ board: MonitorBoardConfiguration, for identity: OverlayEditorIdentity) {
        guard let screen = screen(identity) else { return }
        manager.setMonitorOverlayBoard(board, for: screen)
    }

    func writeOverlayEnabled(_ enabled: Bool, for identity: OverlayEditorIdentity) {
        guard let screen = screen(identity) else { return }
        manager.setMonitorOverlayEnabled(enabled, for: screen)
    }

    func writeMusic(_ music: MusicOverlayConfiguration, for identity: OverlayEditorIdentity) {
        guard let screen = screen(identity) else { return }
        manager.setMusicOverlay(music, for: screen)
    }

    func writeClock(_ clock: ClockOverlayConfiguration, for identity: OverlayEditorIdentity) {
        guard let screen = screen(identity) else { return }
        manager.setClockOverlay(clock, for: screen)
    }

    func writeEffect(_ effect: ParticleEffect, for identity: OverlayEditorIdentity) {
        guard let screen = screen(identity) else { return }
        manager.updateParticleEffect(effect, for: screen)
    }

    func copy(_ kind: OverlayKind, from identity: OverlayEditorIdentity) {
        guard let screen = screen(identity) else { return }
        manager.applyOverlayToAllDisplays(kind, from: screen)
    }
}

@MainActor
@Observable
final class OverlayEditorSession {
    struct CopyResult: Equatable {
        var copied: Int
        var total: Int
    }

    struct Drag {
        var selection: OverlaySelection
        var startRect: CGRect
        var rect: CGRect
        var snap: MonitorSnapResult
        var didMove = false
    }

    /// What releasing the add strip's drag would do right now. Rects are in board pixels: a widget's
    /// raw footprint, a singleton's visible rectangle.
    enum AddDrop: Equatable {
        case outside
        case widget(MonitorWidgetKind, MonitorWidgetSize, landing: CGRect, guideX: MonitorSnapGuide?, guideY: MonitorSnapGuide?)
        case noRoom(MonitorWidgetKind, footprint: CGRect)
        case singleton(OverlaySelection, rect: CGRect, guideX: MonitorSnapGuide?, guideY: MonitorSnapGuide?)
    }

    let interaction: InteractionModel
    let data = DataModel()
    private(set) var identity: OverlayEditorIdentity?
    private(set) var selection: OverlaySelection?
    private(set) var overlay = MonitorOverlayConfiguration.default
    private(set) var draft = DraftState.default
    private(set) var logicalSize = CGSize(width: 1, height: 1)
    private(set) var safeArea = MonitorSafeAreaInsets.none
    private(set) var drag: Drag?
    private(set) var addDrop: AddDrop?
    /// The last add-strip drag was released where no widget fits; cleared by the next drag or board edit.
    private(set) var addDropRejected = false
    /// Bumps each time an add or a drop puts an object on the canvas and selects it.
    private(set) var landingToken = 0
    /// Bumps on a click on a canvas object or a layer row, the only gestures that open the inspector.
    private(set) var inspectorRequest = 0
    private(set) var isActive = false
    private(set) var gestureGeneration = 0
    var renderScale: CGFloat = 1 {
        didSet { interaction.renderScale = renderScale }
    }

    private(set) var preview = MonitorBoardPreview(mode: .snapshot)
    /// Widgets an edit took off the board, each with its index there; called before the debounced write.
    @ObservationIgnored var onWidgetsRemoved: (@MainActor ([(placement: MonitorWidgetPlacement, index: Int)]) -> Void)?
    /// What Remove All took off, as it was just before; `onWidgetsRemoved` stays silent for it.
    @ObservationIgnored var onObjectsRemoved: (@MainActor (OverlayObjects) -> Void)?
    @ObservationIgnored var onObjectMoved: (@MainActor (OverlayEditorIdentity, OverlayPositionMove) -> Void)?
    private struct KeyboardMove {
        let selection: OverlaySelection
        let direction: MonitorBoardPlacementDirection
        let id = UUID()
    }

    @ObservationIgnored private var keyboardMove: KeyboardMove?
    @ObservationIgnored private var keyboardMoveInProgress = false
    @ObservationIgnored private var store: (any OverlayEditorStore)?
    @ObservationIgnored private var pendingBoard: MonitorBoardConfiguration?
    @ObservationIgnored private var persistTask: Task<Void, Never>?
    @ObservationIgnored private var landingUnclaimed = false
    @ObservationIgnored private let defaults: UserDefaults
    private static let persistDebounce: Duration = .milliseconds(250)

    init(defaults: UserDefaults = .appScoped()) {
        self.defaults = defaults
        interaction = InteractionModel(configuration: .default)
    }

    func transition(to identity: OverlayEditorIdentity?, store: any OverlayEditorStore, editing: Bool) {
        detach()
        self.store = store
        if self.identity != identity {
            selection = nil
        }
        self.identity = identity
        guard let identity, let snapshot = store.read(identity) else { return }
        load(snapshot)
        isActive = editing
        bind()
        interaction.setEditing(editing)
    }

    func capturePreview() {
        let mode = defaults.string(forKey: MonitorBoardPreviewMode.defaultsKey)
            .flatMap(MonitorBoardPreviewMode.init(rawValue:)) ?? .snapshot
        preview = MonitorBoardPreview.resolve(mode: mode, latest: OverlayController.shared.lastDeliveredData)
    }

    func detach() {
        endKeyboardMove()
        flushPendingEdits()
        interaction.endDrag(bypassSnap: false)
        endDrag()
        addDrop = nil
        addDropRejected = false
        // Ending a board gesture emits its final placement while the old writer is still bound.
        flushPendingEdits()
        isActive = false
        gestureGeneration += 1
        interaction.onConfigurationEdited = nil
        interaction.onSelectionChanged = nil
        interaction.setEditing(false)
        store = nil
    }

    private func load(_ snapshot: OverlayEditorSnapshot) {
        overlay = snapshot.overlay
        logicalSize = snapshot.logicalSize
        safeArea = snapshot.safeArea
        draft = DraftState.from(config: snapshot.configuration, weather: snapshot.weather, fallbackHasPreviewSource: false)
        interaction.safeArea = safeArea
        interaction.boardSize = logicalSize
        interaction.apply(configuration: overlay.board)
        if case let .widget(id) = selection, !interaction.placements.contains(where: { $0.id == id }) {
            selection = nil
        }
    }

    private func bind() {
        interaction.onConfigurationEdited = { [weak self] board in self?.scheduleBoard(board) }
        interaction.onSelectionChanged = { [weak self] id in
            guard let self else { return }
            let next = id.map(OverlaySelection.widget)
            if next != selection {
                endKeyboardMove()
            }
            if let id {
                selection = .widget(id)
            } else if case .widget = selection {
                selection = nil
            }
        }
        if case let .widget(id) = selection {
            interaction.select(id)
        }
    }

    func refreshAppliedConfiguration() {
        guard let identity, let snapshot = store?.read(identity) else { return }
        draft = DraftState.from(config: snapshot.configuration, weather: snapshot.weather, fallbackHasPreviewSource: false)
        guard pendingBoard == nil, interaction.drag == nil, drag == nil else { return }
        if snapshot.overlay != overlay || snapshot.logicalSize != logicalSize || snapshot.safeArea != safeArea {
            endKeyboardMove()
            load(snapshot)
        }
    }

    func select(_ next: OverlaySelection?) {
        if next != selection {
            endKeyboardMove()
        }
        if case let .widget(id) = next {
            interaction.select(id)
        } else {
            interaction.select(nil)
        }
        selection = next
    }

    func requestInspector() {
        inspectorRequest += 1
    }

    /// `translation` is press to release in board points; under 3pt on screen the gesture was a click, not a drag.
    func isClick(_ translation: CGSize) -> Bool {
        hypot(translation.width, translation.height) * OverlayGeometry.validScale(renderScale) < 3
    }

    func deleteSelection() {
        endKeyboardMove()
        guard isActive, case let .widget(id) = selection else { return }
        interaction.perform(.delete(id: id))
    }

    var boardEnabled: Bool {
        overlay.enabled
    }

    func setBoardEnabled(_ enabled: Bool) {
        endKeyboardMove()
        guard let identity, let store, let persisted = store.read(identity)?.overlay.enabled, persisted != enabled else {
            return
        }
        overlay.enabled = enabled
        store.writeOverlayEnabled(enabled, for: identity)
    }

    /// What the eye button reads: whether the board, the clock, music or the effect shows on the display.
    static func overlaysVisible(_ overlay: MonitorOverlayConfiguration, effect: ParticleEffect) -> Bool {
        #if MAS_BUILD
        overlay.enabled || overlay.clock.enabled || effect != .none
        #else
        overlay.enabled || overlay.clock.enabled || overlay.music.enabled || effect != .none
        #endif
    }

    var overlaysVisible: Bool {
        Self.overlaysVisible(overlay, effect: draft.selectedParticleEffect)
    }

    /// The layers the eye turned off on one display.
    private struct HiddenLayers {
        var board = false
        var clock = false
        var music = false
        /// `.none` when the effect layer was off.
        var effect = ParticleEffect.none
    }

    /// By display fingerprint, in memory only: after a relaunch Show Overlays has nothing to restore but the board.
    private static var hiddenLayers: [String: HiddenLayers] = [:]

    private static func lastEffectKey(_ identity: OverlayEditorIdentity) -> String {
        "Overlay.LastParticleEffect.\(identity.fingerprint)"
    }

    func setAllOverlaysVisible(_ visible: Bool) {
        endKeyboardMove()
        guard let identity, let store else { return }
        Self.setAllOverlaysVisible(visible, for: identity, in: store, defaults: defaults)
        guard let latest = store.read(identity)?.overlay else { return }
        overlay.enabled = latest.enabled
        overlay.clock = latest.clock
        overlay.music = latest.music
        refreshAppliedConfiguration()
    }

    /// Writes only the layers that change, so a layer left off stays off across a hide and show.
    static func setAllOverlaysVisible(
        _ visible: Bool, for identity: OverlayEditorIdentity, in store: any OverlayEditorStore, defaults: UserDefaults = .appScoped()
    ) {
        guard let snapshot = store.read(identity) else { return }
        var overlay = snapshot.overlay
        let effect = snapshot.weather.particleEffect
        if visible {
            let hidden = hiddenLayers.removeValue(forKey: identity.fingerprint) ?? HiddenLayers(board: true)
            if hidden.board, !overlay.enabled {
                store.writeOverlayEnabled(true, for: identity)
            }
            if hidden.clock, !overlay.clock.enabled {
                overlay.clock.enabled = true
                store.writeClock(overlay.clock, for: identity)
            }
            #if !MAS_BUILD
            if hidden.music, !overlay.music.enabled {
                overlay.music.enabled = true
                store.writeMusic(overlay.music, for: identity)
            }
            #endif
            if hidden.effect != .none, effect == .none {
                store.writeEffect(hidden.effect, for: identity)
            }
            return
        }
        // A second hide adds to what the first one put away.
        var hidden = hiddenLayers[identity.fingerprint] ?? HiddenLayers()
        if overlay.enabled {
            hidden.board = true
            store.writeOverlayEnabled(false, for: identity)
        }
        if overlay.clock.enabled {
            hidden.clock = true
            overlay.clock.enabled = false
            store.writeClock(overlay.clock, for: identity)
        }
        // The App Store edition has no music layer; a saved one is left as written.
        #if !MAS_BUILD
        if overlay.music.enabled {
            hidden.music = true
            overlay.music.enabled = false
            store.writeMusic(overlay.music, for: identity)
        }
        #endif
        if effect != .none {
            hidden.effect = effect
            // What the effect layer's own switch turns back on.
            defaults.set(effect.rawValue, forKey: lastEffectKey(identity))
            store.writeEffect(.none, for: identity)
        }
        hiddenLayers[identity.fingerprint] = hidden
    }

    func setMusicEnabled(_ enabled: Bool) {
        endKeyboardMove()
        guard let identity, let store, var next = store.read(identity)?.overlay.music, next.enabled != enabled else {
            return
        }
        next.enabled = enabled
        overlay.music = next
        store.writeMusic(next, for: identity)
    }

    func setClockEnabled(_ enabled: Bool) {
        endKeyboardMove()
        guard let identity, let store, var next = store.read(identity)?.overlay.clock, next.enabled != enabled else {
            return
        }
        next.enabled = enabled
        overlay.clock = next
        store.writeClock(next, for: identity)
    }

    /// `overlay.enabled` gates the whole board, so adding into a switched-off board would write a
    /// widget nothing renders. `origin` nil = the board's first free spot.
    @discardableResult
    func addWidget(kind: MonitorWidgetKind, size: MonitorWidgetSize? = nil, at origin: CGPoint? = nil) -> Bool {
        endKeyboardMove()
        let added = origin.map { interaction.addWidget(kind: kind, size: size, at: $0) } ?? interaction.addWidget(kind: kind, size: size)
        if added, !overlay.enabled, let identity, let store {
            overlay.enabled = true
            store.writeOverlayEnabled(true, for: identity)
        }
        if added, interaction.selectedID != nil {
            landed()
        }
        return added
    }

    /// The add strip's click on music or the clock: on where it last was, and selected.
    func addSingleton(_ selection: OverlaySelection) {
        let wasOn: Bool
        switch selection {
        case .music:
            wasOn = overlay.music.enabled
            setMusicEnabled(true)
        case .clock:
            wasOn = overlay.clock.enabled
            setClockEnabled(true)
        case .board, .widget, .effect:
            return
        }
        select(selection)
        if !wasOn, selection == .music ? overlay.music.enabled : overlay.clock.enabled {
            landed()
        }
    }

    private func landed() {
        landingToken += 1
        landingUnclaimed = true
    }

    /// The selected object's chrome takes the latest landing once, to play it; later calls get false.
    func claimLanding() -> Bool {
        defer { landingUnclaimed = false }
        return landingUnclaimed
    }

    func removeWidget(id: UUID) {
        endKeyboardMove()
        guard isActive else { return }
        interaction.perform(.delete(id: id))
    }

    /// The canvas remove button and VoiceOver Remove on music or the clock: the layer turns off.
    func removeSingleton(_ selection: OverlaySelection) {
        endKeyboardMove()
        guard isActive else { return }
        switch selection {
        case .music: setMusicEnabled(false)
        case .clock: setClockEnabled(false)
        case .board, .widget, .effect: return
        }
    }

    /// Whether Remove All has anything to take off.
    var hasObjects: Bool {
        #if MAS_BUILD
        interaction.placements.contains(where: \.kind.isAvailableInEdition) || overlay.clock.enabled || effectVisible
        #else
        !interaction.placements.isEmpty || overlay.clock.enabled || overlay.music.enabled || effectVisible
        #endif
    }

    /// Takes every widget, the clock, music and the effect off this display.
    func removeAllObjects() {
        endKeyboardMove()
        guard isActive, let identity, let store else { return }
        // A live gesture blocks reloading the cleared board, and its end would write the old placements back.
        interaction.endDrag(bypassSnap: false)
        endDrag()
        addDrop = nil
        addDropRejected = false
        gestureGeneration += 1
        flushPendingEdits()
        guard let snapshot = store.read(identity) else { return }
        // Show Overlays must not bring back what Remove All just took off.
        Self.hiddenLayers[identity.fingerprint] = nil
        let removed = OverlayObjects(overlay: snapshot.overlay, weather: snapshot.weather)
        // Straight to the store: through the canvas each widget would be reported to `onWidgetsRemoved` on its own.
        // Cards this edition cannot show stay in the saved board, so a backup restored in another edition keeps them.
        if removed.widgets.contains(where: \.kind.isAvailableInEdition) {
            var board = snapshot.overlay.board
            board.widgets.removeAll(where: \.kind.isAvailableInEdition)
            store.writeBoard(board, for: identity)
        }
        setClockEnabled(false)
        // The App Store edition has no music layer to remove; a saved one is left as written.
        #if !MAS_BUILD
        setMusicEnabled(false)
        #endif
        if removed.effect != .none {
            setEffectVisible(false)
        }
        refreshAppliedConfiguration()
        onObjectsRemoved?(removed)
    }

    var hasUnrecordedMovement: Bool {
        drag?.didMove == true || interaction.drag?.didMove == true
    }

    func endKeyboardMove() {
        keyboardMove = nil
    }

    /// Finish a live gesture before the stack chooses its newest command.
    func prepareForUndo() {
        endKeyboardMove()
        interaction.endDrag(bypassSnap: false)
        endDrag()
        flushPendingEdits()
        gestureGeneration += 1 // Reject callbacks from the pre-Undo pointer gesture.
    }

    func moveSelection(_ direction: MonitorBoardPlacementDirection, isRepeat: Bool = false) {
        guard isActive, let selection else { return }
        if !isRepeat || keyboardMove?.selection != selection || keyboardMove?.direction != direction {
            keyboardMove = KeyboardMove(selection: selection, direction: direction)
        }
        keyboardMoveInProgress = true
        defer { keyboardMoveInProgress = false }
        if case let .widget(id) = selection {
            interaction.moveWidget(id: id, direction: direction)
        } else if selection == .music || selection == .clock {
            let delta = switch direction {
            case .left: CGSize(width: -10, height: 0)
            case .right: CGSize(width: 10, height: 0)
            case .up: CGSize(width: 0, height: -10)
            case .down: CGSize(width: 0, height: 10)
            }
            updateDrag(selection, translation: delta, bypassSnap: true)
            endDrag()
        }
    }

    private func scheduleBoard(_ board: MonitorBoardConfiguration) {
        var movement = OverlayPositionMove.widgetMove(from: overlay.board, to: board)
        if !keyboardMoveInProgress {
            endKeyboardMove()
        }
        movement?.keyboardGroup = keyboardMoveInProgress ? keyboardMove?.id : nil
        let kept = Set(board.widgets.map(\.id))
        let removed = overlay.board.widgets.enumerated()
            .filter { !kept.contains($0.element.id) }
            .map { (placement: $0.element, index: $0.offset) }
        overlay.board = board
        pendingBoard = board
        addDropRejected = false
        persistTask?.cancel()
        persistTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: Self.persistDebounce) } catch { return }
            guard !Task.isCancelled else { return }
            self?.flushPendingEdits()
        }
        if let movement, let identity {
            onObjectMoved?(identity, movement)
        } else {
            endKeyboardMove()
        }
        if !removed.isEmpty {
            onWidgetsRemoved?(removed)
        }
    }

    func flushPendingEdits() {
        persistTask?.cancel()
        persistTask = nil
        guard let board = pendingBoard, let identity, let store else { return }
        pendingBoard = nil
        store.writeBoard(board, for: identity)
    }

    /// Flushes first: the debounced canvas write carries the whole board and would revert this edit.
    func editBoard(_ edit: (inout MonitorBoardConfiguration) -> Void) {
        endKeyboardMove()
        flushPendingEdits()
        guard let identity, let store, var board = store.read(identity)?.overlay.board else { return }
        edit(&board)
        store.writeBoard(board, for: identity)
        refreshAppliedConfiguration()
    }

    func rect(for selection: OverlaySelection) -> CGRect {
        if let drag, drag.selection == selection {
            return drag.rect
        }
        switch selection {
        case .music: return OverlayGeometry.musicRect(overlay.music, logicalSize: logicalSize, safeArea: safeArea)
        case .clock: return OverlayGeometry.clockRect(overlay.clock, logicalSize: logicalSize, safeArea: safeArea)
        case .board, .widget, .effect: return .zero
        }
    }

    func updateDrag(_ selection: OverlaySelection, translation: CGSize, bypassSnap: Bool) {
        guard isActive, selection == .music || selection == .clock else { return }
        if drag == nil {
            if !keyboardMoveInProgress {
                endKeyboardMove()
            }
            select(selection)
            let start = rect(for: selection)
            drag = Drag(selection: selection, startRect: start, rect: start,
                        snap: MonitorSnapResult(origin: start.origin, snappedX: false, snappedY: false, guideX: nil, guideY: nil))
        }
        guard var drag, drag.selection == selection else { return }
        guard translation != .zero || drag.didMove else { return }
        drag.didMove = true
        let placed = place(selection, free: drag.startRect.offsetBy(dx: translation.width, dy: translation.height),
                           bypassSnap: bypassSnap)
        drag.rect = placed.rect
        drag.snap = placed.snap
        self.drag = drag
    }

    /// Snaps a music or clock rectangle and keeps it on the board; a guide the clamp moved off is dropped.
    private func place(_ selection: OverlaySelection, free: CGRect, bypassSnap: Bool) -> (rect: CGRect, snap: MonitorSnapResult) {
        var snap = OverlayGeometry.snap(freeRect: free, geometry: interaction.geometry,
                                        candidates: overlay.enabled ? interaction.items(excluding: nil) : [],
                                        renderScale: renderScale, enabled: !bypassSnap)
        let origin: CGPoint
        if selection == .music {
            let inset = interaction.geometry.tileInset
            let raw = interaction.geometry.clampOrigin(
                CGPoint(x: snap.origin.x - inset, y: snap.origin.y - inset),
                footprint: CGSize(width: free.width + 2 * inset, height: free.height + 2 * inset)
            )
            origin = CGPoint(x: raw.x + inset, y: raw.y + inset)
        } else {
            origin = interaction.geometry.clampOrigin(snap.origin, footprint: free.size)
        }
        if origin.x != snap.origin.x {
            snap.guideX = nil
        }
        if origin.y != snap.origin.y {
            snap.guideY = nil
        }
        return (CGRect(origin: origin, size: free.size), snap)
    }

    func endDrag() {
        guard let drag, let identity, let store else { return }
        self.drag = nil
        guard drag.didMove, let latest = store.read(identity)?.overlay else { return }
        let before = OverlayObjectPosition.read(drag.selection, in: latest)
        switch drag.selection {
        case .music:
            let next = musicPlaced(at: drag.rect, on: latest.music)
            overlay.music = next
            if next != latest.music {
                store.writeMusic(next, for: identity)
            }
        case .clock:
            let next = clockPlaced(at: drag.rect, on: latest.clock)
            overlay.clock = next
            if next != latest.clock {
                store.writeClock(next, for: identity)
            }
        case .board, .widget, .effect: break
        }
        if let onObjectMoved, let before, let persisted = store.read(identity)?.overlay,
           let after = OverlayObjectPosition.read(drag.selection, in: persisted), before != after {
            onObjectMoved(identity, OverlayPositionMove(selection: drag.selection, before: before, after: after,
                                                        keyboardGroup: keyboardMoveInProgress ? keyboardMove?.id : nil))
        }
    }

    /// Music persists the raw cell origin; `rect` is the visible rectangle, which excludes the gutter.
    private func musicPlaced(at rect: CGRect, on music: MusicOverlayConfiguration) -> MusicOverlayConfiguration {
        let inset = interaction.geometry.tileInset
        let normalized = LayoutEngine.normalized(pixelOrigin: CGPoint(x: rect.minX - inset, y: rect.minY - inset),
                                                 boardSize: logicalSize)
        return MusicOverlayLayout.setting(x: normalized.x, y: normalized.y, on: music)
    }

    private func clockPlaced(at rect: CGRect, on clock: ClockOverlayConfiguration) -> ClockOverlayConfiguration {
        ClockOverlayLayout.placing(clock, origin: rect.origin, canvas: logicalSize, referenceWidth: 0, safeArea: safeArea)
    }

    /// `boardPoint` nil = the pointer is off the canvas.
    func updateAddDrag(_ item: OverlayAddItem, size: MonitorWidgetSize? = nil, boardPoint: CGPoint?, bypassSnap: Bool) {
        guard isActive else { return }
        addDropRejected = false
        guard let point = boardPoint else {
            addDrop = .outside
            return
        }
        switch item {
        case let .widget(kind):
            let size = size ?? InteractionModel.defaultSize(for: kind)
            let drop = OverlayGeometry.widgetDrop(kind: kind, size: size, at: point, geometry: interaction.geometry, items: interaction.items(excluding: nil),
                                                  renderScale: renderScale, snaps: !bypassSnap)
            if let landing = drop.landing {
                addDrop = .widget(kind, size, landing: CGRect(origin: landing, size: drop.footprint.size),
                                  guideX: drop.guideX, guideY: drop.guideY)
            } else {
                addDrop = .noRoom(kind, footprint: drop.footprint)
            }
        case .music, .clock:
            let selection: OverlaySelection = item == .music ? .music : .clock
            let size = rect(for: selection).size
            let free = CGRect(origin: CGPoint(x: point.x - size.width / 2, y: point.y - size.height / 2), size: size)
            let placed = place(selection, free: free, bypassSnap: bypassSnap)
            addDrop = .singleton(selection, rect: placed.rect, guideX: placed.snap.guideX, guideY: placed.snap.guideY)
        }
    }

    /// `commit` false cancels. True when the release put something on the canvas or turned it on.
    @discardableResult
    func endAddDrag(commit: Bool) -> Bool {
        endKeyboardMove()
        guard let drop = addDrop else { return false }
        addDrop = nil
        guard commit, isActive else { return false }
        switch drop {
        case .outside:
            return false
        case .noRoom:
            addDropRejected = true
            return false
        case let .widget(kind, size, landing, _, _):
            return addWidget(kind: kind, size: size, at: landing.origin)
        case let .singleton(selection, rect, _, _):
            return placeSingleton(selection, at: rect)
        }
    }

    /// Turns music or the clock on at `rect` (its visible rectangle) in one write, and selects it.
    private func placeSingleton(_ selection: OverlaySelection, at rect: CGRect) -> Bool {
        guard let identity, let store, let latest = store.read(identity)?.overlay else { return false }
        switch selection {
        case .music:
            var next = musicPlaced(at: rect, on: latest.music)
            next.enabled = true
            overlay.music = next
            if next != latest.music {
                store.writeMusic(next, for: identity)
            }
        case .clock:
            var clock = latest.clock
            clock.enabled = true
            let next = clockPlaced(at: rect, on: clock)
            overlay.clock = next
            if next != latest.clock {
                store.writeClock(next, for: identity)
            }
        case .board, .widget, .effect:
            return false
        }
        select(selection)
        landed()
        return true
    }

    var effectVisible: Bool {
        draft.selectedParticleEffect != .none
    }

    /// Turning on an effect that already runs keeps it; only an off layer takes the remembered one.
    func setEffectVisible(_ visible: Bool) {
        endKeyboardMove()
        guard let identity, let store, let current = store.read(identity)?.weather.particleEffect,
              (current != .none) != visible else { return }
        let key = Self.lastEffectKey(identity)
        let next: ParticleEffect
        if visible {
            next = defaults.string(forKey: key).flatMap(ParticleEffect.init(rawValue:)) ?? .snow
        } else {
            defaults.set(current.rawValue, forKey: key)
            next = .none
        }
        store.writeEffect(next, for: identity)
        refreshAppliedConfiguration()
    }

    func copyToOtherDisplays(_ kinds: [OverlayKind] = OverlayKind.allCases) -> CopyResult {
        endKeyboardMove()
        guard let identity, let store else { return CopyResult(copied: 0, total: 0) }
        let editing = isActive
        transition(to: identity, store: store, editing: editing)
        let targets = store.displays.filter { $0 != identity }
        let source = store.read(identity)
        for kind in kinds {
            store.copy(kind, from: identity)
        }
        let copied = targets.filter { target in
            guard let source, let actual = store.read(target) else { return false }
            return kinds.allSatisfy { Self.copied($0, from: source, to: actual) }
        }.count
        return CopyResult(copied: copied, total: targets.count)
    }

    /// The fields `ScreenManager.applyOverlayToAllDisplays` writes for each kind.
    private static func copied(_ kind: OverlayKind, from source: OverlayEditorSnapshot, to target: OverlayEditorSnapshot) -> Bool {
        switch kind {
        case .monitor:
            target.overlay.enabled == source.overlay.enabled && target.overlay.level == source.overlay.level
                && target.overlay.board == source.overlay.board
        case .music:
            target.overlay.music == source.overlay.music
        case .clock:
            target.overlay.clock == source.overlay.clock
        case .weather:
            target.weather == source.weather
        }
    }
}
