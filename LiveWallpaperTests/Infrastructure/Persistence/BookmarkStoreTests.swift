import AppKit
import Testing
import Foundation
import LiveWallpaperCore
@testable import LiveWallpaper

@MainActor
private final class InMemoryBookmarkPersistence: BookmarkPersisting {
    var stored: [WallpaperBookmark] = []
    private(set) var saveCount = 0

    func load() -> [WallpaperBookmark] { stored }

    func save(_ bookmarks: [WallpaperBookmark]) -> Bool {
        stored = bookmarks
        saveCount += 1
        return true
    }
}

@Suite("BookmarkStore behavior")
@MainActor
struct BookmarkStoreTests {
    private func makeStore(seed: [WallpaperBookmark] = []) -> (BookmarkStore, InMemoryBookmarkPersistence) {
        let persistence = InMemoryBookmarkPersistence()
        persistence.stored = seed
        return (BookmarkStore(persistence: persistence), persistence)
    }

    private func sampleVideoContent(byte: UInt8 = 0x01) -> WallpaperContent {
        .video(bookmarkData: Data([byte]))
    }

    private func sampleSceneContent(workshopID: String = "scene-bookmark") -> WallpaperContent {
        .scene(SceneDescriptor(
            workshopID: workshopID,
            cacheRelativePath: "wpe-cache/\(workshopID)",
            entryFile: "scene.json",
            capabilityTier: .imageOnly,
            dependencyWorkshopIDs: ["123456789012"]
        ))
    }

    private func sampleWPEOrigin(
        workshopID: String = "scene-bookmark",
        bookmark: Data = Data([0xA1, 0xB2])
    ) -> WPEOrigin {
        WPEOrigin(
            workshopID: workshopID,
            title: "Bookmarked Scene",
            originalType: .scene,
            sourceFolderBookmark: bookmark,
            cacheRelativePath: "wpe-cache/\(workshopID)",
            previewFileName: "preview.jpg",
            entryFile: "scene.json",
            resourceLocation: .cache,
            dependencyWorkshopIDs: ["123456789012"]
        )
    }

    @Test("add appends and persists")
    func addAppendsAndPersists() throws {
        let (store, persistence) = makeStore()
        let added = try #require(store.add(label: "My video", content: sampleVideoContent()))

        #expect(store.bookmarks.count == 1)
        #expect(store.bookmarks.first?.id == added.id)
        #expect(persistence.stored.count == 1)
        #expect(persistence.saveCount == 1)
    }

    @Test("An archive whose backup is also unreadable keeps its bytes through a quit flush and an added bookmark")
    func unreadableArchiveKeepsItsBytes() async throws {
        let scratch = try TestScratch.defaultsSuite(prefix: "LiveWallpaperTests.UnreadableBookmarks")
        defer { scratch.discard() }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("UnreadableBookmarks-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let archive = ConfigurationDirectory(root: root).url(for: .wallpaperBookmarks)
        let backup = archive.appendingPathExtension("bak")
        let archiveBytes = Data("[{ not json".utf8)
        let backupBytes = Data("[{ not json either".utf8)
        try archiveBytes.write(to: archive)
        try backupBytes.write(to: backup)
        let manager = SettingsManager(directory: ConfigurationDirectory(root: root), defaults: scratch.defaults)
        let store = BookmarkStore(persistence: SettingsManagerBookmarkPersistence(manager: manager))

        #expect(await manager.flushPendingWrites(), "nothing was edited, yet the flush reported unsaved changes")
        #expect(try Data(contentsOf: archive) == archiveBytes, "the quit flush wrote over the unreadable archive")
        store.add(label: "New", content: sampleVideoContent())
        await manager.waitForPendingWrites()

        #expect(try Data(contentsOf: archive) == archiveBytes, "the first write pushed the unreadable archive aside")
        #expect(try Data(contentsOf: backup) == backupBytes, "the first write replaced the unreadable backup")
        #expect(manager.persistenceStatus.phases[.bookmarks]?.error != nil, "the refused write reported no storage error")
        await TestScratch.discard(root, flushing: manager)
    }

    @Test("removeWPEBookmarks drops all matching workshop shortcuts and persists")
    func removeWPEBookmarksDropsMatchingWorkshopShortcuts() {
        let (store, persistence) = makeStore()
        store.add(
            label: "Origin-backed",
            content: sampleVideoContent(byte: 0x21),
            wpeOrigin: sampleWPEOrigin(workshopID: "shared-workshop")
        )
        store.add(
            label: "Scene descriptor backed",
            content: sampleSceneContent(workshopID: "shared-workshop"),
            wpeOrigin: nil
        )
        store.add(
            label: "Keep",
            content: sampleSceneContent(workshopID: "keep-workshop"),
            wpeOrigin: sampleWPEOrigin(workshopID: "keep-workshop")
        )
        let saveCountBeforeRemove = persistence.saveCount

        store.removeWPEBookmarks(workshopID: "shared-workshop")

        #expect(store.bookmarks.count == 1)
        #expect(store.bookmarks.first?.label == "Keep")
        #expect(persistence.stored.map(\.label) == ["Keep"])
        #expect(persistence.saveCount == saveCountBeforeRemove + 1)
    }

    @Test("WPE bookmark refresh CAS updates matching origin and web content only")
    func wpeBookmarkRefreshUpdatesOnlyMatchingOwner() throws {
        let original = Data("stale-bookmark-owner".utf8)
        let refreshed = Data("refreshed-bookmark-owner".utf8)
        let matchingOrigin = sampleWPEOrigin(
            workshopID: "refresh-me",
            bookmark: original
        )
        let matching = WallpaperBookmark(
            label: "Refresh me",
            content: .html(
                source: .folder(bookmarkData: original, indexFileName: "index.html"),
                config: .default
            ),
            sourceDisplayName: "Refresh me",
            wpeOrigin: matchingOrigin
        )
        let unrelated = WallpaperBookmark(
            label: "Leave me",
            content: sampleSceneContent(workshopID: "leave-me"),
            sourceDisplayName: "Leave me",
            wpeOrigin: sampleWPEOrigin(workshopID: "leave-me", bookmark: original)
        )
        let (store, persistence) = makeStore(seed: [matching, unrelated])
        let saveCountBefore = persistence.saveCount

        #expect(store.replaceWPEOriginBookmark(
            workshopID: "refresh-me",
            matching: original,
            with: refreshed
        ))

        let updated = try #require(store.bookmarks.first(where: { $0.label == "Refresh me" }))
        #expect(updated.wpeOrigin?.sourceFolderBookmark == refreshed)
        #expect(
            updated.content
                == .html(
                    source: .folder(bookmarkData: refreshed, indexFileName: "index.html"),
                    config: .default
                )
        )
        #expect(store.bookmarks.first(where: { $0.label == "Leave me" }) == unrelated)
        #expect(persistence.stored == store.bookmarks)
        #expect(persistence.saveCount == saveCountBefore + 1)
    }

    @Test("WPE bookmark refresh CAS rejects a newer re-grant without writing")
    func wpeBookmarkRefreshRejectsRegrant() {
        let original = Data("stale-bookmark-owner".utf8)
        let newer = Data("new-user-grant".utf8)
        let seed = WallpaperBookmark(
            label: "New grant",
            content: sampleSceneContent(workshopID: "refresh-me"),
            sourceDisplayName: "New grant",
            wpeOrigin: sampleWPEOrigin(workshopID: "refresh-me", bookmark: newer)
        )
        let (store, persistence) = makeStore(seed: [seed])
        let saveCountBefore = persistence.saveCount

        #expect(!store.replaceWPEOriginBookmark(
            workshopID: "refresh-me",
            matching: original,
            with: Data("late-refresh".utf8)
        ))
        #expect(store.bookmarks == [seed])
        #expect(persistence.stored == [seed])
        #expect(persistence.saveCount == saveCountBefore)
    }

    @Test("Local HTML refresh CAS survives reload and can be reapplied")
    func htmlBookmarkRefreshSurvivesReloadAndReapply() throws {
        let original = Data("stale-html-shortcut".utf8)
        let refreshed = Data("refreshed-html-shortcut".utf8)
        let seed = WallpaperBookmark(
            label: "Local dashboard",
            content: .html(
                source: .folder(bookmarkData: original, indexFileName: "index.html"),
                config: .default
            )
        )
        let persistence = InMemoryBookmarkPersistence()
        persistence.stored = [seed]
        let store = BookmarkStore(persistence: persistence)

        #expect(store.replaceHTMLBookmark(
            id: seed.id,
            matching: original,
            with: refreshed
        ))

        let reloaded = BookmarkStore(persistence: persistence)
        let reapplied = try #require(reloaded.bookmarks.first)
        #expect(
            reapplied.content
                == .html(
                    source: .folder(bookmarkData: refreshed, indexFileName: "index.html"),
                    config: .default
                )
        )
    }

    @Test("Local HTML refresh CAS rejects re-grant and leaves unrelated shortcut unchanged")
    func htmlBookmarkRefreshRejectsRegrantAndUnrelatedOwner() {
        let original = Data("stale-html-shortcut".utf8)
        let newerGrant = Data("new-html-grant".utf8)
        let target = WallpaperBookmark(
            label: "Re-granted",
            content: .html(source: .file(bookmarkData: newerGrant), config: .default),
            sourceDisplayName: "Local file"
        )
        let unrelated = WallpaperBookmark(
            label: "Unrelated",
            content: .html(source: .file(bookmarkData: original), config: .default),
            sourceDisplayName: "Local file"
        )
        let (store, persistence) = makeStore(seed: [target, unrelated])
        let saveCountBefore = persistence.saveCount

        #expect(!store.replaceHTMLBookmark(
            id: target.id,
            matching: original,
            with: Data("late-refresh".utf8)
        ))
        #expect(store.bookmarks == [target, unrelated])
        #expect(persistence.saveCount == saveCountBefore)
    }

}

@Suite("WallpaperBookmark Codable")
struct WallpaperBookmarkCodableTests {
    private func roundTrip(_ bookmark: WallpaperBookmark) throws -> WallpaperBookmark {
        let data = try JSONEncoder().encode(bookmark)
        return try JSONDecoder().decode(WallpaperBookmark.self, from: data)
    }

    @Test("Wallpaper Engine scene bookmark round-trips with origin metadata")
    func sceneBookmarkRoundTripsWithOrigin() throws {
        let descriptor = SceneDescriptor(
            workshopID: "scene-origin",
            cacheRelativePath: "wpe-cache/scene-origin",
            entryFile: "scene.json",
            capabilityTier: .degraded,
            dependencyWorkshopIDs: ["123456789012"]
        )
        let origin = WPEOrigin(
            workshopID: "scene-origin",
            title: "Origin Scene",
            originalType: .scene,
            sourceFolderBookmark: Data([0x01, 0x02]),
            cacheRelativePath: "wpe-cache/scene-origin",
            previewFileName: "preview.png",
            entryFile: "scene.json",
            resourceLocation: .cache,
            dependencyWorkshopIDs: ["123456789012"]
        )
        let original = WallpaperBookmark(
            label: "Origin Scene",
            content: .scene(descriptor),
            sourceDisplayName: "Origin Scene",
            wpeOrigin: origin
        )

        let decoded = try roundTrip(original)

        #expect(decoded == original)
        #expect(decoded.wpeOrigin == origin)
    }
}
