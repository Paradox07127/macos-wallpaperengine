import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import Testing

@Suite("ResourceUtilities") @MainActor
struct ResourceUtilitiesTests {
    @Test("Video bookmark creation falls back to an app-owned copy when scoped bookmark creation fails")
    func videoBookmarkCreationFallsBackToAppOwnedCopy() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let sourceDirectory = root.appendingPathComponent("source", isDirectory: true)
        let appSupportRoot = root.appendingPathComponent("ApplicationSupport/LiveWallpaper", isDirectory: true)
        defer { try? fileManager.removeItem(at: root) }

        try fileManager.createDirectory(at: sourceDirectory, withIntermediateDirectories: true)
        let sourceURL = sourceDirectory.appendingPathComponent("bg.mp4")
        try Data([0x00, 0x01, 0x02]).write(to: sourceURL)

        let bookmark = ResourceUtilities.createVideoBookmark(
            for: sourceURL,
            applicationSupportRootURL: appSupportRoot,
            secureBookmarkCreator: { _ in nil },
            localBookmarkCreator: { Data($0.path(percentEncoded: false).utf8) }
        )

        let importedRoot = appSupportRoot.appendingPathComponent("ImportedVideos", isDirectory: true)
        let importedDirectories = try fileManager.contentsOfDirectory(
            at: importedRoot,
            includingPropertiesForKeys: nil
        )
        let hashDirectoryName = try #require(importedDirectories.first?.lastPathComponent)
        let reconstructedCopiedURL = importedRoot
            .appendingPathComponent(hashDirectoryName, isDirectory: true)
            .appendingPathComponent("bg.mp4", isDirectory: false)

        #expect(bookmark == Data(reconstructedCopiedURL.path(percentEncoded: false).utf8))
        #expect(fileManager.fileExists(atPath: reconstructedCopiedURL.path(percentEncoded: false)))
        #expect(try Data(contentsOf: reconstructedCopiedURL) == Data([0x00, 0x01, 0x02]))
    }

    @Test("A failed video fallback copy leaves no import directory behind")
    func failedVideoFallbackCopyLeavesNoImportDirectory() {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let appSupportRoot = root.appendingPathComponent("ApplicationSupport/LiveWallpaper", isDirectory: true)
        defer { try? fileManager.removeItem(at: root) }

        let result = ResourceUtilities.videoBookmark(
            for: root.appendingPathComponent("missing/bg.mp4"),
            applicationSupportRootURL: appSupportRoot,
            secureBookmarkCreator: { _ in nil },
            localBookmarkCreator: { Data($0.path(percentEncoded: false).utf8) }
        )

        #expect(result == .failure(.couldNotCopy))
        let importedRoot = appSupportRoot.appendingPathComponent("ImportedVideos", isDirectory: true)
        let leftovers = (try? fileManager.contentsOfDirectory(atPath: importedRoot.path(percentEncoded: false))) ?? []
        #expect(leftovers.isEmpty)
    }

    @Test("Video fallback reuses the app-owned copy for the same source")
    func videoBookmarkCreationReusesAppOwnedCopyForSameSource() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let sourceDirectory = root.appendingPathComponent("source", isDirectory: true)
        let appSupportRoot = root.appendingPathComponent("ApplicationSupport/LiveWallpaper", isDirectory: true)
        defer { try? fileManager.removeItem(at: root) }

        try fileManager.createDirectory(at: sourceDirectory, withIntermediateDirectories: true)
        let sourceURL = sourceDirectory.appendingPathComponent("bg.mp4")
        try Data([0x00, 0x01, 0x02]).write(to: sourceURL)

        let firstBookmark = ResourceUtilities.createVideoBookmark(
            for: sourceURL,
            applicationSupportRootURL: appSupportRoot,
            secureBookmarkCreator: { _ in nil },
            localBookmarkCreator: { Data($0.path(percentEncoded: false).utf8) }
        )
        let secondBookmark = ResourceUtilities.createVideoBookmark(
            for: sourceURL,
            applicationSupportRootURL: appSupportRoot,
            secureBookmarkCreator: { _ in nil },
            localBookmarkCreator: { Data($0.path(percentEncoded: false).utf8) }
        )

        let importedRoot = appSupportRoot.appendingPathComponent("ImportedVideos", isDirectory: true)
        let importedDirectories = try fileManager.contentsOfDirectory(
            at: importedRoot,
            includingPropertiesForKeys: nil
        )

        #expect(firstBookmark == secondBookmark)
        #expect(importedDirectories.count == 1)
        #expect(fileManager.fileExists(
            atPath: importedDirectories[0].appendingPathComponent("bg.mp4").path(percentEncoded: false)
        ))
    }

    @Test("HTML folder index inference preserves actual file name casing")
    func htmlFolderIndexInferencePreservesActualFileNameCasing() {
        let entries = ["Index.HTML", "about.html"]

        let index = ResourceUtilities.inferHTMLIndexFileName(from: entries)

        #expect(index == "Index.HTML")
    }
}
