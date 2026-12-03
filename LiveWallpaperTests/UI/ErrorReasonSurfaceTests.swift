#if !LITE_BUILD
import Foundation
@testable import LiveWallpaper
import Testing

/// Source probes rather than view rendering: these are branch-selection facts, and a
/// SwiftUI body cannot be interrogated for which string it chose.
@Suite("Error surfaces name their cause")
struct ErrorReasonSurfaceTests {
    @Test("A key Valve rejected is not described as stored or ready")
    func rejectedAPIKeyIsNotReportedAsHealthy() throws {
        let settings = try RepositoryRoot.source("LiveWallpaper/Views/Settings/WorkshopAPIKeySection.swift")
        #expect(settings.contains("services.apiKeyRejected"))
    }
}
#endif
