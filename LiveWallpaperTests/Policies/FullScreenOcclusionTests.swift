import CoreGraphics
@testable import LiveWallpaper
@testable import LiveWallpaperCore
import Testing

@MainActor
@Suite("FullScreenDetector window-union occlusion")
struct FullScreenOcclusionTests {
    @Test("Overlapping rectangles count the overlap once")
    func overlapCountedOnce() {
        let a = CGRect(x: 0, y: 0, width: 100, height: 100)
        let b = CGRect(x: 50, y: 0, width: 100, height: 100)
        #expect(FullScreenDetector.unionArea(of: [a, b]) == 15000)
    }

    @Test("A full-screen window that stops at the notch's safe area still counts as full screen")
    func fullScreenMayStopAtTheSafeArea() {
        let display = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        let safeArea = CGRect(x: 0, y: 37, width: 1728, height: 1080)
        let notchAvoiding = CGRect(x: 0, y: 37, width: 1728, height: 1080)
        #expect(!FullScreenDetector.windowFillsDisplay(notchAvoiding.intersection(display), display: display))
        #expect(FullScreenDetector.windowFillsDisplay(notchAvoiding, display: display, safeArea: safeArea))
        // A zoomed window below a menu bar on a display without a notch is still an ordinary window.
        let plain = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let zoomed = CGRect(x: 0, y: 30, width: 1920, height: 1050)
        #expect(!FullScreenDetector.windowFillsDisplay(zoomed, display: plain, safeArea: plain))
    }

    @Test("Covered area at the chosen threshold pauses; one step below does not")
    func coveredAreaThreshold() {
        #expect(ScreenManager.isWindowOccluding(occlusionFraction: 0.6, threshold: 0.6))
        #expect(ScreenManager.isWindowOccluding(occlusionFraction: 0.6 - 1e-12, threshold: 0.6))
        #expect(!ScreenManager.isWindowOccluding(occlusionFraction: 0.55, threshold: 0.6))
    }
}
