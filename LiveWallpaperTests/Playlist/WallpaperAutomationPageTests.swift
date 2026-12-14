import CoreGraphics
import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import Testing

@MainActor
@Suite("Wallpaper automation page")
struct WallpaperAutomationPageTests {
    private func rect(_ slot: PlaylistCrate.Slot) -> CGRect {
        let size = CGSize(width: PlaylistCrate.cardSize.width * slot.scale, height: PlaylistCrate.cardSize.height * slot.scale)
        return CGRect(x: slot.center.x - size.width / 2, y: slot.center.y - size.height / 2, width: size.width, height: size.height)
    }

    @Test("The add card stays clear of every record however long the queue is", arguments: [0, 1, 2, 5, 15, 30])
    func addCardIsNeverCovered(upcoming: Int) {
        let add = rect(PlaylistCrate.addCardSlot)
        for offset in -30 ... upcoming {
            let record = rect(PlaylistCrate.slot(offset))
            #expect(!add.intersects(record), "the add card sits under the record \(offset) places from the centre")
        }
        #expect(PlaylistCrate.canvas.contains(add), "the add card hangs off the crate")
    }

    @Test("Once the queue is saved, the playing record follows the cursor, not the row the page inserted")
    func nowPlayingFollowsTheSavedCursor() {
        let inserted = WallpaperQueueEntry(title: "A", content: .html(source: .inline("A"), config: .default))
        let next = WallpaperQueueEntry(title: "B", content: .html(source: .inline("B"), config: .default))
        var config = ScreenConfiguration(screenID: 1, wallpaper: next.content)
        config.wallpaperMode = .playlist
        config.wallpaperQueue = [inserted, next]
        config.playlistCursorIndex = 1

        let playing = WallpaperAutomationSheet.nowPlayingEntryID(in: config, insertedCurrent: inserted.id, previewing: nil)
        #expect(playing == next.id, "the crate stayed on the row inserted when the page opened")
    }

    @Test("A skipped wallpaper that is also excluded counts once")
    func sidelinedCountHasNoDuplicates() {
        let bookmark = WallpaperBookmark(label: "Video", content: .video(bookmarkData: Data([1])))
        let item = LiveWallpaper.LibraryItem(
            id: "bookmark:\(bookmark.id)", title: bookmark.label, kind: .video, source: .bookmark(bookmark),
            isSteam: false, createdAt: bookmark.createdAt, lastUsedAt: bookmark.lastUsedAt, onDisplays: [],
            thumbnail: .bookmark(bookmark), metadata: nil, isVariant: false, parentID: nil, isSupported: true
        )
        let count = WallpaperAutomationSheet.sidelinedCount(excludedIDs: [item.id], failedIDs: [item.id], in: [item])
        #expect(count == 1)
    }

    @Test("Leaving without editing a stored schedule that has an empty slot closes without asking")
    func untouchedUnsavableScheduleClosesDirectly() {
        #expect(!WallpaperAutomationSheet.asksBeforeClosing(canSave: false, hasUnwrittenEdits: false))
    }

    @Test("Leaving after an edit that cannot be saved asks first")
    func unsavableEditAsksFirst() {
        #expect(WallpaperAutomationSheet.asksBeforeClosing(canSave: false, hasUnwrittenEdits: true))
        #expect(!WallpaperAutomationSheet.asksBeforeClosing(canSave: true, hasUnwrittenEdits: true))
    }

    #if !LITE_BUILD
    @Test("Picking a library item for a single wallpaper puts it on the display")
    func singlePickAppliesToDisplay() async throws {
        let manager = DeferredWallpaperApplying()
        let entry = manager.entry
        let item = LiveWallpaper.LibraryItem(
            id: "workshop:\(entry.origin.workshopID)", title: entry.origin.title, kind: .scene, source: .workshop(entry),
            isSteam: true, createdAt: entry.importedAt, lastUsedAt: nil, onDisplays: [],
            thumbnail: .workshop(entry), metadata: nil, isVariant: false, parentID: nil, isSupported: true
        )
        let intent = try #require(ModalActions.intent(for: item))
        let router = ApplyRouter(
            manager: manager, bookmarks: BookmarkStore(persistence: InMemoryBookmarkPersistence()), sceneCapable: true,
            confirmationTimeout: .seconds(1)
        )

        let report = await WallpaperAutomationSheet.applySingle(intent, to: manager.first, router: router, undo: nil)

        #expect(report.outcome == .applied)
        #expect(manager.getConfiguration(for: manager.first)?.wpeOrigin == entry.origin, "the display still shows its old wallpaper")
    }
    #endif
}
