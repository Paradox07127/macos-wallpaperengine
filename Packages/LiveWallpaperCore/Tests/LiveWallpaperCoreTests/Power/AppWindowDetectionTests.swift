import AppKit
import CoreGraphics
@testable import LiveWallpaperCore
import Testing

@Suite("Window coverage detection")
@MainActor
struct WindowCoverageDetectionTests {
    private let displays: [(id: CGDirectDisplayID, frame: CGRect)] = [
        (1, CGRect(x: 0, y: 0, width: 1000, height: 1000)),
        (2, CGRect(x: 1000, y: 0, width: 1000, height: 1000)),
    ]

    private func window(_ frame: CGRect, owner: String = "WhatsApp", layer: Int = 0, alpha: Double = 1) -> [String: Any] {
        [
            kCGWindowBounds as String: ["X": frame.minX, "Y": frame.minY, "Width": frame.width, "Height": frame.height],
            kCGWindowOwnerName as String: owner,
            kCGWindowLayer as String: layer,
            kCGWindowAlpha as String: alpha,
        ]
    }

    @Test("A coverage that is an exact multiple of the step keeps that step")
    func exactCoverageQuantizesToItsOwnStep() {
        _ = NSApplication.shared
        let detector = FullScreenDetector()
        detector.scanWindows([window(CGRect(x: 0, y: 0, width: 600, height: 1000))], screenFrames: displays)
        #expect(abs((detector.occlusionFractions[1] ?? 0) - 0.6) < 1e-9)
    }

    @Test("Desktop surfaces, system panels and transparent windows cannot pause themselves")
    func ignoresNonAppSurfaces() {
        _ = NSApplication.shared
        let detector = FullScreenDetector()
        let rect = CGRect(x: 10, y: 10, width: 300, height: 400)
        detector.scanWindows([
            window(rect, owner: "Dock"), window(rect, owner: "Window Server"),
            window(rect, owner: "SystemUIServer"), window(rect, layer: -1),
            window(rect, layer: 2), window(rect, alpha: 0),
        ], screenFrames: displays)
        #expect(detector.occlusionFractions.values.allSatisfy { $0 == 0 })
        detector.scanWindows([window(rect, owner: "Finder")], screenFrames: displays)
        #expect((detector.occlusionFractions[1] ?? 0) > 0, "Ordinary Finder windows still count")
    }
}

@Suite("Detection when displays share one Space")
@MainActor
struct SharedSpaceDetectionTests {
    private let displays: [(id: CGDirectDisplayID, frame: CGRect)] = [
        (1, CGRect(x: 0, y: 0, width: 1000, height: 1000)),
        (2, CGRect(x: 1000, y: 0, width: 1000, height: 1000)),
    ]
    private let coveringWindow: [String: Any] = [
        kCGWindowBounds as String: ["X": 0, "Y": 0, "Width": 1000, "Height": 900] as [String: CGFloat],
        kCGWindowOwnerName as String: "WhatsApp",
        kCGWindowLayer as String: 0,
        kCGWindowAlpha as String: 1.0,
    ]

    private func detect(_ detector: FullScreenDetector, systemFullScreen: Bool) {
        detector.detect(
            screenFrames: displays,
            safeAreaFrames: [:],
            screensHaveSeparateSpaces: false,
            systemFullScreen: systemFullScreen
        ) { [coveringWindow] in [coveringWindow] }
    }

    @Test("Only the system full-screen flag decides, windows are not scanned")
    func systemFlagDecides() {
        _ = NSApplication.shared
        let detector = FullScreenDetector()

        detect(detector, systemFullScreen: false)
        #expect(detector.hiddenScreens == [1: false, 2: false])
        #expect(detector.occludedScreens == [1: false, 2: false], "A covering window must not occlude without separate Spaces")
        #expect(detector.occlusionFractions == [1: 0, 2: 0])

        detect(detector, systemFullScreen: true)
        #expect(detector.hiddenScreens == [1: true, 2: true])
        #expect(detector.occludedScreens == [1: true, 2: true])
        #expect(detector.occlusionFractions == [1: 1, 2: 1])
    }
}
