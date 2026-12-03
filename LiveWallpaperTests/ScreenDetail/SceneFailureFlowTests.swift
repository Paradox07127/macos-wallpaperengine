import AppKit
import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import LiveWallpaperProWPE
import Metal
import SwiftUI
import Testing

@Suite("Scene failure flow")
struct SceneFailureFlowTests {
    @Test("Unsafe schema paths are failures, not scenes without options")
    func unsafeSchemaPath() async {
        let result = await WPESceneProjectSchemaLoader.load(
            descriptor: SceneDescriptor(workshopID: "B", cacheRelativePath: "../outside", entryFile: "scene.json", capabilityTier: .imageOnly),
            wpeOrigin: nil
        )
        #expect(result.schema == nil)
        #expect(!result.isExpectedAbsence)
    }

    @MainActor
    @Test("A long author title cannot displace the actual cause from the issue URL")
    func reportKeepsCauseUnderBudget() {
        let failure = WallpaperFailureSnapshot(id: UUID(), title: String(repeating: "场景", count: 6000), workshopID: "1234", displayName: "Display", stage: .loading, cause: WallpaperFailureCause(code: "texture.metal_unavailable", reason: "Missing BC7 support"), previousWallpaper: "A", timestamp: Date(), diagnostics: String(repeating: "log", count: 8000))
        let report = BugReporter.makeReport(activeWallpapers: ["C"], failureContext: failure)
        let body = URLComponents(url: report.issueURL, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "body" }?.value ?? ""
        #expect(body.utf8.count <= 6 * 1024)
        #expect(body.contains("texture.metal_unavailable"))
        #expect(body.contains("Missing BC7 support"))
        #expect(report.diagnosticMarkdown.contains(failure.diagnostics))
    }

    @MainActor
    @Test("Late B results cannot modify C or clear it")
    func lateAttemptIsRejected() throws {
        let display = try #require(NSScreen.screens.first)
        let screen = Screen(nsScreen: display)
        let state = WallpaperLoadState()
        let b = state.begin(for: screen, title: "B")
        let c = state.begin(for: screen, title: "C")
        #expect(!state.update(b, for: screen) { $0.title = "Late B" })
        state.clear(for: screen, matching: b)
        #expect(state.attempt(for: screen)?.id == c)
        #expect(state.attempt(for: screen)?.title == "C")
    }

    @Test("A fatal code from the load error is not replaced by the renderer's coarser diagnostic")
    func loadErrorKeepsItsFatalCode() {
        let format = WPEMetalTextureLoaderError.unsupportedFormat(.bc7)
        let gap = SceneLoadDiagnostic.materialUnresolved(layer: "B", reason: "format")
        let kept = SceneWallpaperSession.failureCause(for: format, diagnostic: gap)
        #expect(kept.code == "texture.metal_format")
        #expect(kept.failureClass == .fatal)

        // Control: an error with no specific cause still takes the diagnostic's.
        let missing = SceneResourceResolver.ResolveError.fileMissing
        let filled = SceneWallpaperSession.failureCause(
            for: missing, diagnostic: .fileMissing(layer: "B", path: "materials/B.tex")
        )
        #expect(filled.code == "scene.file_missing")
    }
}
