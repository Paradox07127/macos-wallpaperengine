import Foundation
import LiveWallpaperCore

@MainActor
protocol BookmarkStorageErrorSource: AnyObject {
    var hasStorageError: Bool { get }
    var isArchiveUnreadable: Bool { get }
    func dismissStorageError()
    func resetUnreadableArchive()
    static var saveFailedText: String { get }
    static var unreadableText: String { get }
}

extension LibraryBookmarkStore: BookmarkStorageErrorSource {
    static var saveFailedText: String {
        String(localized: "Couldn't save your bookmarks. Your existing bookmarks have been kept.", bundle: .appLanguage)
    }

    static var unreadableText: String {
        String(
            localized: "Couldn't read your bookmarks. Reset discards them so new bookmarks can be saved.",
            bundle: .appLanguage,
            comment: "Wallpaper Library bookmarks alert when the saved marks can't be decoded; the Reset button discards them."
        )
    }
}

@MainActor
enum BookmarkStorageErrorToast {
    static func sync<Store: BookmarkStorageErrorSource>(
        _ store: Store, shown: EditDeskToastCenter.Toast.ID?, in center: EditDeskToastCenter
    ) -> EditDeskToastCenter.Toast.ID? {
        let hasError = store.hasStorageError
        let isShowing = center.toasts.contains { $0.id == shown }
        if shown != nil, !isShowing, hasError {
            store.dismissStorageError()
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
        guard store.isArchiveUnreadable else {
            return center.post(Store.saveFailedText, style: .failure)
        }
        return center.post(
            Store.unreadableText,
            style: .failure,
            action: EditDeskToastCenter.Toast.Action(
                title: String(localized: "Reset", bundle: .appLanguage), perform: { store.resetUnreadableArchive() }
            )
        )
    }
}
