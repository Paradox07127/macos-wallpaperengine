import AppKit
import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import Testing

@Suite("Monitor inspector board preview")
@MainActor
struct BoardPreviewContentTests {
    private func delivered(
        at reference: Date = Date(timeIntervalSince1970: 1_700_000_000)
    ) -> (snapshot: MonitorSnapshot, history: MonitorHistorySnapshot) {
        let fixture = MonitorBoardPreviewFixture.sample(at: reference)
        return (fixture.snapshot, fixture.history)
    }

    @Test("a later reading does not change what an already captured preview draws")
    func capturedPreviewIsFrozen() {
        let first = Date(timeIntervalSince1970: 1_700_000_000)
        let captured = MonitorBoardPreview.resolve(mode: .snapshot, latest: delivered(at: first))
        let later = MonitorBoardPreview.resolve(
            mode: .snapshot, latest: delivered(at: first.addingTimeInterval(600))
        )
        #expect(captured.capturedAt == first)
        #expect(captured != later)
    }

    @Test("reading the preview's data leases no runtime and starts no source")
    func previewReadStartsNothing() async {
        let runtime = Runtime()
        let controller = OverlayController(runtime: runtime)
        let generationBefore = runtime.broker.currentGeneration

        #expect(controller.lastDeliveredData == nil)

        #expect(await runtime.debugActiveLeaseCount == 0)
        #expect(await runtime.debugActiveSourceCount == 0)
        #expect(await runtime.debugActiveOptions == nil)
        #expect(runtime.broker.currentGeneration == generationBefore)
    }
}
