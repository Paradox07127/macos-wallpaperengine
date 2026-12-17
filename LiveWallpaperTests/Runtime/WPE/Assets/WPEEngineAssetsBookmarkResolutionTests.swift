#if !LITE_BUILD
import Foundation
@testable import LiveWallpaper
import Testing

@Suite("WPE engine-assets manual bookmark resolution") @MainActor
struct WPEEngineAssetsBookmarkResolutionTests {
    private func withSavedBookmarkState(_ body: () -> Void) {
        let previousBookmark = SettingsManager.shared.loadWPEEngineAssetsBookmark()
        let previousBuildID = SettingsManager.shared.wpeEngineAssetsManagedBuildID
        defer {
            SettingsManager.shared.wpeEngineAssetsManagedBuildID = previousBuildID
            if let previousBookmark {
                SettingsManager.shared.saveWPEEngineAssetsBookmark(previousBookmark)
            } else {
                SettingsManager.shared.clearWPEEngineAssetsBookmark()
            }
        }
        SettingsManager.shared.wpeEngineAssetsManagedBuildID = nil
        SettingsManager.shared.saveWPEEngineAssetsBookmark(Data([0x01]))
        body()
    }

    @Test("A resolved root with an assets folder authorizes and returns the root")
    func resolvedRootWithAssetsAuthorizes() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fileManager.removeItem(at: root) }
        try fileManager.createDirectory(
            at: root.appendingPathComponent("assets", isDirectory: true),
            withIntermediateDirectories: true
        )

        withSavedBookmarkState {
            let library = WPEEngineAssetsLibrary()
            let resolved = library.resolveAuthorizedRoot(using: { _ in
                DirectoryBookmarkResolution(url: root, isStale: false)
            })

            #expect(resolved == root.standardizedFileURL.resolvingSymlinksInPath())
            #expect(library.isAuthorized)
        }
    }

    @Test("A resolved root without an assets folder stays unauthorized but keeps the bookmark")
    func resolvedRootWithoutAssetsStaysUnauthorized() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fileManager.removeItem(at: root) }
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)

        withSavedBookmarkState {
            let library = WPEEngineAssetsLibrary()
            let resolved = library.resolveAuthorizedRoot(using: { _ in
                DirectoryBookmarkResolution(url: root, isStale: false)
            })

            #expect(resolved == nil)
            #expect(!library.isAuthorized)
            #expect(SettingsManager.shared.loadWPEEngineAssetsBookmark() != nil)
        }
    }

    @Test("A later resolution without an error replaces the error of an earlier failed one")
    func laterResolutionClearsEarlierError() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fileManager.removeItem(at: root) }
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)

        withSavedBookmarkState {
            let library = WPEEngineAssetsLibrary()
            let failing: WPEEngineAssetsLibrary.DirectoryBookmarkResolver = { _ in throw CocoaError(.fileReadUnknown) }
            _ = library.resolveAuthorizedRoot(using: failing)
            #expect(library.lastError != nil)
            _ = library.resolveAuthorizedRoot(using: { _ in DirectoryBookmarkResolution(url: root, isStale: false) })
            #expect(library.lastError == nil, "a root without assets kept the earlier resolution error")

            _ = library.resolveAuthorizedRoot(using: failing)
            SettingsManager.shared.clearWPEEngineAssetsBookmark()
            _ = library.resolveAuthorizedRoot(using: failing)
            #expect(library.lastError == nil, "a removed bookmark kept the earlier resolution error")
        }
    }

    @Test("Only a readable install folder without an assets folder counts as a lost managed install")
    func lostManagedInstallNeedsAReadableRoot() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fileManager.removeItem(at: root) }
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        #expect(WPEEngineAssetsLibrary.managedAssetsAreMissing(root))
        try Data().write(to: root.appendingPathComponent("assets"))
        #expect(WPEEngineAssetsLibrary.managedAssetsAreMissing(root))
        try fileManager.removeItem(at: root.appendingPathComponent("assets"))
        try fileManager.createDirectory(at: root.appendingPathComponent("assets"), withIntermediateDirectories: true)
        #expect(!WPEEngineAssetsLibrary.managedAssetsAreMissing(root))

        try fileManager.setAttributes([.posixPermissions: 0], ofItemAtPath: root.path(percentEncoded: false))
        defer { try? fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path(percentEncoded: false)) }
        #expect(!WPEEngineAssetsLibrary.managedAssetsAreMissing(root),
                "an install folder whose metadata cannot be read was treated as a lost install")
        #expect(!WPEEngineAssetsLibrary.managedAssetsAreMissing(root.appendingPathComponent("absent", isDirectory: true)))
    }
}
#endif
