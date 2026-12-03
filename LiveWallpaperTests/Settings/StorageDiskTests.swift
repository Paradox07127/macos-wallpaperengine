#if !LITE_BUILD
@testable import LiveWallpaper
import SwiftUI
import Testing

@Suite("Storage disk proportions")
struct StorageDiskTests {
    private func item(_ id: String, _ bytes: UInt64) -> StorageDiskItem {
        StorageDiskItem(id: id, title: "Storage", bytes: bytes, color: .accentColor)
    }

    @Test func veryLargeTotalsDoNotOverflowThePartition() {
        let slices = StorageDiskSlice.partition([item("first", .max), item("second", .max)])
        #expect(slices.count == 2)
        #expect(slices[0].end == 0.5)
        #expect(slices[1].start == 0.5)
        #expect(slices[1].end == 1)
    }

    @Test func anyIncompleteWallpaperComponentMakesTheSummaryPartial() {
        func summary(_ incomplete: Bool, _ statuses: [AppStorageMeasurement.Status], _ unresolved: Int) -> AppStorageMeasurement.Status {
            StorageDiskItem.summaryStatus(inventoryIncomplete: incomplete, componentStatuses: statuses, unresolvedSources: unresolved)
        }
        #expect(summary(false, [.complete, .missing], 0) == .complete)
        #expect(summary(true, [.complete], 0) == .partial)
        #expect(summary(false, [.complete, .partial], 0) == .partial)
        #expect(summary(false, [.unavailable], 0) == .partial)
        #expect(summary(false, [.complete], 1) == .partial)
    }
}
#endif
