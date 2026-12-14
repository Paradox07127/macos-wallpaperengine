import AppKit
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

    @Test(
        "Deep hibernation and the desktop Monitor overlay treat 0.85 coverage as occluded and 0.80 as not",
        .serialized,
        arguments: [(CGFloat(850), true), (CGFloat(800), false)]
    )
    func fixedOcclusionThresholdGatesHibernationAndOverlay(coveredHeight: CGFloat, occluded: Bool) async throws {
        let nsScreen = try #require(NSScreen.screens.first)
        let screen = Screen(nsScreen: nsScreen)
        let detector = FullScreenDetector()
        let manager = ScreenManager(startupOptions: ScreenManagerStartupOptions(
            restoreSavedWallpapers: false,
            startAutomation: false,
            powerMonitor: FakePowerMonitor(),
            fullScreenDetector: detector,
            displayRegistry: FakeDisplayRegistry(screens: [screen]),
            featureCatalog: FeatureCatalog(capabilities: .pro)
        ))
        let target = HibernationRecordingTarget()
        let session = AmbientWallpaperSession(window: NSWindow(), wallpaperType: .html, performanceTarget: target)
        defer {
            session.cleanup()
            OverlayController.shared.teardownAll()
            manager.tearDownForTermination()
            detector.stop()
        }
        let liveScreen = try #require(manager.screens.first { $0.id == screen.id })
        liveScreen.installRuntimeSession(session)
        manager.wallpapersGloballyEnabled = true
        manager.monitorOverlays = [
            liveScreen.displayFingerprint: MonitorOverlayConfiguration(enabled: true, level: .desktop),
        ]
        manager.reconcileMonitorOverlays()
        #expect(detector.isFallbackPollingEnabled, "a desktop overlay must keep coverage live")

        detector.scanWindows([
            [
                kCGWindowBounds as String: ["X": 0, "Y": 0, "Width": 1000, "Height": coveredHeight],
                kCGWindowOwnerName as String: "Browser",
                kCGWindowOwnerPID as String: 42,
                kCGWindowLayer as String: 0,
                kCGWindowAlpha as String: 1.0,
            ],
        ], screenFrames: [(liveScreen.id, CGRect(x: 0, y: 0, width: 1000, height: 1000))])
        manager.memoryPressureLevel = .critical
        manager.refreshPerformancePolicyForAllScreens()
        manager.refreshMonitorOverlayVisibility()

        #expect(target.hibernationEligible == occluded)
        let visibleLayers = await OverlayController.shared.captureOverlayLayers(screenID: liveScreen.id)
        #expect(visibleLayers.isEmpty == occluded)
    }
}

@MainActor
private final class HibernationRecordingTarget: WallpaperPerformanceConfigurable, WallpaperHibernationEligible {
    private(set) var hibernationEligible: Bool?

    func applyPerformanceProfile(_: WallpaperPerformanceProfile) {}

    func setHibernationEligible(_ eligible: Bool, immediately _: Bool) {
        hibernationEligible = eligible
    }
}
