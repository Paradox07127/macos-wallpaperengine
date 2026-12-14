import CoreGraphics
import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import Testing

@Suite("Overlay effect layer in the Layers list")
@MainActor
struct OverlayEffectLayerTests {
    private static let widgets = [
        MonitorWidgetPlacement(kind: .cpu, size: .small, x: 0.1, y: 0.1),
        MonitorWidgetPlacement(kind: .processes, size: .medium, x: 0.5, y: 0.2),
    ]

    @Test("The effect layer is the one last row whatever the board holds, with a switch and no remove button")
    func effectRowStaysLast() {
        let selections: [OverlaySelection?] = [nil, .board, .clock, .effect, .widget(Self.widgets[0].id)]
        for placements in [Self.widgets, Self.widgets.reversed(), []] {
            for effectEnabled in [false, true] {
                for selection in selections {
                    let rows = OverlayLayerList.rows(placements: placements, boardEnabled: true, clockEnabled: false,
                                                     musicEnabled: true, effectEnabled: effectEnabled, selection: selection)
                    #expect(rows.last == OverlayLayerRow(selection: .effect, kind: .effect, action: .toggle(isOn: effectEnabled)),
                            "with \(placements.count) widgets and \(String(describing: selection)) selected the list ends in \(String(describing: rows.last))")
                    #expect(rows.count { $0.kind == .effect } == 1, "the effect layer is listed other than once")
                }
            }
        }
    }

    @Test("Remove All leaves the effect on with its row at the bottom of the list, and an effect alone leaves nothing to remove")
    func removeAllKeepsEffectRow() throws {
        let store = EffectLayerStore(widgets: Self.widgets, effect: .rain)
        let suite = try TestScratch.defaultsSuite(prefix: "OverlayEffectLayerTests")
        defer { suite.discard() }
        let session = OverlayEditorSession(defaults: suite.defaults)
        session.transition(to: store.identity, store: store, editing: true)
        defer { session.detach() }
        session.removeAllObjects()
        let rows = OverlayLayerList.rows(placements: session.interaction.placements, boardEnabled: session.boardEnabled,
                                         clockEnabled: session.overlay.clock.enabled, musicEnabled: session.overlay.music.enabled,
                                         effectEnabled: session.effectVisible, selection: session.selection)
        #expect(store.snapshot.weather.particleEffect == .rain, "Remove All turned the effect off")
        #expect(rows.last == OverlayLayerRow(selection: .effect, kind: .effect, action: .toggle(isOn: true)),
                "after Remove All the list ends in \(String(describing: rows.last))")
        #expect(!session.hasObjects, "an effect alone kept Remove All enabled")
    }

    @Test("Selecting the effect layer puts its options in the settings panel at the default spot; selecting a widget switches back")
    func settingsPanelFollowsEffectSelection() throws {
        let store = EffectLayerStore(widgets: Self.widgets, effect: .snow)
        let suite = try TestScratch.defaultsSuite(prefix: "OverlayEffectLayerTests")
        defer { suite.discard() }
        let session = OverlayEditorSession(defaults: suite.defaults)
        session.transition(to: store.identity, store: store, editing: true)
        defer { session.detach() }
        let box = CGRect(x: 20, y: 60, width: 864, height: 558)
        let placements = session.interaction.placements

        session.select(.effect)
        #expect(OverlayLayerList.inspectorContent(for: session.selection) == .effect)
        #expect(ObjectInspector.title(for: session.selection, placements: placements) == String(localized: "Effect Layer", bundle: .appLanguage))
        #expect(OverlayWorkspace.anchor(for: .effect, in: box, session: session) == nil, "the effect layer's panel is pinned to a canvas spot")

        let widget = Self.widgets[1]
        session.select(.widget(widget.id))
        #expect(OverlayLayerList.inspectorContent(for: session.selection) == .widget(widget.id))
        #expect(ObjectInspector.title(for: session.selection, placements: placements) == WidgetFactory.displayName(widget.kind))
        #expect(OverlayWorkspace.anchor(for: .widget(widget.id), in: box, session: session) != nil,
                "a selected widget's panel is not placed beside it")
    }
}

@MainActor
private final class EffectLayerStore: OverlayEditorStore {
    let identity = OverlayEditorIdentity(displayID: 0x41DD_0E01, fingerprint: "effect-layer")
    var snapshot: OverlayEditorSnapshot

    init(widgets: [MonitorWidgetPlacement], effect: ParticleEffect) {
        var weather = WeatherOverlayConfiguration.default
        weather.particleEffect = effect
        snapshot = OverlayEditorSnapshot(overlay: MonitorOverlayConfiguration(enabled: true, board: MonitorBoardConfiguration(widgets: widgets)),
                                         configuration: nil, logicalSize: CGSize(width: 1728, height: 1117), safeArea: .none,
                                         weather: weather)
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

    func writeEffect(_ effect: ParticleEffect, for _: OverlayEditorIdentity) {
        snapshot.weather.particleEffect = effect
    }

    func copy(_: OverlayKind, from _: OverlayEditorIdentity) {}
}
