#if !LITE_BUILD
import Foundation
@testable import LiveWallpaper
import Testing

@Suite("Wallpaper Engine assets older than 2.9 are reported as out of date") @MainActor
struct WPEEngineAssetsReleaseCheckTests {
    enum Entry {
        case directory
        case file
    }

    private func makeRoot(datasets: Entry?, quickeffects: Entry?) throws -> URL {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let assets = root.appendingPathComponent("assets", isDirectory: true)
        try fileManager.createDirectory(at: assets, withIntermediateDirectories: true)
        for (name, entry) in [("datasets", datasets), ("quickeffects", quickeffects)] {
            switch entry {
            case .directory:
                try fileManager.createDirectory(at: assets.appendingPathComponent(name, isDirectory: true), withIntermediateDirectories: true)
            case .file:
                try Data([0x01]).write(to: assets.appendingPathComponent(name))
            case nil:
                break
            }
        }
        return root
    }

    private func withSavedBookmarkState(_ body: () throws -> Void) rethrows {
        let previousBookmark = SettingsManager.shared.loadWPEEngineAssetsBookmark()
        let previousBuildID = SettingsManager.shared.wpeEngineAssetsManagedBuildID
        defer {
            SettingsManager.shared.wpeEngineAssetsManagedBuildID = previousBuildID
            if let previousBookmark {
                SettingsManager.shared.saveWPEEngineAssetsBookmark(previousBookmark)
            } else {
                SettingsManager.shared.clearWPEEngineAssetsBookmark()
            }
            WPEEngineAssetsLibrary.shared.refresh()
        }
        SettingsManager.shared.wpeEngineAssetsManagedBuildID = nil
        try body()
    }

    @Test(
        "Only a root with both datasets and quickeffects folders counts as 2.9 or later",
        arguments: [
            (Entry.directory, Entry.directory, true),
            (Entry.directory, nil, false),
            (nil, Entry.directory, false),
            (nil, nil, false),
            (Entry.file, Entry.file, false),
        ] as [(Entry?, Entry?, Bool)]
    )
    func releaseCheckNeedsBothFolders(datasets: Entry?, quickeffects: Entry?, isCurrent: Bool) throws {
        let root = try makeRoot(datasets: datasets, quickeffects: quickeffects)
        defer { try? FileManager.default.removeItem(at: root) }

        #expect(WPEEngineAssetsLibrary.isCurrentEngineRelease(root) == isCurrent)
    }

    @Test("Resolving a linked pre-2.9 root marks the assets out of date, and a 2.9 root clears it")
    func linkedRootResolutionTracksRelease() throws {
        let oldRoot = try makeRoot(datasets: nil, quickeffects: nil)
        let newRoot = try makeRoot(datasets: .directory, quickeffects: .directory)
        defer {
            try? FileManager.default.removeItem(at: oldRoot)
            try? FileManager.default.removeItem(at: newRoot)
        }

        withSavedBookmarkState {
            SettingsManager.shared.saveWPEEngineAssetsBookmark(Data([0x01]))
            let library = WPEEngineAssetsLibrary()

            _ = library.resolveAuthorizedRoot(using: { _ in DirectoryBookmarkResolution(url: oldRoot, isStale: false) })
            #expect(library.isAuthorized)
            #expect(library.hasOutdatedAssets)

            _ = library.resolveAuthorizedRoot(using: { _ in DirectoryBookmarkResolution(url: newRoot, isStale: false) })
            #expect(library.isAuthorized)
            #expect(!library.hasOutdatedAssets)
        }
    }

    @Test("The banner asks for setup when assets are missing and for an update when they are out of date")
    func bannerNoticeFollowsAssetState() {
        #expect(EngineAssetsBanner.notice(isFeatureEnabled: true, hasEngineAssets: false, hasOutdatedAssets: false, hasManagedInstall: false) == .missing)
        #expect(EngineAssetsBanner.notice(isFeatureEnabled: true, hasEngineAssets: true, hasOutdatedAssets: false, hasManagedInstall: true) == nil)
        #expect(EngineAssetsBanner.notice(isFeatureEnabled: true, hasEngineAssets: true, hasOutdatedAssets: true, hasManagedInstall: true) == .outdatedDownload)
        #expect(EngineAssetsBanner.notice(isFeatureEnabled: true, hasEngineAssets: true, hasOutdatedAssets: true, hasManagedInstall: false) == .outdatedLinked)
        #expect(EngineAssetsBanner.notice(isFeatureEnabled: false, hasEngineAssets: true, hasOutdatedAssets: true, hasManagedInstall: false) == nil)
    }

    @Test("The scene resources probe reports a linked pre-2.9 folder and passes a 2.9 folder")
    func sceneResourcesProbeFlagsOutdatedAssets() throws {
        let oldRoot = try makeRoot(datasets: nil, quickeffects: nil)
        let newRoot = try makeRoot(datasets: .directory, quickeffects: .directory)
        defer {
            try? FileManager.default.removeItem(at: oldRoot)
            try? FileManager.default.removeItem(at: newRoot)
        }
        let scratch = try TestScratch.defaultsSuite(prefix: "scene-resources-release")
        defer { scratch.defaults.removePersistentDomain(forName: scratch.name) }
        let doctor = SteamCMDDoctorService(defaults: scratch.defaults)

        try withSavedBookmarkState {
            try SettingsManager.shared.saveWPEEngineAssetsBookmark(DirectoryBookmarks.createReadOnlyBookmark(for: oldRoot))
            WPEEngineAssetsLibrary.shared.refresh()
            #expect(WPEEngineAssetsLibrary.shared.isAuthorized)
            doctor.runSceneResourcesProbe()
            guard case .yellow = doctor.probes[.sceneResources]?.status else {
                Issue.record("Expected a warning for pre-2.9 assets, got \(String(describing: doctor.probes[.sceneResources]?.status))")
                return
            }

            try SettingsManager.shared.saveWPEEngineAssetsBookmark(DirectoryBookmarks.createReadOnlyBookmark(for: newRoot))
            WPEEngineAssetsLibrary.shared.refresh()
            #expect(WPEEngineAssetsLibrary.shared.isAuthorized)
            doctor.runSceneResourcesProbe()
            guard case .green = doctor.probes[.sceneResources]?.status else {
                Issue.record("Expected 2.9 assets to pass, got \(String(describing: doctor.probes[.sceneResources]?.status))")
                return
            }
        }
    }
}
#endif
