import AppKit
import CoreGraphics
@testable import LiveWallpaperCore
import Testing

@Suite("Full-screen detection across one app's windows")
@MainActor
struct FullScreenDetectorWindowPairTests {
    private let displays: [(id: CGDirectDisplayID, frame: CGRect)] = [
        (1, CGRect(x: 0, y: 0, width: 1000, height: 1000)),
    ]

    private func window(_ frame: CGRect, pid: Int) -> [String: Any] {
        [
            kCGWindowBounds as String: ["X": frame.minX, "Y": frame.minY, "Width": frame.width, "Height": frame.height],
            kCGWindowOwnerName as String: "Browser",
            kCGWindowOwnerPID as String: pid,
            kCGWindowLayer as String: 0,
            kCGWindowAlpha as String: 1.0,
        ]
    }

    @Test("Two windows of one process that tile the display count as full screen")
    func sameProcessTilesDisplay() {
        _ = NSApplication.shared
        let detector = FullScreenDetector()
        detector.scanWindows([
            window(CGRect(x: 0, y: 0, width: 1000, height: 940), pid: 42),
            window(CGRect(x: 0, y: 940, width: 1000, height: 60), pid: 42),
        ], screenFrames: displays)
        #expect(detector.hiddenScreens[1] == true)
    }

    @Test("Windows of different processes that tile the display are occlusion, not full screen")
    func differentProcessesOnlyOcclude() {
        _ = NSApplication.shared
        let detector = FullScreenDetector()
        detector.scanWindows([
            window(CGRect(x: 0, y: 0, width: 1000, height: 500), pid: 42),
            window(CGRect(x: 0, y: 500, width: 1000, height: 500), pid: 43),
        ], screenFrames: displays)
        #expect(detector.hiddenScreens[1] != true)
        #expect(detector.occlusionFraction(for: 1) >= 0.85)
    }

    @Test("One process's windows short of the full display are not full screen")
    func sameProcessShortOfDisplay() {
        _ = NSApplication.shared
        let detector = FullScreenDetector()
        detector.scanWindows([
            window(CGRect(x: 0, y: 0, width: 1000, height: 500), pid: 42),
            window(CGRect(x: 0, y: 500, width: 1000, height: 490), pid: 42),
        ], screenFrames: displays)
        #expect(detector.hiddenScreens[1] != true)
        #expect(detector.occlusionFraction(for: 1) >= 0.85)
    }
}
