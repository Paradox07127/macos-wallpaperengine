import Foundation
import LiveWallpaperCore
import LiveWallpaperProWPE
import Testing
@testable import LiveWallpaper

@Suite("WPE reconcile + matchesBookmark contract") @MainActor
struct WPEReconciliationTests {
    @Test("Reconcile preserves unpacked WPE web imports backed by the source folder")
    func reconcilePreservesSourceFolderWebOrigin() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("wpe-source-web-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("<html></html>".utf8).write(to: folder.appendingPathComponent("index.html"))

        let bookmark = try folder.bookmarkData(
            options: [.withSecurityScope],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        let origin = WPEOrigin(
            workshopID: "source-web",
            title: "Source Web",
            originalType: .web,
            sourceFolderBookmark: bookmark,
            cacheRelativePath: nil,
            previewFileName: "preview.gif"
        )
        var config = makeConfiguration(activeWallpaper: .html(
            source: .folder(bookmarkData: bookmark, indexFileName: "index.html"),
            config: .default
        ))
        config.wpeOrigin = origin

        WPEOriginReconciler().reconcile(&config, event: .userReplacedActiveWallpaper(previous: nil))

        #expect(config.wpeOrigin == origin)
    }

    @Test("sourcePreviewURL rejects preview paths that escape the source folder")
    func sourcePreviewURLRejectsTraversalPreviewName() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("wpe-preview-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let bookmark = try folder.bookmarkData(
            options: [.withSecurityScope],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        let origin = WPEOrigin(
            workshopID: "preview-traversal",
            title: "Preview Traversal",
            originalType: .scene,
            sourceFolderBookmark: bookmark,
            cacheRelativePath: nil,
            previewFileName: "../secret.gif"
        )

        #expect(origin.sourcePreviewURL(in: folder) == nil)
    }

    @Test("matchesBookmark rejects source-folder video entry paths that escape")
    func matchesBookmarkRejectsSourceFolderVideoTraversalEntryFile() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("wpe-source-video-\(UUID().uuidString)", isDirectory: true)
        let folder = root.appendingPathComponent("source", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let externalVideo = root.appendingPathComponent("secret.mp4")
        try Data([0x00]).write(to: externalVideo)

        let folderBookmark = try folder.bookmarkData(
            options: [.withSecurityScope],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        let videoBookmark = try externalVideo.bookmarkData(
            options: [.withSecurityScope],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        let origin = WPEOrigin(
            workshopID: "source-video-traversal",
            title: "Source Video Traversal",
            originalType: .video,
            sourceFolderBookmark: folderBookmark,
            cacheRelativePath: nil,
            previewFileName: nil,
            entryFile: "../secret.mp4",
            resourceLocation: .sourceFolder
        )

        #expect(!WPEOrigin.matchesBookmark(videoBookmark, origin: origin))
    }

    /// The true-positive counterpart would have to write into the real Application Support
    /// cache that `matchesCacheBookmark` resolves against; this suite deliberately stays out
    /// of the user container, so the cache-hit path is left to the integration layer.
    @Test("matchesBookmark rejects a real security-scoped bookmark outside the cache")
    func matchesBookmarkRejectsRealBookmarkOutsideCache() throws {
        let temp = FileManager.default.temporaryDirectory
            .appendingPathComponent("wpe-match-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        let payload = temp.appendingPathComponent("payload.mp4")
        try Data([0x00]).write(to: payload)

        let bookmark = try payload.bookmarkData(
            options: [.withSecurityScope],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )

        let origin = makeOrigin(workshopID: "888", cacheRelativePath: "wpe-cache/888")
        #expect(!WPEOrigin.matchesBookmark(bookmark, origin: origin))
    }

    // MARK: - Helpers

    private func makeConfiguration(activeWallpaper: WallpaperContent) -> ScreenConfiguration {
        ScreenConfiguration(screenID: 0, wallpaper: activeWallpaper)
    }

    private func makeOrigin(
        workshopID: String,
        cacheRelativePath: String? = "wpe-cache/\(UUID().uuidString)"
    ) -> WPEOrigin {
        WPEOrigin(
            workshopID: workshopID,
            title: "Title \(workshopID)",
            originalType: .video,
            sourceFolderBookmark: Data(workshopID.utf8),
            cacheRelativePath: cacheRelativePath,
            previewFileName: "preview.gif"
        )
    }
}
