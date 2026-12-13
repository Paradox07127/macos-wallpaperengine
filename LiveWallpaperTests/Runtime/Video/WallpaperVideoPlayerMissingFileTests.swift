import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import Testing

@MainActor
@Suite("Wallpaper video with a missing file")
struct WallpaperVideoPlayerMissingFileTests {
    @Test("A file that no longer exists reports a missing file, not denied access")
    func deletedFileReportsMissing() {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("missing-video-\(UUID().uuidString).mov")
        let player = WallpaperVideoPlayer(url: url, frame: CGRect(x: 0, y: 0, width: 128, height: 128))
        defer { player.cleanup() }

        #expect(player.runtimeError == .fileMissing(url))
    }
}
