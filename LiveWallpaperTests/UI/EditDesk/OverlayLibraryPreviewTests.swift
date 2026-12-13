import AppKit
@testable import LiveWallpaper
import LiveWallpaperCore
import SwiftUI
import Testing

@Suite("Overlay library previews")
@MainActor
struct OverlayLibraryPreviewTests {
    @Test("Every addable widget size draws the sample readings and opens no live feed")
    func everySizeDrawsSampleReadings() async {
        let leasesBefore = await Runtime.shared.debugActiveLeaseCount
        let sample = MonitorBoardPreviewFixture.snapshot()
        var cards: [(item: OverlayAddItem, size: MonitorWidgetSize?)] = []
        for item in OverlayLayerList.addItems {
            guard case let .widget(kind) = item else {
                cards.append((item, nil))
                continue
            }
            for size in kind.allowedSizes {
                cards.append((item, size))
                let context = OverlayLibraryPreview.context(kind, size)
                #expect(context.snapshot == sample, "\(kind) \(size) is drawn from something other than the sample readings")
                #expect(context.now == MonitorBoardPreviewFixture.referenceDate, "\(kind) \(size) runs on a moving clock")
                #expect(context.readingsNotice == nil, "\(kind) \(size) would draw a notice card instead of the widget")
            }
        }
        let host = NSHostingView(rootView: VStack {
            ForEach(cards.indices, id: \.self) { index in
                OverlayLibraryPreview(item: cards[index].item, size: cards[index].size)
            }
        })
        host.frame = CGRect(origin: .zero, size: host.fittingSize)
        host.layoutSubtreeIfNeeded()
        try? await Task.sleep(for: .milliseconds(300))
        #expect(await Runtime.shared.debugActiveLeaseCount == leasesBefore, "building the previews leased the live monitor")
    }

    @Test("Every weather size builds the real tile on the sample reading, never the live service")
    func weatherDrawsSampleReading() {
        func weatherTiles(in value: Any) -> [WeatherWidgetView] {
            if let tile = value as? WeatherWidgetView { return [tile] }
            return Mirror(reflecting: value).children.flatMap { weatherTiles(in: $0.value) }
        }
        for size in MonitorWidgetKind.weather.allowedSizes {
            let tiles = weatherTiles(in: OverlayLibraryPreview(item: .widget(.weather), size: size).body)
            #expect(tiles.count == 1, "weather \(size) shows the icon card instead of the weather tile")
            #expect(tiles.allSatisfy { $0.sampleReading == OverlayLibrarySample.weather },
                    "weather \(size) would read the live weather service instead of the sample reading")
        }
    }

    @Test("The gallery's tail space lets the last section reach the top, and never goes negative")
    func tailSpaceLetsLastSectionReachTop() {
        #expect(OverlayWidgetLibrary.tailSpace(viewport: 500, lastSection: 180) == 320,
                "the last section could not scroll up to the top anchor")
        #expect(OverlayWidgetLibrary.tailSpace(viewport: 150, lastSection: 180) == 0,
                "a section taller than the viewport got a negative tail")
        #expect(OverlayWidgetLibrary.tailSpace(viewport: 0, lastSection: 0) == 0)
    }
}
