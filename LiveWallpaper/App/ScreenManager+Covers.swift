import AppKit
import Foundation
import LiveWallpaperCore

/// Serializes cover captures per entry so a stale in-flight capture cannot overwrite a newer one.
@MainActor
enum CoverCaptureGenerations {
    /// Tokens come from one process-wide counter, so dropping an entry on claim can never reissue an older token.
    private static var lastToken: UInt64 = 0
    private static var pending: [UUID: UInt64] = [:]

    static func begin(_ id: UUID) -> UInt64 {
        lastToken &+= 1
        pending[id] = lastToken
        return lastToken
    }

    static func claim(_ token: UInt64, for id: UUID) -> Bool {
        guard pending[id] == token else { return false }
        pending[id] = nil
        return true
    }
}

extension ScreenManager {
    func captureCover(forBookmark id: UUID, from screen: Screen) {
        guard let configuration = getConfiguration(for: screen) else { return }
        let expectedContent = configuration.activeWallpaper
        let token = CoverCaptureGenerations.begin(id)
        Task { @MainActor in
            let image = await WallpaperCoverCapture.captureWallpaper(
                screen: screen,
                configuration: configuration
            )
            guard CoverCaptureGenerations.claim(token, for: id), let image else { return }
            // The display may have moved on to a different wallpaper while the
            // frame was being read; that frame is not this bookmark.
            guard getConfiguration(for: screen)?.activeWallpaper == expectedContent else { return }
            guard BookmarkStore.shared.bookmarks.contains(where: { $0.id == id }) else { return }
            // No suspension point between storing and naming the file, so the orphan sweep never sees an unnamed cover; a failed write keeps the old cover.
            guard let fileName = WallpaperCoverStore.shared.store(image, for: id) else { return }
            BookmarkStore.shared.setCover(fileName, for: id)
        }
    }

    func captureCover(forScheme id: UUID, from screen: Screen) {
        guard let configuration = getConfiguration(for: screen) else { return }
        let expectedContent = configuration.activeWallpaper
        let token = CoverCaptureGenerations.begin(id)
        Task { @MainActor in
            let image = await WallpaperCoverCapture.captureWithOverlay(
                screen: screen,
                configuration: configuration
            )
            guard CoverCaptureGenerations.claim(token, for: id), let image else { return }
            guard getConfiguration(for: screen)?.activeWallpaper == expectedContent else { return }
            guard SchemeStore.shared.schemes.contains(where: { $0.id == id }) else { return }
            // A failed write keeps the cover `replace` preserved; unnaming it would hand the PNG to the orphan sweep.
            guard let fileName = WallpaperCoverStore.shared.store(image, for: id) else { return }
            SchemeStore.shared.setCover(fileName, for: id)
        }
    }
}
