import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import Testing

@Suite("Wallpaper library import", .serialized)
@MainActor
struct LibraryImporterTests {
    private let bookmarks = BookmarkStore(persistence: LibraryImportBookmarkPersistence())

    @Test func addsFilesWithoutTouchingDisplays() throws {
        let folder = try fixtureFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let video = folder.appendingPathComponent("clip.mp4")
        let page = folder.appendingPathComponent("index.html")
        let note = folder.appendingPathComponent("notes.txt")
        for url in [video, page, note] {
            try Data("fixture".utf8).write(to: url)
        }
        let importer = LibraryImporter(bookmarks: bookmarks, sceneCapable: true)

        #expect(importer.add([video, page, note]) == LibraryImporter.Outcome(added: 2, failures: [.init(url: note, reason: .unsupportedFormat)]))
        #expect(bookmarks.bookmarks.count == 2)
        #expect(importer.add([video]).added == 1, "a video the library already held was reported as not imported")
        #expect(bookmarks.bookmarks.count == 2, "the same video was saved twice")
    }

    @Test func mixedImportKeepsEachFailureAndWhy() throws {
        let folder = try fixtureFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let video = folder.appendingPathComponent("clip.mp4")
        let note = folder.appendingPathComponent("notes.txt")
        for url in [video, note] {
            try Data("fixture".utf8).write(to: url)
        }
        let empty = try fixtureFolder()
        defer { try? FileManager.default.removeItem(at: empty) }
        let locked = try fixtureFolder()
        try Data("fixture".utf8).write(to: locked.appendingPathComponent("hidden.mp4"))
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
            try? FileManager.default.removeItem(at: locked)
        }
        try #require(
            (try? FileManager.default.contentsOfDirectory(atPath: locked.path)) == nil,
            "the locked folder is still readable, so the test can't tell a read failure from an empty folder"
        )

        let outcome = LibraryImporter(bookmarks: bookmarks, sceneCapable: true).add([video, note, empty, locked])

        #expect(outcome.added == 1)
        #expect(outcome.failed == 3)
        #expect(outcome.failures.map(\.url) == [note, empty, locked])
        #expect(outcome.failures.map(\.reason) == [.unsupportedFormat, .noWallpaperInFolder, .folderUnreadable])
        let lines = try #require(outcome.failureSummary).components(separatedBy: "\n")
        #expect(lines.count == 2)
        #expect(lines.first?.hasPrefix("notes.txt") == true)
    }

    @Test func pageWhoseBookmarkFailsIsReportedAsNoAccess() throws {
        let folder = try fixtureFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let missing = folder.appendingPathComponent("missing.html")

        let outcome = LibraryImporter(bookmarks: bookmarks, sceneCapable: true).add([missing])

        #expect(outcome.failures.map(\.reason) == [.noAccess], "a page the app couldn't bookmark was reported as an unsupported format")
    }

    private func fixtureFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("LibraryImporterTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }
}

@MainActor
private final class LibraryImportBookmarkPersistence: BookmarkPersisting {
    func load() -> [WallpaperBookmark] {
        []
    }

    func save(_: [WallpaperBookmark]) -> Bool { true }
}
