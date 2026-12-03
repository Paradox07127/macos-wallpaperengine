@testable import LiveWallpaper
import LiveWallpaperCore
import Testing

@Suite("Desktop picture capture policy")
struct DesktopPictureCapturePolicyTests {
    private static func shouldCapture(
        globallyEnabled: Bool = true,
        userPaused: Bool = false,
        suspended: Bool = false,
        userAbsent: Bool = false,
        wallpaperType: WallpaperType = .video,
        setAsLockScreen: Bool = true
    ) -> Bool {
        LockScreenSnapshotCoordinator.shouldCapture(
            globallyEnabled: globallyEnabled,
            userPaused: userPaused,
            suspended: suspended,
            userAbsent: userAbsent,
            wallpaperType: wallpaperType,
            setAsLockScreen: setAsLockScreen
        )
    }

    @Test("A playing video display that opted in is captured")
    func playingOptedInVideoIsCaptured() {
        #expect(Self.shouldCapture())
    }

    @Test("Nothing is captured while the user is away")
    func userAbsenceSkips() {
        #expect(!Self.shouldCapture(userAbsent: true))
    }
}
