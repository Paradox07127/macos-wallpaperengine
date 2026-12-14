import LiveWallpaperCore

@MainActor
final class InMemoryBookmarkPersistence: BookmarkPersisting {
    var stored: [WallpaperBookmark] = []
    private(set) var saveCount = 0

    func load() -> [WallpaperBookmark] { stored }

    func save(_ bookmarks: [WallpaperBookmark]) -> Bool {
        stored = bookmarks
        saveCount += 1
        return true
    }
}
