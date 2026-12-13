import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import Testing

@MainActor
@Suite("Edit Desk detail bookmark", .serialized)
struct DetailBookmarkTests {
    private let store = BookmarkStore(persistence: MemoryBookmarks())

    private static func configuration(_ content: WallpaperContent, origin: WPEOrigin? = nil) -> ScreenConfiguration {
        var configuration = ScreenConfiguration(screenID: 1, wallpaper: content)
        configuration.wpeOrigin = origin
        return configuration
    }

    private static func origin(_ id: String, _ type: WPEType) -> WPEOrigin {
        WPEOrigin(
            workshopID: id, title: "Workshop \(id)", originalType: type, sourceFolderBookmark: Data([4]),
            cacheRelativePath: nil, previewFileName: nil
        )
    }

    @Test("A video is saved under its file's name")
    func videoRoundTrip() {
        let configuration = Self.configuration(.video(bookmarkData: Data([1, 2]), packageEntryName: nil))
        let name = DetailBookmark.sourceDisplayName(for: configuration.activeWallpaper) { _ in "clip.mov" }
        #expect(name == "clip.mov")

        let saved = DetailBookmark.save(configuration, label: "  ", sourceDisplayName: name, in: store)

        #expect(saved.label == "clip.mov", "an empty name falls back to the file's")
        #expect(saved.content == configuration.activeWallpaper)
        #expect(saved.sourceDisplayName == "clip.mov")
        #expect(saved.wpeOrigin == nil)
        #expect(store.bookmarks == [saved])
    }

    @Test("Removing the bookmark unmarks the row and keeps the entry in the library")
    func removingKeepsTheEntry() throws {
        let suite = try TestScratch.defaultsSuite(prefix: "DetailBookmarkTests")
        defer { suite.discard() }
        let marks = LibraryBookmarkStore(defaults: suite.defaults)
        let configuration = Self.configuration(.html(source: .inline("Page"), config: .default))
        let existing = store.add(label: "Page", content: configuration.activeWallpaper)
        marks.add("bookmark:\(existing.id)")
        let target = DetailBookmark.target(
            for: configuration, itemID: "bookmark:\(existing.id)", sourceDisplayName: nil, store: store, marks: marks, undo: nil
        ) { _ in }
        #expect(target.isBookmarked)

        target.remove()

        #expect(marks.ids.isEmpty)
        #expect(store.bookmarks.map(\.id) == [existing.id], "removing the bookmark deleted the library entry")
    }
}

@MainActor
private final class MemoryBookmarks: BookmarkPersisting {
    func load() -> [WallpaperBookmark] {
        []
    }

    func save(_: [WallpaperBookmark]) -> Bool { true }
}
