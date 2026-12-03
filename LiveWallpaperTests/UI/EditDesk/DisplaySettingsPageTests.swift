@testable import LiveWallpaper
import Testing

/// The Display section's menus, built from mode lists without touching a real display.
@MainActor
@Suite("Display settings menus")
struct DisplaySettingsPageTests {
    private static func option(
        _ width: Int, _ height: Int, pixels scale: Int = 2, hz: Double = 60, current: Bool = false
    ) -> DisplayModeOption {
        DisplayModeOption(
            key: DisplayModeKey(width: width, height: height, pixelWidth: width * scale, pixelHeight: height * scale, refreshRate: hz),
            isCurrent: current, isNative: false
        )
    }

    @Test("Switching resolution keeps the rate when offered, otherwise takes the fastest")
    func modeKeepsRateOrTakesFastest() {
        let options = [Self.option(1920, 1080, hz: 50), Self.option(1920, 1080, hz: 60), Self.option(1512, 982, hz: 120)]
        let resolution = DisplayResolution(width: 1920, height: 1080, isHiDPI: true)
        #expect(DisplaySettingsPage.mode(for: resolution, refreshRate: 50, in: options)?.refreshRate == 50)
        #expect(DisplaySettingsPage.mode(for: resolution, refreshRate: 120, in: options)?.refreshRate == 60)
    }
}
