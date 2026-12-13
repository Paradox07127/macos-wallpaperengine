#if !LITE_BUILD
import AppKit
import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import Observation
import SwiftUI
import Testing

@Suite("Workshop bookmarks")
@MainActor
struct WorkshopBookmarkTests {
    @MainActor
    private final class MemoryBookmarks: BookmarkPersisting {
        var saved: [WallpaperBookmark] = []

        func load() -> [WallpaperBookmark] {
            saved
        }

        func save(_ bookmarks: [WallpaperBookmark]) -> Bool {
            saved = bookmarks
            return true
        }
    }

    private static func origin(_ workshopID: String) -> WPEOrigin {
        WPEOrigin(
            workshopID: workshopID, title: "Rain", originalType: .video,
            sourceFolderBookmark: Data("missing-source".utf8),
            cacheRelativePath: "wpe-cache/\(workshopID)", previewFileName: nil,
            entryFile: "video.mp4", resourceLocation: .cache
        )
    }

    /// A playable local bookmark whose provenance is `workshopID`.
    private static func addLocal(_ workshopID: String, to store: BookmarkStore) throws -> WallpaperBookmark {
        try #require(store.add(label: "Rain", content: .video(bookmarkData: Data(workshopID.utf8)), wpeOrigin: origin(workshopID)))
    }

    private static func saved(_ id: UInt64, rawTitle: String? = "Rain") -> WorkshopBookmark {
        WorkshopBookmark(id: id, rawTitle: rawTitle, previewImageURL: nil, tags: [])
    }

    private static func queryItem(_ id: UInt64, rawTitle: String? = "Rain") -> WorkshopQueryItem {
        WorkshopQueryItem(
            id: id, rawTitle: rawTitle, shortDescription: "", creatorID: nil,
            previewImageURL: nil, fileSizeBytes: nil, timeUpdated: nil,
            subscriptionCount: nil, rating: nil, tags: [], visibility: .unknown,
            isBanned: false, steamCommunityURL: WorkshopCommunityURL.item(itemID: id)
        )
    }

    private static func stores(_ name: String) throws -> (BookmarkStore, WorkshopBookmarkStore, TestScratch.DefaultsSuite) {
        let suite = try TestScratch.defaultsSuite("workshop.bookmarks.\(name)")
        return (BookmarkStore(persistence: MemoryBookmarks()), WorkshopBookmarkStore(defaults: suite.defaults), suite)
    }

    @Test("Unliking leaves the wallpaper library's saved entries for that item alone")
    func unlikingKeepsLibraryEntries() throws {
        let (local, workshop, suite) = try Self.stores("unlike")
        defer { suite.discard() }
        _ = try Self.addLocal("424242", to: local)
        workshop.add(Self.saved(424_242))

        WorkshopBookmarkActions.toggle(Self.queryItem(424_242), workshopStore: workshop)

        #expect(!workshop.contains(424_242))
        #expect(local.containsWPEBookmark(workshopID: "424242"), "unliking deleted the library's saved entries for the item")
    }

    @Test("A hosted Likes grid follows loaded metadata and like actions without rebuilding its host")
    func hostedLikesGridRefreshesAfterMetadataAndLikeChanges() async throws {
        let (_, workshop, suite) = try Self.stores("hostedLikes")
        defer { suite.discard() }
        for id: UInt64 in [1, 2] {
            workshop.add(WorkshopBookmark(
                id: id, rawTitle: "Rain", previewImageURL: nil, tags: [],
                createdAt: Date(timeIntervalSince1970: Double(id) * 100)
            ))
        }
        let input = WorkshopLikesRefreshInput()
        input.browseItems = [Self.queryItem(2, rawTitle: "Loaded first"), Self.queryItem(2, rawTitle: "Loaded duplicate")]
        let host = NSHostingView(rootView: WorkshopLikesRefreshGrid(store: workshop, input: input)
            .frame(width: 640, height: 260))
        let window = ParkedTestWindow(
            contentRect: CGRect(x: 0, y: 0, width: 640, height: 260),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.parkOffScreen()
        defer {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
        @MainActor func rendered(_ ids: [UInt64], titles: [String?]) async -> Bool {
            let deadline = ContinuousClock.now + .seconds(2)
            while ContinuousClock.now < deadline {
                host.layoutSubtreeIfNeeded()
                if input.renderedItems.map(\.id) == ids, input.renderedItems.map(\.rawTitle) == titles {
                    return true
                }
                try? await Task.sleep(for: .milliseconds(10))
            }
            return false
        }
        #expect(await rendered([2, 1], titles: ["Loaded first", "Rain"]))

        input.browseItems = [Self.queryItem(1, rawTitle: "New remote title")]
        #expect(await rendered([2, 1], titles: ["Rain", "New remote title"]))
        WorkshopBookmarkActions.toggle(Self.queryItem(2), workshopStore: workshop)
        #expect(await rendered([1], titles: ["New remote title"]))
        WorkshopBookmarkActions.toggle(Self.queryItem(3, rawTitle: "New like"), workshopStore: workshop)
        #expect(await rendered([3, 1], titles: ["New like", "New remote title"]))
    }

    @Test("Deleting one library copy keeps the saved records another copy of the same Workshop ID still owns")
    func deletingOneCopyKeepsSharedRecords() throws {
        let (local, _, suite) = try Self.stores("sharedCopy")
        defer { suite.discard() }
        let marks = LibraryBookmarkStore(defaults: suite.defaults)
        let bookmark = try Self.addLocal("424242", to: local)
        marks.add("workshop:424242")
        marks.add("bookmark:\(bookmark.id)")
        let remaining = WPEHistoryEntry(origin: Self.origin("424242"), importedAt: Date(timeIntervalSince1970: 1_700_000_000))

        WorkshopSavedRecords.remove(workshopID: "424242", bookmarks: local, libraryBookmarks: marks, history: { [remaining] })
        #expect(local.containsWPEBookmark(workshopID: "424242"), "deleting one copy removed the saved entries the other copy owns")
        #expect(marks.contains("workshop:424242"), "deleting one copy removed the other copy's library mark")
        #expect(marks.contains("bookmark:\(bookmark.id)"), "deleting one copy removed the saved entry's library mark")

        WorkshopSavedRecords.remove(workshopID: "424242", bookmarks: local, libraryBookmarks: marks, history: { [] })
        #expect(!local.containsWPEBookmark(workshopID: "424242"), "deleting the last copy left its saved entries behind")
        #expect(!marks.contains("workshop:424242"), "deleting the last copy left its library mark behind")
    }

}

@MainActor @Observable
private final class WorkshopLikesRefreshInput {
    var browseItems: [WorkshopQueryItem] = []
    @ObservationIgnored var renderedItems: [WorkshopQueryItem] = []
}

private struct WorkshopLikesRefreshGrid: View {
    let store: WorkshopBookmarkStore
    let input: WorkshopLikesRefreshInput

    var body: some View {
        let items = WorkshopBookmarkActions.likedItems(browseItems: input.browseItems, workshopStore: store)
        LibraryGalleryGrid(size: .small, aspect: .square, columnWidth: DesignTokens.LibraryGrid.workshopBrowseColumnWidth) {
            ForEach(items) { item in
                BrowseCard(
                    item: item, cardPreferences: GalleryCardPreferences(), reduceMotion: true,
                    isBookmarked: true, onBookmark: { WorkshopBookmarkActions.toggle(item, workshopStore: store) }
                )
                .equatable()
            }
        }
        .onChange(of: items, initial: true) { _, shown in input.renderedItems = shown }
    }
}
#endif
