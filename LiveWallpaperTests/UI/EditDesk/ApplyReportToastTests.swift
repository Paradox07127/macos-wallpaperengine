import CoreGraphics
import Foundation
@testable import LiveWallpaper
import Testing

@MainActor
@Suite("Apply report toasts")
struct ApplyReportToastTests {
    private let screenID: CGDirectDisplayID = 7

    private func post(_ report: ApplyReport, appliedText: String? = "Applied", undoStepID: UUID? = nil) -> EditDeskToastCenter {
        let center = EditDeskToastCenter()
        HomePage.postReport(report, screenID: screenID, appliedText: appliedText, undoStepID: undoStepID, to: center)
        return center
    }

    @Test("An applied report raises the success toast with its Undo step, on the display")
    func appliedPostsSuccess() throws {
        let step = UUID()
        let center = post(ApplyReport(outcome: .applied, exitedSpanMode: false), undoStepID: step)
        let toast = try #require(center.toasts.first)
        #expect(center.toasts.count == 1)
        #expect(toast.text == "Applied")
        #expect(toast.style == .success)
        #expect(toast.screenID == screenID)
        #expect(toast.undoStepID == step)
    }

    @Test("An applied report without its own text stays silent")
    func appliedWithoutTextPostsNothing() {
        #expect(post(ApplyReport(outcome: .applied, exitedSpanMode: false), appliedText: nil).toasts.isEmpty)
    }

    @Test("Leaving span mode is announced before the outcome")
    func spanExitComesFirst() {
        let center = post(ApplyReport(outcome: .applied, exitedSpanMode: true))
        #expect(center.toasts.map(\.text) == [String(localized: "Left span mode", bundle: .appLanguage), "Applied"])
        #expect(center.toasts.map(\.style) == [.info, .success])
    }

    @Test("A failed report raises the failure's own text on the display")
    func failedPostsFailure() throws {
        let center = post(ApplyReport(outcome: .failed(.sourceMissing), exitedSpanMode: false))
        let toast = try #require(center.toasts.first)
        #expect(center.toasts.count == 1)
        #expect(toast.text == DropFailure.sourceMissing.toastText)
        #expect(toast.style == .failure)
        #expect(toast.screenID == screenID)
    }

    @Test("A prepare failure toasts only when no scene attempt carries it")
    func prepareFailedDefersToTheAttempt() {
        let plain = post(ApplyReport(outcome: .prepareFailed(reason: "No access", attemptID: nil), exitedSpanMode: false))
        #expect(plain.toasts.map(\.text) == ["No access"])
        #expect(plain.toasts.map(\.style) == [.failure])
        let attempt = post(ApplyReport(outcome: .prepareFailed(reason: "No access", attemptID: UUID()), exitedSpanMode: false))
        #expect(attempt.toasts.isEmpty, "the scene attempt's failure card was doubled by a toast")
    }

    @Test("A registered preset is reported as info; a library import stays silent")
    func presetAndImport() {
        let preset = post(ApplyReport(outcome: .registeredPreset(name: "Dusk"), exitedSpanMode: false))
        #expect(preset.toasts.map(\.text) == [ApplyOutcome.registeredPresetText("Dusk")])
        #expect(preset.toasts.map(\.style) == [.info])
        #expect(post(ApplyReport(outcome: .importingLibrary, exitedSpanMode: false)).toasts.isEmpty)
    }
}
