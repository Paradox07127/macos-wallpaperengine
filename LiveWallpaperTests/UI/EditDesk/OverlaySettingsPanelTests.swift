import AppKit
import CoreGraphics
import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import SwiftUI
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

    @Test("Expanding never makes the panel narrower than its small size, nor wider than the area")
    func largeIsNeverNarrowerThanSmall() {
        for available in [200.0, 500, 743, 744, 1400] {
            let small = WallpaperOptionsPanelMode.small.width(available: available)
            let large = WallpaperOptionsPanelMode.large.width(available: available)
            #expect(large >= small && large <= available, "at \(available)pt the large panel is \(large)pt, the small one \(small)pt")
        }
    }

    @MainActor
    @Observable
    final class PanelProbe {
        var mode = WallpaperOptionsPanelMode.small
        var reports: [(token: UUID, width: CGFloat)] = []
        var heights: [CGFloat] = []
    }

    private struct ProbeContent: View {
        let probe: PanelProbe
        @State private var token = UUID()

        var body: some View {
            Color.clear.frame(height: 80)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { probe.reports.append((token, $0)) }
        }
    }

    private struct ProbeHost: View {
        @Bindable var probe: PanelProbe

        var body: some View {
            WallpaperOptionsPanel(mode: $probe.mode, bottomLimit: nil) { width in
                ProbeContent(probe: probe).frame(width: width)
            }
        }
    }

    @Test("Resizing the panel keeps its content mounted, so search text and open groups survive", .timeLimit(.minutes(1)))
    @MainActor
    func resizingKeepsTheContentMounted() async throws {
        let probe = PanelProbe()
        let hosting = NSHostingView(rootView: ProbeHost(probe: probe))
        hosting.sizingOptions = []
        let window = ParkedTestWindow(
            contentRect: CGRect(x: 0, y: 0, width: 1200, height: 700), styleMask: [.titled, .closable],
            backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.parkOffScreen()
        defer {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
        func settle(until done: () -> Bool) async throws {
            let deadline = Date().addingTimeInterval(2)
            while Date() < deadline, !done() {
                hosting.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(10))
            }
        }
        let small = WallpaperOptionsPanelMode.small.width(available: 1200 - 2 * WallpaperOptionsPanelMode.margin)
        let large = WallpaperOptionsPanelMode.large.width(available: 1200 - 2 * WallpaperOptionsPanelMode.margin)
        try await settle { probe.reports.last?.width == small }
        try #require(probe.reports.last?.width == small, "the small panel never laid out")
        probe.mode = .large
        try await settle { probe.reports.last?.width == large }
        try #require(probe.reports.last?.width == large, "the large panel never laid out")
        #expect(Set(probe.reports.map(\.token)).count == 1, "switching to the large panel rebuilt its content")
    }

    @Test("The large panel keeps one height whether its content is short or tall", .timeLimit(.minutes(1)))
    @MainActor
    func largePanelKeepsItsHeight() async throws {
        func settledHeight(content: CGFloat) async throws -> CGFloat? {
            let probe = PanelProbe()
            let hosting = NSHostingView(rootView: WallpaperOptionsPanel(mode: .constant(.large), bottomLimit: nil) { width in
                Color.clear
                    .frame(width: width)
                    .frame(minHeight: content, idealHeight: content, maxHeight: .infinity)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { probe.heights.append($0) }
            })
            hosting.sizingOptions = []
            let window = ParkedTestWindow(
                contentRect: CGRect(x: 0, y: 0, width: 1200, height: 700), styleMask: [.titled, .closable],
                backing: .buffered, defer: false
            )
            window.isReleasedWhenClosed = false
            window.contentView = hosting
            window.parkOffScreen()
            defer {
                window.orderOut(nil)
                window.contentView = nil
                window.close()
            }
            for _ in 0 ..< 20 {
                hosting.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(10))
            }
            return probe.heights.last
        }
        let short = try await settledHeight(content: 80)
        let tall = try await settledHeight(content: 300)
        #expect(short != nil && short == tall, "the large panel resized with its content: \(short ?? 0)pt vs \(tall ?? 0)pt")
    }
}
