import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import SwiftUI
import Testing

/// `WallpaperFailureCause.code` is an open namespace: unmapped `NSError`s arrive
/// as "<domain>.<code>".
@Suite("Wallpaper failure classification")
struct WallpaperFailureClassificationTests {
    private func cause(_ code: String, canRetry: Bool = true) -> WallpaperFailureCause {
        WallpaperFailureCause(code: code, reason: "reason", canRetry: canRetry)
    }

    /// Lite ships no project importer.
    @Test("With no source chooser the dead button is absent, not inert")
    func relinkWithoutChooserOffersNoDeadButton() {
        let actions = cause("runtime.fileAccessDenied", canRetry: false)
            .recovery(workshopID: nil, canChooseSource: false)
        #expect(actions.isEmpty)
    }

    /// The safe default. Promoting an unrecognised code to `.fatal` would tell a
    /// user their Mac can never run something over a typo in an error domain.
    @Test("An unmapped code keeps the recoverable treatment it has today")
    func unknownCodeStaysBlocked() {
        let subject = cause("SomeFrameworkErrorDomain.42")
        #expect(subject.failureClass == .blocked)
        #expect(subject.failureClass.tint == DesignTokens.Colors.Status.warning)
        #expect(subject.recovery(workshopID: nil, canChooseSource: true) == [.retry])
    }

    @Test("A missing video file asks for the source again instead of a retry")
    func missingFileOffersChooseSource() {
        let subject = WallpaperFailureCause.runtime(.fileMissing(URL(fileURLWithPath: "/tmp/gone.mov")))
        #expect(subject.failureClass == .needsParts)
        #expect(subject.recovery(workshopID: nil, canChooseSource: true) == [.chooseSource])
    }

    @Test("Only a real Steam id earns a Workshop link")
    func workshopLinkRequiresNumericID() {
        let subject = cause("scene.parse", canRetry: false)
        #expect(subject.recovery(workshopID: "1234567890", canChooseSource: true) == [.openWorkshop("1234567890")])
        #expect(subject.recovery(workshopID: "local-folder", canChooseSource: true).isEmpty)
        #expect(subject.recovery(workshopID: "", canChooseSource: true).isEmpty)
        #expect(subject.recovery(workshopID: nil, canChooseSource: true).isEmpty)
        #expect(subject.recovery(workshopID: "99999999999999999999", canChooseSource: true).isEmpty, "an id past UInt64 got a link that cannot open")
        #expect(subject.recovery(workshopID: "١٢٣٤", canChooseSource: true).isEmpty, "non-ASCII digits got a link that cannot open")
    }
}
