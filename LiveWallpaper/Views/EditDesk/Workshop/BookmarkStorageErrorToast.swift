#if !LITE_BUILD
import Foundation
import LiveWallpaperCore

@MainActor
enum BookmarkStorageErrorToast {
    static func sync(
        _ store: WorkshopBookmarkStore, shown: EditDeskToastCenter.Toast.ID?, in center: EditDeskToastCenter
    ) -> EditDeskToastCenter.Toast.ID? {
        LibraryBookmarkStorageErrorToast.syncStorageError(
            hasError: store.hasStorageError,
            isArchiveUnreadable: store.isArchiveUnreadable,
            acknowledge: { store.dismissStorageError() },
            reset: { store.resetUnreadableArchive() },
            saveFailedText: String(localized: "Couldn't save your likes. Your existing likes have been kept.", bundle: .appLanguage),
            unreadableText: String(
                localized: "Couldn't read your likes. Reset discards them so new likes can be saved.",
                bundle: .appLanguage,
                comment: "Workshop likes alert when the saved likes can't be decoded; the Reset button discards them."
            ),
            shown: shown,
            in: center
        )
    }
}
#endif
