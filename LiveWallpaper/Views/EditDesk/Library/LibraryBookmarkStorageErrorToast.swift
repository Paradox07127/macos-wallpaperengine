import Foundation
import LiveWallpaperCore

@MainActor
enum LibraryBookmarkStorageErrorToast {
    static func sync(
        _ store: LibraryBookmarkStore, shown: EditDeskToastCenter.Toast.ID?, in center: EditDeskToastCenter
    ) -> EditDeskToastCenter.Toast.ID? {
        syncStorageError(
            hasError: store.hasStorageError,
            isArchiveUnreadable: store.isArchiveUnreadable,
            acknowledge: { store.dismissStorageError() },
            reset: { store.resetUnreadableArchive() },
            saveFailedText: String(localized: "Couldn't save your bookmarks. Your existing bookmarks have been kept.", bundle: .appLanguage),
            unreadableText: String(
                localized: "Couldn't read your bookmarks. Reset discards them so new bookmarks can be saved.",
                bundle: .appLanguage,
                comment: "Wallpaper Library bookmarks alert when the saved marks can't be decoded; the Reset button discards them."
            ),
            shown: shown,
            in: center
        )
    }

    /// Keeps one failure toast up while a store reports a storage error, and returns the toast now showing.
    /// Closing the toast acknowledges the error, so the next failed save raises a new one.
    static func syncStorageError(
        hasError: Bool,
        isArchiveUnreadable: Bool,
        acknowledge: () -> Void,
        reset: @escaping @MainActor () -> Void,
        saveFailedText: String,
        unreadableText: String,
        shown: EditDeskToastCenter.Toast.ID?,
        in center: EditDeskToastCenter
    ) -> EditDeskToastCenter.Toast.ID? {
        let isShowing = center.toasts.contains { $0.id == shown }
        if shown != nil, !isShowing, hasError {
            acknowledge()
            return nil
        }
        guard hasError else {
            if let shown {
                center.dismiss(shown)
            }
            return nil
        }
        if isShowing {
            return shown
        }
        guard isArchiveUnreadable else {
            return center.post(saveFailedText, style: .failure)
        }
        return center.post(
            unreadableText,
            style: .failure,
            action: EditDeskToastCenter.Toast.Action(title: String(localized: "Reset", bundle: .appLanguage), perform: reset)
        )
    }
}
