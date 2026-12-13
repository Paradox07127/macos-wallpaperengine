import AppKit
import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import Testing

@MainActor
@Suite("Cover sweep against the archives that name covers", .serialized)
struct CoverSweepArchiveTests {
    private func coverSurvivesOpeningLibrary(root: URL, corrupting files: [ConfigurationDirectory.File]) async throws -> Bool {
        let directory = ConfigurationDirectory(root: root)
        let defaults = try TestScratch.defaultsSuite(prefix: "CoverSweepArchiveTests")
        defer { defaults.discard() }
        let settings = SettingsManager(directory: directory, defaults: defaults.defaults)
        var survived = false
        try await TestScratch.withCleanup { await TestScratch.discard(root, flushing: settings) } operation: {
            await settings.flushPendingWrites()
            for file in files {
                let url = directory.url(for: file)
                try Data("not json".utf8).write(to: url)
                try Data("not json".utf8).write(to: url.appendingPathExtension("bak"))
            }
            let store = WallpaperCoverStore(directory: directory)
            let image = NSImage(size: NSSize(width: 8, height: 6))
            image.lockFocus()
            NSColor.red.setFill()
            NSRect(x: 0, y: 0, width: 8, height: 6).fill()
            image.unlockFocus()
            let cover = try #require(store.store(image, for: UUID()))

            var inputs = SavedLibraryModel.Inputs()
            inputs.savedCoverFileNames = {
                WallpaperCoverStore.keptFileNames(
                    bookmarks: settings.loadWallpaperBookmarks(), schemes: settings.loadScreenSchemes(), workshopImports: []
                )
            }
            inputs.removeOrphanCovers = { store.removeOrphans(keeping: $0) }
            SavedLibraryModel(inputs: inputs).prepareLibrary(alsoKeeping: [])

            let coverURL = root.appendingPathComponent("Covers", isDirectory: true).appendingPathComponent(cover)
            survived = FileManager.default.fileExists(atPath: coverURL.path)
        }
        return survived
    }

    private func scratchRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("cover-sweep-archive-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    @Test("Unreadable bookmark archive and backup leave every cover in place")
    func unreadableBookmarksKeepCovers() async throws {
        #expect(try await coverSurvivesOpeningLibrary(root: scratchRoot(), corrupting: [.wallpaperBookmarks]), "the sweep deleted a cover while the bookmark archive could not be read")
    }

    @Test("Unreadable scheme archive and backup leave every cover in place")
    func unreadableSchemesKeepCovers() async throws {
        #expect(try await coverSurvivesOpeningLibrary(root: scratchRoot(), corrupting: [.screenSchemes]), "the sweep deleted a cover while the scheme archive could not be read")
    }

    @Test("Unreadable global settings and backup leave every cover in place")
    func unreadableGlobalSettingsKeepCovers() async throws {
        #expect(try await coverSurvivesOpeningLibrary(root: scratchRoot(), corrupting: [.globalSettings]), "the sweep deleted a cover while the Workshop import history could not be read")
    }

    @Test("With no archive on disk the sweep still deletes a cover nothing names")
    func missingArchivesStillSweep() async throws {
        #expect(try await !coverSurvivesOpeningLibrary(root: scratchRoot(), corrupting: []), "a cover nothing names outlived the sweep on a first launch")
    }

    @Test("A cover the bookmark archive names survives a keep-set that misses it")
    func archivedCoverSurvivesStaleKeepSet() throws {
        let root = try scratchRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = ConfigurationDirectory(root: root)
        let store = WallpaperCoverStore(directory: directory)
        let image = NSImage(size: NSSize(width: 8, height: 6))
        image.lockFocus()
        NSColor.red.setFill()
        NSRect(x: 0, y: 0, width: 8, height: 6).fill()
        image.unlockFocus()
        let cover = try #require(store.store(image, for: UUID()))
        let bookmark = WallpaperBookmark(label: "Named", content: .video(bookmarkData: Data([1])), coverFileName: cover)
        try AtomicFileStore<[WallpaperBookmark]>(fileURL: directory.url(for: .wallpaperBookmarks)).write([bookmark])

        store.removeOrphans(keeping: [])

        let coverURL = root.appendingPathComponent("Covers", isDirectory: true).appendingPathComponent(cover)
        #expect(FileManager.default.fileExists(atPath: coverURL.path), "the sweep deleted a cover the bookmark archive on disk still names")
    }
}
