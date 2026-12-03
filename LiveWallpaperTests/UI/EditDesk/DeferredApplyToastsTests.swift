#if !LITE_BUILD
import CoreGraphics
import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import Testing

@Suite("Workshop deferred apply toasts")
@MainActor
struct DeferredApplyToastsTests {
    private let screenName = "MPG321CX"

    @Test("A recorded apply's success line carries its undo step, so that one toast offers Undo")
    func appliedLineCarriesItsUndoStep() throws {
        let stepID = UUID()
        let report = ApplyReport(outcome: .applied, exitedSpanMode: true, undoStepID: stepID)
        let messages = try #require(DeferredApplyToasts.messages(for: .finished(report), screenName: screenName))
        #expect(messages.map(\.undoStepID) == [nil, stepID], "only the Applied line may offer Undo")
    }
}
#endif
