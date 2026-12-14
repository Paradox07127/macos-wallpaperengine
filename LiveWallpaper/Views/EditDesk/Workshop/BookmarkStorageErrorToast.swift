#if !LITE_BUILD
import Foundation
import LiveWallpaperCore

extension WorkshopBookmarkStore: BookmarkStorageErrorSource {
    static var saveFailedText: String {
        String(localized: "Couldn't save your likes. Your existing likes have been kept.", bundle: .appLanguage)
    }

    static var unreadableText: String {
        String(
            localized: "Couldn't read your likes. Reset discards them so new likes can be saved.",
            bundle: .appLanguage,
            comment: "Workshop likes alert when the saved likes can't be decoded; the Reset button discards them."
        )
    }
}
#endif
