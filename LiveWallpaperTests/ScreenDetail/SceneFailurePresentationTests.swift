import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import SwiftUI
import Testing

@Suite("Scene failure presentation")
struct SceneFailurePresentationTests {
    /// Every case, so a newly added reason cannot ship without a mapping.
    private static let allReasons: [FallbackReason] = [
        .unsupportedType,
        .sceneParseFailed("boom"),
        .sceneLoadFailed(detail: "x"),
        .sceneShaderUnsupported,
        .sceneResourceMissing,
        .missingDependency(workshopIDs: ["111", "222"]),
        .requiresWindowsPlugin,
        .texContainerUnsupported(magic: "TEXV0009"),
        .texUnsupportedFormat(code: 8),
        .texDecodeFailed(detail: "mip 3"),
    ]

    @Test("A fatal reason never offers a retry, a recoverable one always does")
    func retryTracksRecoverability() {
        for reason in Self.allReasons {
            let actions = reason.recovery(workshopID: "1234")
            switch reason.failureClass {
            case .fatal:
                #expect(!actions.contains(.retry))
            case .blocked, .needsParts:
                #expect(actions.contains(.retry))
            }
        }
    }

    @Test("Only an id that parses as a Workshop item number earns a Workshop link")
    func workshopLinkRequiresAnOpenableID() {
        let reason = FallbackReason.sceneParseFailed("boom")
        #expect(reason.recovery(workshopID: "1234") == [.retry, .openWorkshop("1234")])
        #expect(reason.recovery(workshopID: "99999999999999999999") == [.retry], "an id past UInt64 got a link that cannot open")
        #expect(reason.recovery(workshopID: "١٢٣٤") == [.retry], "non-ASCII digits got a link that cannot open")
    }
}
