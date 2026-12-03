#if !LITE_BUILD
import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import Testing

@MainActor
@Suite("Scene testing reports")
struct WPESceneTestingReportTests {
    private let descriptor = SceneDescriptor(
        workshopID: "1234567890", cacheRelativePath: "test", entryFile: "scene.json", capabilityTier: .degraded,
        dependencyWorkshopIDs: ["9876543210"]
    )

    @Test("Export removes source identifiers, absolute paths and credentials")
    func exportRedactsIdentifiers() {
        let reports = WPESceneTestingReports()
        reports.record(
            attempt: .init(session: UUID(), generation: 1), descriptor: descriptor,
            status: "1234567890 dependency 9876543210 token=secret123 at /Users/someone/private-scene/scene.pkg",
            diagnostics: nil
        )
        let report = reports.make(environmentLines: [])
        #expect(!report.contains("1234567890"))
        #expect(!report.contains("9876543210"))
        #expect(!report.contains("private-scene"))
        #expect(!report.contains("secret123"))
    }

    @Test("Export uses the latest runtime snapshot and redacts diagnostic fields and environment")
    func exportUsesLatestDiagnosticSnapshot() async {
        let reports = WPESceneTestingReports()
        let attempt = WPESceneTestingReports.Attempt(session: UUID(), generation: 1)
        reports.record(attempt: attempt, descriptor: descriptor, status: "loading", diagnostics: nil)
        reports.record(
            attempt: attempt, descriptor: descriptor, status: "frame presented",
            diagnostics: SceneRendererDiagnostics(
                loadDiagnostics: nil,
                shaderErrors: .init(count: 0, entries: []),
                gpuErrors: .init(count: 5, last: "code=42 token=gpu-secret /Users/someone/private-scene/scene.pkg")
            )
        )
        let report = reports.make(environmentLines: ["token=environment-secret"])
        let exported = await reports.export(environmentLines: ["token=environment-secret"])
        #expect(exported == report)
        #expect(report.contains("GPU errors: 5"))
        #expect(report.contains("code=42"))
        #expect(!report.contains("Status: loading"))
        #expect(!report.contains("gpu-secret"))
        #expect(!report.contains("environment-secret"))
        #expect(!report.contains("private-scene"))
    }
}
#endif
