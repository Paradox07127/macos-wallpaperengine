import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import Testing

@MainActor
@Suite("Library bookmark storage error toast")
struct LibraryBookmarkStorageErrorToastTests {
    private static func unreadableStore(_ name: String) throws -> (LibraryBookmarkStore, TestScratch.DefaultsSuite) {
        let suite = try TestScratch.defaultsSuite("library.bookmarks.toast.\(name)")
        suite.defaults.set(Data("not json".utf8), forKey: LibraryBookmarkStore.preferencesKey)
        return (LibraryBookmarkStore(defaults: suite.defaults), suite)
    }

    @Test("An unreadable archive raises a failure toast whose Reset discards it")
    func unreadableArchiveOffersReset() throws {
        let (store, suite) = try Self.unreadableStore("reset")
        defer { suite.discard() }
        #expect(store.hasStorageError, "control: the fixture did not make the archive unreadable")
        let center = EditDeskToastCenter()

        let shown = try #require(LibraryBookmarkStorageErrorToast.sync(store, shown: nil, in: center), "no toast for the storage error")
        let toast = try #require(center.toasts.first { $0.id == shown })
        #expect(toast.style == .failure)
        #expect(toast.lifetime == nil, "the error toast expires on its own")
        #expect(toast.text == String(
            localized: "Couldn't read your bookmarks. Reset discards them so new bookmarks can be saved.", bundle: .appLanguage
        ))
        #expect(toast.action?.title == String(localized: "Reset", bundle: .appLanguage))
        #expect(LibraryBookmarkStorageErrorToast.sync(store, shown: shown, in: center) == shown, "a second sync posted a second toast")
        #expect(center.toasts.count == 1)

        center.performAction(shown)
        #expect(!store.hasStorageError)
        #expect(!store.isArchiveUnreadable)
        #expect(suite.defaults.object(forKey: LibraryBookmarkStore.preferencesKey) == nil, "Reset left the archive in place")
        #expect(center.toasts.isEmpty)
        #expect(LibraryBookmarkStorageErrorToast.sync(store, shown: shown, in: center) == nil)
    }

    @Test("Closing the toast acknowledges the error instead of raising it again")
    func closingAcknowledges() throws {
        let (store, suite) = try Self.unreadableStore("close")
        defer { suite.discard() }
        let center = EditDeskToastCenter()

        let shown = try #require(LibraryBookmarkStorageErrorToast.sync(store, shown: nil, in: center))
        center.dismiss(shown)
        #expect(LibraryBookmarkStorageErrorToast.sync(store, shown: shown, in: center) == nil, "a closed toast came back")
        #expect(!store.hasStorageError, "closing the toast left the error unacknowledged")
        #expect(center.toasts.isEmpty)
    }
}
