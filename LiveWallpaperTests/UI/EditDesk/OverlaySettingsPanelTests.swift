import CoreGraphics
import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import Testing

@Suite("Overlay settings panel")
@MainActor
struct OverlaySettingsPanelTests {
    @Test("A selected object gets the settings panel under its name; with nothing selected there is no panel")
    func panelFollowsSelection() {
        let widget = MonitorWidgetPlacement(kind: .cpu, size: .small, x: 0.1, y: 0.1)
        #expect(ObjectInspector.title(for: nil, placements: [widget]) == nil, "an empty selection still shows a panel")
        #expect(ObjectInspector.title(for: .widget(widget.id), placements: [widget]) == WidgetFactory.displayName(.cpu))
        #expect(ObjectInspector.title(for: .clock, placements: []) == String(localized: "Clock", bundle: .appLanguage))
        #expect(ObjectInspector.title(for: .widget(UUID()), placements: [widget]) == nil, "a removed widget keeps a panel with no settings")
    }

    @Test("An object under the panel's top-right corner sends the panel to the top left")
    func panelMovesOffTheSelection() {
        let column = CGSize(width: 1200, height: 700)
        let topRight = CGRect(x: 1000, y: 40, width: 120, height: 80)
        #expect(OverlayWorkspace.settingsPanelEdge(object: topRight, column: column, mode: .small) == .leading,
                "the panel covers the object it is editing")
        let topLeft = CGRect(x: 40, y: 40, width: 120, height: 80)
        #expect(OverlayWorkspace.settingsPanelEdge(object: topLeft, column: column, mode: .small) == .trailing)
    }
}
