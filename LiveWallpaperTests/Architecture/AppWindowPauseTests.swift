import AppKit
import Foundation
@testable import LiveWallpaper
@testable import LiveWallpaperCore
import Testing

@Suite("Per-display app window pause")
@MainActor
struct AppWindowPauseTests {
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

    @Test("Small windows pause only their display; moving and removal restore the previous display")
    func windowMovesAndDisappears() {
        let detector = FullScreenDetector()
        let settings = GlobalSettings(pauseOnFullScreen: false, pauseOnWindowOcclusion: false, pauseOnAppWindow: true)
        for (rect, affected) in [
            (CGRect(x: 20, y: 20, width: 20, height: 20), Set<CGDirectDisplayID>([1])),
            (CGRect(x: 1200, y: 20, width: 300, height: 400), Set<CGDirectDisplayID>([2])),
            (CGRect(x: 900, y: 20, width: 300, height: 400), Set<CGDirectDisplayID>([1, 2])),
            (CGRect(x: 3000, y: 20, width: 300, height: 400), Set<CGDirectDisplayID>()),
        ] {
            detector.scanWindows([window(rect)], screenFrames: displays)
            for (id, _) in displays {
                var inputs = WallpaperPolicyInputs.test()
                inputs.hasAppWindow = detector.appWindowScreens[id] ?? false
                let decision = WallpaperPolicyEngine.decision(inputs: inputs, settings: settings)
                #expect((decision.profile == .suspended) == affected.contains(id))
                #expect(decision.suspendReasons == (affected.contains(id) ? [.appWindow] : []))
            }
        }
        detector.scanWindows([], screenFrames: displays)
        #expect(detector.appWindowScreens.values.allSatisfy { !$0 })
    }
}
