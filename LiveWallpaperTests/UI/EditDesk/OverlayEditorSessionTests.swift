import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import Testing

@MainActor
@Suite("Overlay editor session")
struct OverlayEditorSessionTests {
    @Test("Closing flushes the pending board edit and commits the current gesture before unbinding")
    func closeCommitsFinalGesture() throws {
        let store = FakeOverlayStore()
        let session = opened(store)
        let placement = try #require(session.interaction.placements.first)
        session.interaction.moveWidget(id: placement.id, direction: .right)
        let start = try session.interaction.pixelOrigin(for: #require(session.interaction.placements.first))
        session.interaction.beginDrag(placement.id, grabOffset: .zero)
        session.interaction.updateDrag(pointInBoard: CGPoint(x: start.x + 180, y: start.y), bypassSnap: true)
        store.watched = session
        store.events = []
        store.boards = []
        session.detach()
        #expect(store.events == ["board 1 bound", "board 1 bound"])
        let nudged = try #require(store.boards.first?.widgets.first)
        #expect(abs(nudged.x * session.logicalSize.width - start.x) < 0.5, "the pending nudge was not written before the gesture ended")
        let saved = try #require(store.snapshots[store.displays[0]]?.overlay.board.widgets.first)
        #expect(abs(saved.x * session.logicalSize.width - start.x - 180) < 0.5)
        #expect(session.interaction.drag == nil)
        #expect(session.interaction.onConfigurationEdited == nil)
        #expect(session.interaction.onSelectionChanged == nil)
        #expect(!session.isActive)
    }

    @Test("Releasing a layer preserves unrelated configuration edited during the drag")
    func releaseUsesCurrentConfiguration() {
        let store = FakeOverlayStore()
        let session = opened(store)
        session.updateDrag(.music, translation: CGSize(width: 80, height: 0), bypassSnap: true)
        store.snapshots[store.displays[0]]?.overlay.music.level = .front
        session.endDrag()
        #expect(session.overlay.music.level == .front)
        #expect(store.snapshots[store.displays[0]]?.overlay.music.level == .front)
        session.updateDrag(.clock, translation: CGSize(width: 80, height: 0), bypassSnap: true)
        store.snapshots[store.displays[0]]?.overlay.clock.level = .front
        session.endDrag()
        #expect(session.overlay.clock.level == .front)
        #expect(store.snapshots[store.displays[0]]?.overlay.clock.level == .front)
        session.detach()
    }

    @Test("A board setting lands the pending canvas edit first and survives the next canvas write")
    func boardEditKeepsPendingCanvasEdit() throws {
        let store = FakeOverlayStore()
        let session = opened(store)
        let id = try #require(session.interaction.placements.first?.id)
        session.interaction.moveWidget(id: id, direction: .right)
        let moved = try #require(session.interaction.placements.first)
        #expect(store.snapshots[store.displays[0]]?.overlay.board.widgets.first != moved)
        session.editBoard { $0.mouseInteractionEnabled = true }
        let saved = try #require(store.snapshots[store.displays[0]]?.overlay.board)
        #expect(saved.widgets.first == moved)
        #expect(saved.mouseInteractionEnabled)
        session.interaction.moveWidget(id: id, direction: .right)
        session.flushPendingEdits()
        #expect(store.snapshots[store.displays[0]]?.overlay.board.mouseInteractionEnabled == true)
        session.detach()
    }

    @Test("Adding places a widget by first fit and reports a full board")
    func addWidgetReportsFullBoard() {
        let store = FakeOverlayStore()
        let session = opened(store)
        #expect(session.addWidget(kind: .gpu))
        #expect(session.interaction.placements.count == 2)
        #expect(session.interaction.placements.last?.kind == .gpu)
        session.detach()

        store.snapshots[store.displays[1]]?.logicalSize = CGSize(width: 200, height: 200)
        session.transition(to: store.displays[1], store: store, editing: true)
        #expect(!session.addWidget(kind: .gpu))
        #expect(session.interaction.placements.count == 1)
        session.detach()
    }

    @Test("Where nothing fits the drop reports no room, and releasing there adds nothing")
    func dropWithoutRoom() throws {
        let store = FakeOverlayStore()
        let tiles = (0 ..< 12).map {
            MonitorWidgetPlacement(kind: .cpu, size: .small, x: Double($0 % 4) * 186 / 744, y: Double($0 / 4) * 186 / 558)
        }
        store.snapshots[store.displays[1]]?.logicalSize = CGSize(width: 744, height: 558)
        store.snapshots[store.displays[1]]?.overlay.board = MonitorBoardConfiguration(widgets: tiles)
        let session = OverlayEditorSession()
        session.transition(to: store.displays[1], store: store, editing: true)
        session.updateAddDrag(.widget(.gpu), boardPoint: CGPoint(x: 372, y: 279), bypassSnap: false)
        guard case let .noRoom(kind, footprint)? = session.addDrop else {
            Issue.record("expected no room: \(String(describing: session.addDrop))")
            return session.detach()
        }
        #expect(kind == .gpu)
        #expect(Self.same(footprint, CGRect(x: 279, y: 186, width: 186, height: 186)), "footprint at \(footprint)")
        store.events = []
        #expect(!session.endAddDrag(commit: true))
        #expect(session.addDropRejected)
        #expect(session.interaction.placements.count == 12)
        session.flushPendingEdits()
        #expect(!store.events.contains { $0.hasPrefix("board") })
        try session.removeWidget(id: #require(session.interaction.placements.first?.id))
        #expect(!session.addDropRejected, "a board edit left the no-room notice up")
        session.detach()
    }

    @Test("A drag with snapping bypassed lands where the pointer left it, beside the guide it would otherwise take")
    func bypassedDragDoesNotSnap() {
        let store = FakeOverlayStore()
        let session = opened(store)
        let start = session.rect(for: .clock)
        let centred = session.interaction.geometry.safeRect.midX - start.width / 2
        let translation = CGSize(width: centred + 2 - start.minX, height: 0)

        session.updateDrag(.clock, translation: translation, bypassSnap: false)
        #expect(abs((session.drag?.rect.minX ?? 0) - centred) < 0.001)
        session.endDrag()

        let moved = session.rect(for: .clock)
        session.updateDrag(.clock, translation: CGSize(width: centred + 2 - moved.minX, height: 0), bypassSnap: true)
        #expect(abs((session.drag?.rect.minX ?? 0) - centred - 2) < 0.001)
        session.endDrag()
        session.detach()
    }

    @Test("Hiding overlays turns the board, clock and music off; showing them puts each back as it was")
    func hideAllRestoresEachLayer() {
        let store = FakeOverlayStore()
        let display = store.displays[2]
        store.snapshots[display]?.overlay.music.enabled = false
        let session = OverlayEditorSession()
        session.transition(to: display, store: store, editing: true)

        session.setAllOverlaysVisible(false)
        let hidden = store.snapshots[display]?.overlay
        #expect(hidden?.enabled == false && hidden?.clock.enabled == false && hidden?.music.enabled == false)
        #expect(!session.boardEnabled && !session.overlay.clock.enabled)

        session.setAllOverlaysVisible(true)
        let shown = store.snapshots[display]?.overlay
        #expect(shown?.enabled == true)
        #expect(shown?.clock.enabled == true, "the clock was on before hiding")
        #expect(shown?.music.enabled == false, "music was off before hiding and came back on")
        #expect(session.boardEnabled && session.overlay.clock.enabled && !session.overlay.music.enabled)
        session.detach()
    }

    @Test("Hiding overlays twice keeps what the first hide put away")
    func hidingTwiceKeepsTheFirstHide() {
        let store = FakeOverlayStore()
        let display = store.displays[2]
        let session = OverlayEditorSession()
        session.transition(to: display, store: store, editing: true)
        session.setAllOverlaysVisible(false)
        session.setAllOverlaysVisible(false)
        session.setAllOverlaysVisible(true)
        let shown = store.snapshots[display]?.overlay
        #expect(shown?.enabled == true && shown?.clock.enabled == true && shown?.music.enabled == true,
                "a second hide forgot the layers the first one turned off")
        session.detach()
    }

    @Test("Remove All while overlays are hidden leaves nothing for Show Overlays to bring back")
    func removeAllWhileHiddenForgetsTheHiddenLayers() {
        let store = FakeOverlayStore()
        let display = store.displays[2]
        let session = OverlayEditorSession()
        session.transition(to: display, store: store, editing: true)
        session.setAllOverlaysVisible(false)
        session.removeAllObjects()
        session.setAllOverlaysVisible(true)
        let shown = store.snapshots[display]?.overlay
        #expect(shown?.clock.enabled == false && shown?.music.enabled == false,
                "Show Overlays brought back layers Remove All took off")
        session.detach()
    }

    @Test("Overlays hidden before a relaunch come back layer by layer when shown again, and the record goes")
    func hiddenLayersSurviveARelaunch() throws {
        let suite = "OverlayEditorSessionTests.\(#function)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = FakeOverlayStore()
        let display = store.displays[0]
        store.snapshots[display]?.overlay.music.enabled = false
        let before = OverlayEditorSession(defaults: defaults)
        before.transition(to: display, store: store, editing: true)
        before.setAllOverlaysVisible(false)
        before.detach()
        let key = "Overlay.HiddenLayers.\(display.fingerprint)"
        #expect(defaults.dictionary(forKey: key) != nil, "hiding kept what it turned off only in memory")

        let after = OverlayEditorSession(defaults: defaults)
        after.transition(to: display, store: store, editing: true)
        after.setAllOverlaysVisible(true)
        let shown = store.snapshots[display]
        #expect(shown?.overlay.enabled == true && shown?.overlay.clock.enabled == true)
        #expect(shown?.overlay.music.enabled == false, "music was off before hiding and came back on")
        #expect(shown?.weather.particleEffect == .snow)
        #expect(defaults.object(forKey: key) == nil, "showing left the hidden-layer record behind")
        after.detach()
    }

    @Test("Remove All drops the saved hidden-layer record")
    func removeAllDropsTheSavedHiddenLayers() throws {
        let suite = "OverlayEditorSessionTests.\(#function)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = FakeOverlayStore()
        let display = store.displays[2]
        let session = OverlayEditorSession(defaults: defaults)
        session.transition(to: display, store: store, editing: true)
        session.setAllOverlaysVisible(false)
        let key = "Overlay.HiddenLayers.\(display.fingerprint)"
        #expect(defaults.dictionary(forKey: key) != nil, "hiding kept what it turned off only in memory")
        session.removeAllObjects()
        #expect(defaults.object(forKey: key) == nil, "Remove All left the hidden-layer record for a later Show Overlays")
        session.detach()
    }

    @Test("A clock on a switched-off board counts as showing; hiding and showing it leaves the board off")
    func clockAloneCountsAsShowing() {
        let store = FakeOverlayStore()
        let display = store.displays[2]
        store.snapshots[display]?.overlay.enabled = false
        store.snapshots[display]?.overlay.music.enabled = false
        let session = OverlayEditorSession()
        session.transition(to: display, store: store, editing: true)
        #expect(session.overlaysVisible, "the eye offered Show Overlays with a clock on screen")
        session.setAllOverlaysVisible(false)
        #expect(store.snapshots[display]?.overlay.clock.enabled == false)
        #expect(!session.overlaysVisible)
        session.setAllOverlaysVisible(true)
        let shown = store.snapshots[display]?.overlay
        #expect(shown?.clock.enabled == true)
        #expect(shown?.enabled == false, "showing overlays switched on a board that was off before hiding")
        session.detach()
    }

    @Test("Hiding overlays takes the effect layer off too, and showing them puts the same effect back")
    func hideAllIncludesTheEffect() throws {
        let suite = "OverlayEditorSessionTests.\(#function)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = FakeOverlayStore()
        let display = store.displays[0]
        store.snapshots[display]?.weather.particleEffect = .rain
        let session = OverlayEditorSession(defaults: defaults)
        session.transition(to: display, store: store, editing: true)
        session.setAllOverlaysVisible(false)
        #expect(store.snapshots[display]?.weather.particleEffect == ParticleEffect.none, "the effect kept running with overlays hidden")
        session.setAllOverlaysVisible(true)
        #expect(store.snapshots[display]?.weather.particleEffect == .rain)
        session.detach()
    }

    @Test("Turning the effect layer on while it already shows keeps the effect that runs")
    func enablingAShowingEffectKeepsIt() throws {
        let suite = "OverlayEditorSessionTests.\(#function)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = FakeOverlayStore()
        let display = store.displays[0]
        store.snapshots[display]?.weather.particleEffect = .rain
        let session = OverlayEditorSession(defaults: defaults)
        session.transition(to: display, store: store, editing: true)
        session.setEffectVisible(true)
        #expect(store.snapshots[display]?.weather.particleEffect == .rain, "the running effect was replaced by a remembered one")
        session.detach()
    }

    @Test("A widget that does not fit leaves a switched-off board off")
    func rejectedAddLeavesTheBoardOff() {
        let store = FakeOverlayStore()
        let display = store.displays[1]
        store.snapshots[display]?.logicalSize = CGSize(width: 200, height: 200)
        store.snapshots[display]?.overlay.enabled = false
        let session = OverlayEditorSession()
        session.transition(to: display, store: store, editing: true)
        #expect(!session.addWidget(kind: .gpu))
        #expect(store.snapshots[display]?.overlay.enabled == false, "a rejected add switched the board on")
        session.detach()
    }

    private static func same(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
        abs(lhs.minX - rhs.minX) < 0.001 && abs(lhs.minY - rhs.minY) < 0.001
            && abs(lhs.width - rhs.width) < 0.001 && abs(lhs.height - rhs.height) < 0.001
    }

    private func opened(_ store: FakeOverlayStore) -> OverlayEditorSession {
        let session = OverlayEditorSession()
        session.transition(to: store.displays[0], store: store, editing: true)
        return session
    }
}

@MainActor
private final class FakeOverlayStore: OverlayEditorStore {
    let displays = (1 ... 3).map { OverlayEditorIdentity(displayID: UInt32($0), fingerprint: "screen-\($0)") }
    var snapshots: [OverlayEditorIdentity: OverlayEditorSnapshot] = [:]
    var events: [String] = []
    /// When set, each event also says whether this session's canvas was still bound to its board.
    weak var watched: OverlayEditorSession?
    var boards: [MonitorBoardConfiguration] = []
    var copiedKinds: [OverlayKind] = []

    init() {
        for identity in displays {
            var music = MusicOverlayConfiguration.default
            music.enabled = true
            music.x = 0.55
            music.y = 0.6
            var clock = ClockOverlayConfiguration.default
            clock.enabled = true
            clock.x = 0.1
            clock.y = 0.1
            let config = ScreenConfiguration(screenID: identity.displayID,
                                             wallpaper: .html(source: .inline("Test"), config: .default))
            snapshots[identity] = OverlayEditorSnapshot(
                overlay: MonitorOverlayConfiguration(enabled: true, music: music, clock: clock,
                                                     board: MonitorBoardConfiguration(widgets: [MonitorWidgetPlacement(kind: .cpu, size: .small, x: 0.3, y: 0.3)])),
                configuration: identity.displayID == 3 ? nil : config,
                logicalSize: CGSize(width: 2400, height: 1800), safeArea: .none,
                weather: identity.displayID == 1 ? WeatherOverlayConfiguration(particleEffect: .snow, particleDensity: 2) : .default
            )
        }
    }

    private func log(_ event: String) {
        if let watched {
            events.append("\(event) \(watched.interaction.onConfigurationEdited == nil ? "unbound" : "bound")")
        } else {
            events.append(event)
        }
    }

    func read(_ identity: OverlayEditorIdentity) -> OverlayEditorSnapshot? {
        log("read \(identity.displayID)")
        return snapshots[identity]
    }

    func writeBoard(_ board: MonitorBoardConfiguration, for identity: OverlayEditorIdentity) {
        log("board \(identity.displayID)")
        boards.append(board)
        snapshots[identity]?.overlay.board = board
    }

    func writeOverlayEnabled(_ enabled: Bool, for identity: OverlayEditorIdentity) {
        log("enabled \(identity.displayID)")
        snapshots[identity]?.overlay.enabled = enabled
    }

    func writeMusic(_ music: MusicOverlayConfiguration, for identity: OverlayEditorIdentity) {
        log("music \(identity.displayID)")
        snapshots[identity]?.overlay.music = music
    }

    func writeClock(_ clock: ClockOverlayConfiguration, for identity: OverlayEditorIdentity) {
        log("clock \(identity.displayID)")
        snapshots[identity]?.overlay.clock = clock
    }

    func writeEffect(_ effect: ParticleEffect, for identity: OverlayEditorIdentity) {
        log("effect \(identity.displayID)")
        snapshots[identity]?.weather.particleEffect = effect
    }

    func copy(_ kind: OverlayKind, from identity: OverlayEditorIdentity) {
        log("copy \(kind)")
        copiedKinds.append(kind)
        guard let source = snapshots[identity] else { return }
        for target in displays where target != identity {
            switch kind {
            case .monitor:
                snapshots[target]?.overlay.enabled = source.overlay.enabled
                snapshots[target]?.overlay.level = source.overlay.level
                snapshots[target]?.overlay.board = source.overlay.board
            case .music: snapshots[target]?.overlay.music = source.overlay.music
            case .clock: snapshots[target]?.overlay.clock = source.overlay.clock
            case .weather: snapshots[target]?.weather = source.weather
            }
        }
    }
}
