import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import Testing

@Suite("Layer list arrow keys")
@MainActor
struct LayerNavigatorTests {
    private let widget = UUID()

    private var rows: [OverlayLayerRow] {
        OverlayLayerList.rows(
            placements: [MonitorWidgetPlacement(id: widget, kind: .cpu, size: .small, x: 0, y: 0)],
            boardEnabled: true, clockEnabled: true, musicEnabled: false, effectEnabled: true, selection: nil
        )
    }

    @Test("Up and down step to the neighbouring row, the effect row included")
    func stepsToNeighbours() {
        #expect(rows.map(\.selection) == [.board, .widget(widget), .clock, .effect], "the fixture's rows changed")
        #expect(LayerNavigator.neighbor(of: .widget(widget), in: rows, up: false) == .clock)
        #expect(LayerNavigator.neighbor(of: .widget(widget), in: rows, up: true) == .board)
        #expect(LayerNavigator.neighbor(of: .clock, in: rows, up: false) == .effect)
    }

    @Test("With nothing selected, down takes the first row and up the last")
    func entersFromEitherEnd() {
        #expect(LayerNavigator.neighbor(of: nil, in: rows, up: false) == .board)
        #expect(LayerNavigator.neighbor(of: nil, in: rows, up: true) == .effect)
    }

    @Test("At either end of the list the key is left to others instead of wrapping")
    func stopsAtTheEnds() {
        #expect(LayerNavigator.neighbor(of: .board, in: rows, up: true) == nil)
        #expect(LayerNavigator.neighbor(of: .effect, in: rows, up: false) == nil)
        #expect(LayerNavigator.neighbor(of: nil, in: [], up: false) == nil)
    }
}
