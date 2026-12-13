import Foundation
import LiveWallpaperCore
import Testing

@MainActor
private final class RecordingBookmarkPersistence: BookmarkPersisting {
    var stored: [WallpaperBookmark] = []
    private(set) var saveCount = 0

    func load() -> [WallpaperBookmark] {
        stored
    }

    func save(_ bookmarks: [WallpaperBookmark]) -> Bool {
        stored = bookmarks
        saveCount += 1
        return true
    }
}

@MainActor
private final class RefusingBookmarkPersistence: BookmarkPersisting {
    let stored: [WallpaperBookmark]

    init(stored: [WallpaperBookmark]) {
        self.stored = stored
    }

    func load() -> [WallpaperBookmark] {
        stored
    }

    func save(_: [WallpaperBookmark]) -> Bool {
        false
    }
}

@MainActor
@Suite("Bookmark store insert")
struct BookmarkStoreInsertTests {
    @Test("An entry goes back at its index with every field it had, and the store persists")
    func insertKeepsEveryFieldAndPersists() throws {
        let persistence = RecordingBookmarkPersistence()
        let store = BookmarkStore(persistence: persistence)
        let first = try #require(store.add(label: "First", content: .video(bookmarkData: Data([1]))))
        let last = try #require(store.add(label: "Last", content: .video(bookmarkData: Data([3]))))
        let removed = WallpaperBookmark(
            label: "Middle", content: .html(source: .inline("Page"), config: .default),
            createdAt: Date(timeIntervalSince1970: 100), sourceDisplayName: "Studio",
            playbackSettings: BookmarkPlaybackSettings(playbackSpeed: 1.5, muted: true),
            coverFileName: "middle.png", lastUsedAt: Date(timeIntervalSince1970: 200)
        )
        let saves = persistence.saveCount

        store.insert(removed, at: 1)

        #expect(store.bookmarks.map(\.id) == [first.id, removed.id, last.id])
        #expect(store.bookmarks.dropFirst().first == removed, "a field of the entry changed on the way back")
        #expect(persistence.saveCount == saves + 1)
        #expect(persistence.stored == store.bookmarks)
    }

    @Test("An index past the end puts the entry last; an ID already there is not added again")
    func pastTheEndGoesLastAndAnIDIsNeverDoubled() throws {
        let persistence = RecordingBookmarkPersistence()
        let store = BookmarkStore(persistence: persistence)
        let kept = try #require(store.add(label: "Kept", content: .video(bookmarkData: Data([1]))))
        let returning = WallpaperBookmark(label: "Returning", content: .video(bookmarkData: Data([2])))

        store.insert(returning, at: 9)
        #expect(store.bookmarks.map(\.id) == [kept.id, returning.id])

        let saves = persistence.saveCount
        store.insert(returning, at: 0)
        #expect(store.bookmarks.map(\.id) == [kept.id, returning.id])
        #expect(persistence.saveCount == saves)
    }

    @Test("A change the archive refuses to save leaves the store showing what is saved")
    func refusedSaveRollsBack() {
        let saved = WallpaperBookmark(label: "Saved", content: .video(bookmarkData: Data([1])))
        let store = BookmarkStore(persistence: RefusingBookmarkPersistence(stored: [saved]))

        store.add(label: "Unsaved", content: .video(bookmarkData: Data([2])))
        #expect(store.bookmarks == [saved], "the store shows an added entry that was never saved")
        store.rename(saved.id, to: "Renamed")
        #expect(store.bookmarks == [saved], "the store shows a rename that was never saved")
        store.remove(saved.id)
        #expect(store.bookmarks == [saved], "the store hides an entry whose removal was never saved")
    }

    @Test("An entry the archive refuses to save is not handed back to the caller")
    func refusedAddReturnsNothing() {
        let store = BookmarkStore(persistence: RefusingBookmarkPersistence(stored: []))

        #expect(store.add(label: "Unsaved", content: .video(bookmarkData: Data([2]))) == nil, "the caller got an entry the store rolled back")
        #expect(store.bookmarks.isEmpty)
    }
}
