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

    @MainActor
    @Test("A rejected project import offers no Retry that would be rejected again")
    func rejectedImportOffersNoRetry() async throws {
        let screen = try Screen(nsScreen: #require(NSScreen.screens.first))
        let manager = ScreenManager(startupOptions: ScreenManagerStartupOptions(
            restoreSavedWallpapers: false, startAutomation: false,
            powerMonitor: FakePowerMonitor(), fullScreenDetector: FakeFullScreenDetector(),
            playableVideoLoader: FakePlayableVideoLoader(), displayRegistry: FakeDisplayRegistry(screens: [screen]),
            featureCatalog: FeatureCatalog(capabilities: .lite), originReconciler: PreservingOriginReconciler()
        ))
        manager.wpeImportCoordinator = WPEImportCoordinator(
            tracker: manager.wpeImportTracker, configurationStore: manager.configurationStore,
            saveConfiguration: { _ in }, restoreWallpaperSession: { _, _, _, _ in },
            importOperation: { _ in .rejected(reason: "Missing video entry") }
        )
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("rejected-import-\(UUID())", isDirectory: true)

        let outcome = await manager.importWallpaperEngineProject(at: folder, for: screen)

        #expect(outcome == .rejected(reason: "Missing video entry"))
        let cause = manager.wallpaperLoads.attempt(for: screen)?.failure?.cause
        #expect(cause?.code == "import.rejected")
        #expect(cause?.recovery(workshopID: nil, canChooseSource: true).contains(.retry) == false)
    }

    @MainActor
    @Test("A history entry whose source folder is gone offers Choose Source instead of a Retry that would fail the same way")
    func missingHistorySourceOffersChooseSource() async throws {
        let screen = try Screen(nsScreen: #require(NSScreen.screens.first))
        let manager = ScreenManager(startupOptions: ScreenManagerStartupOptions(
            restoreSavedWallpapers: false, startAutomation: false,
            powerMonitor: FakePowerMonitor(), fullScreenDetector: FakeFullScreenDetector(),
            playableVideoLoader: FakePlayableVideoLoader(), displayRegistry: FakeDisplayRegistry(screens: [screen]),
            featureCatalog: FeatureCatalog(capabilities: .lite), originReconciler: PreservingOriginReconciler()
        ))
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("missing-history-source-\(UUID())", isDirectory: true)
        manager.wpeImportCoordinator = WPEImportCoordinator(
            tracker: manager.wpeImportTracker, configurationStore: manager.configurationStore,
            bookmarkResolver: SecurityScopedBookmarkResolver(resolveData: { _ in (missing, false) }, refreshData: { _ in Data() }),
            saveConfiguration: { _ in }, restoreWallpaperSession: { _, _, _, _ in },
            recordImport: { _ in }
        )
        let entry = WPEHistoryEntry(origin: WPEOrigin(
            workshopID: "missing-\(UUID())", title: "Moved Away", originalType: .scene, sourceFolderBookmark: Data([1]),
            cacheRelativePath: "missing-\(UUID())", previewFileName: nil
        ), importedAt: Date(), lastUsedAt: nil)

        let failure = await manager.activateWPEHistoryEntry(entry, for: screen)

        let cause = try #require(failure?.cause)
        #expect(cause.recovery(workshopID: nil, canChooseSource: true) == [.chooseSource], "the user can neither retry nor pick the moved folder")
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
