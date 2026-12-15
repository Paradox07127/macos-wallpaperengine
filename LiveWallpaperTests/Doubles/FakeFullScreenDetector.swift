import CoreGraphics
import Foundation
import LiveWallpaperCore

@MainActor
final class FakeFullScreenDetector: FullScreenDetecting {
    private var storedHiddenScreens: [CGDirectDisplayID: Bool]
    private var storedOcclusionFractions: [CGDirectDisplayID: CGFloat]

    private(set) var stopCallCount = 0
    private(set) var setFallbackPollingEnabledValues: [Bool] = []

    init(
        hiddenScreens: [CGDirectDisplayID: Bool] = [:],
        occlusionFractions: [CGDirectDisplayID: CGFloat] = [:]
    ) {
        storedHiddenScreens = hiddenScreens
        storedOcclusionFractions = occlusionFractions
    }

    var hiddenScreens: [CGDirectDisplayID: Bool] {
        storedHiddenScreens
    }

    var occlusionFractions: [CGDirectDisplayID: CGFloat] {
        storedOcclusionFractions
    }

    func isDesktopHidden(for screenID: CGDirectDisplayID) -> Bool {
        storedHiddenScreens[screenID] ?? false
    }

    func occlusionFraction(for screenID: CGDirectDisplayID) -> Double {
        Double(storedOcclusionFractions[screenID] ?? 0)
    }

    func checkNow() {}

    /// Mirrors the real detector: the last value pushed, defaulting to live so
    /// existing tests keep exercising the coverage-driven paths.
    private(set) var isFallbackPollingEnabled = true

    func setFallbackPollingEnabled(_ enabled: Bool) {
        setFallbackPollingEnabledValues.append(enabled)
        isFallbackPollingEnabled = enabled
    }

    func stop() {
        stopCallCount += 1
    }
}
