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

    private func makeRoot(datasets: Entry?, quickeffects: Entry?, requiredFiles: [String] = []) throws -> URL {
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
        for path in requiredFiles {
            let file = assets.appendingPathComponent(path)
            try fileManager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data([0x01]).write(to: file)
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

    private nonisolated static let allRequired = WPEEngineAssetsLibrary.requiredReleaseFiles

    @Test(
        "A manual root is current only with the required files, and a root without 2.9 folders is obsolete",
        arguments: [
            (Entry.directory, Entry.directory, allRequired, WPEEngineAssetsLibrary.ReleaseHealth.current),
            (Entry.directory, nil, allRequired, .current),
            (Entry.directory, Entry.directory, [], .incomplete),
            (Entry.directory, Entry.directory, Array(allRequired.dropFirst()), .incomplete),
            (nil, Entry.directory, Array(allRequired.dropLast()), .incomplete),
            (nil, nil, [], .obsolete),
            (nil, nil, ["scripts/jsclasses/baseclasses.js"], .obsolete),
            (Entry.file, Entry.file, allRequired, .obsolete),
        ] as [(Entry?, Entry?, [String], WPEEngineAssetsLibrary.ReleaseHealth)]
    )
    func manualRootReleaseHealth(
        datasets: Entry?, quickeffects: Entry?, requiredFiles: [String], expected: WPEEngineAssetsLibrary.ReleaseHealth
    ) throws {
        let root = try makeRoot(datasets: datasets, quickeffects: quickeffects, requiredFiles: requiredFiles)
        defer { try? FileManager.default.removeItem(at: root) }

        #expect(WPEEngineAssetsLibrary.releaseHealth(root) == expected)
    }

    @Test(
        "A downloaded install's Steam build ID decides obsolete before the folder layout does",
        arguments: [
            ("23967692", Entry.directory, allRequired, WPEEngineAssetsLibrary.ReleaseHealth.obsolete),
            ("27098361", Entry.directory, allRequired, .obsolete),
            ("27098362", nil, allRequired, .current),
            ("27098362", nil, [], .incomplete),
            (WPEEngineAssetsLibrary.unknownManagedBuildMarker, nil, allRequired, .obsolete),
            (WPEEngineAssetsLibrary.unknownManagedBuildMarker, Entry.directory, allRequired, .current),
        ] as [(String, Entry?, [String], WPEEngineAssetsLibrary.ReleaseHealth)]
    )
    func managedBuildIDReleaseHealth(
        buildID: String, markers: Entry?, requiredFiles: [String], expected: WPEEngineAssetsLibrary.ReleaseHealth
    ) throws {
        let root = try makeRoot(datasets: markers, quickeffects: markers, requiredFiles: requiredFiles)
        defer { try? FileManager.default.removeItem(at: root) }

        #expect(WPEEngineAssetsLibrary.releaseHealth(root, managedBuildID: buildID) == expected)
    }

    @Test("An assets folder or required file without read permission is unreadable, not incomplete")
    func unreadableAssetsAreReported() throws {
        let fileManager = FileManager.default
        let root = try makeRoot(datasets: .directory, quickeffects: .directory, requiredFiles: Self.allRequired)
        let assets = root.appendingPathComponent("assets", isDirectory: true)
        let script = assets.appendingPathComponent(Self.allRequired[0])
        defer {
            try? fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: assets.path(percentEncoded: false))
            try? fileManager.setAttributes([.posixPermissions: 0o644], ofItemAtPath: script.path(percentEncoded: false))
            try? fileManager.removeItem(at: root)
        }

        try fileManager.setAttributes([.posixPermissions: 0o000], ofItemAtPath: script.path(percentEncoded: false))
        #expect(WPEEngineAssetsLibrary.releaseHealth(root) == .unreadable)

        try fileManager.setAttributes([.posixPermissions: 0o000], ofItemAtPath: assets.path(percentEncoded: false))
        #expect(WPEEngineAssetsLibrary.releaseHealth(root) == .unreadable)
    }

    @Test("The 2.9.50 engine assets pass the release check")
    func shippedReleaseIsCurrent() throws {
        let assets = try WPEParityExternalFixtures.engineAssets()
        #expect(WPEEngineAssetsLibrary.releaseHealth(assets.deletingLastPathComponent()) == .current)
    }

    @Test("Resolving a linked pre-2.9 root marks the assets out of date, and a 2.9 root clears it")
    func linkedRootResolutionTracksRelease() throws {
        let oldRoot = try makeRoot(datasets: nil, quickeffects: nil)
        let newRoot = try makeRoot(datasets: .directory, quickeffects: .directory, requiredFiles: Self.allRequired)
        let emptyMarkerRoot = try makeRoot(datasets: .directory, quickeffects: .directory)
        defer {
            try? FileManager.default.removeItem(at: oldRoot)
            try? FileManager.default.removeItem(at: newRoot)
            try? FileManager.default.removeItem(at: emptyMarkerRoot)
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

            _ = library.resolveAuthorizedRoot(using: { _ in DirectoryBookmarkResolution(url: emptyMarkerRoot, isStale: false) })
            #expect(library.isAuthorized)
            #expect(library.releaseHealth == .incomplete)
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
        let newRoot = try makeRoot(datasets: .directory, quickeffects: .directory, requiredFiles: Self.allRequired)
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
