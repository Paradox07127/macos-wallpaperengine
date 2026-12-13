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

    private static let bounds = CGRect(x: 12, y: 12, width: 1176, height: 676)
    private static let panel = CGSize(width: 320, height: 300)
    private static let gap = DesignTokens.Spacing.sm

    @Test("The panel opens to the right of the object when it fits there, otherwise to the left")
    func panelSitsBesideTheSelection() {
        let roomy = CGRect(x: 100, y: 100, width: 120, height: 80)
        #expect(WallpaperOptionsPanelPlacement.origin(beside: roomy, panel: Self.panel, in: Self.bounds)
            == CGPoint(x: roomy.maxX + Self.gap, y: roomy.minY), "the panel is not just right of an object with room there")
        let nearRightEdge = CGRect(x: 1000, y: 100, width: 120, height: 80)
        #expect(WallpaperOptionsPanelPlacement.origin(beside: nearRightEdge, panel: Self.panel, in: Self.bounds)
            == CGPoint(x: nearRightEdge.minX - Self.gap - Self.panel.width, y: nearRightEdge.minY),
            "the panel is not just left of an object with no room on its right")
        let nearBottom = CGRect(x: 100, y: 600, width: 120, height: 80)
        #expect(WallpaperOptionsPanelPlacement.origin(beside: nearBottom, panel: Self.panel, in: Self.bounds)
            == CGPoint(x: nearBottom.maxX + Self.gap, y: Self.bounds.maxY - Self.panel.height),
            "a panel beside an object near the bottom hangs below the canvas")
    }

    @Test("With no room on either side the panel goes below the object")
    func panelFallsBelowAWideSelection() {
        let wide = CGRect(x: 100, y: 100, width: 1000, height: 80)
        #expect(WallpaperOptionsPanelPlacement.origin(beside: wide, panel: Self.panel, in: Self.bounds)
            == CGPoint(x: wide.minX, y: wide.maxY + Self.gap))
    }

    @Test("Wherever the object is, the panel stays inside the canvas")
    func panelStaysInsideTheCanvas() {
        for x in stride(from: -200.0, through: 1300, by: 150) {
            for y in stride(from: -200.0, through: 800, by: 100) {
                for side in [40.0, 400, 900] {
                    let object = CGRect(x: x, y: y, width: side, height: side / 2)
                    let origin = WallpaperOptionsPanelPlacement.origin(beside: object, panel: Self.panel, in: Self.bounds)
                    #expect(Self.bounds.contains(CGRect(origin: origin, size: Self.panel)),
                            "beside \(object) the panel at \(origin) leaves the canvas")
                }
            }
        }
    }

    @Test("A dragged panel is held inside the area it may use")
    func draggedPanelIsClamped() {
        #expect(WallpaperOptionsPanelPlacement.clamp(CGPoint(x: -50, y: 2000), panel: Self.panel, in: Self.bounds)
            == CGPoint(x: Self.bounds.minX, y: Self.bounds.maxY - Self.panel.height))
        #expect(WallpaperOptionsPanelPlacement.clamp(CGPoint(x: 5000, y: -40), panel: Self.panel, in: Self.bounds)
            == CGPoint(x: Self.bounds.maxX - Self.panel.width, y: Self.bounds.minY))
        let inside = CGPoint(x: 300, y: 200)
        #expect(WallpaperOptionsPanelPlacement.clamp(inside, panel: Self.panel, in: Self.bounds) == inside,
                "a drop inside the area moved")
    }
}
