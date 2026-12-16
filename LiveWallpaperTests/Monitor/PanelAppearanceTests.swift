@testable import LiveWallpaper
import LiveWallpaperCore
import SwiftUI
import Testing

@Suite("Monitor widget card appearance")
struct PanelAppearanceTests {
    @Test("Reduce Transparency overrides the switch")
    @MainActor
    func reduceTransparencyWins() {
        #expect(!MonitorPanelAppearance.usesGlass(true, reduceTransparency: true))
        #expect(!MonitorPanelAppearance.usesGlass(false, reduceTransparency: true))
        #expect(!MonitorPanelAppearance.usesGlass(false, reduceTransparency: false))
    }

    @Test("Turning Liquid Glass off app-wide paints widget cards even where the widget switch asks for glass")
    @MainActor
    func appWideSwitchWins() {
        let preference = LiquidGlassPreference.shared
        defer { preference.isEnabled = true }
        #expect(MonitorPanelAppearance.usesGlass(true, reduceTransparency: false), "glass is on by default on macOS 26")
        preference.isEnabled = false
        #expect(!MonitorPanelAppearance.usesGlass(true, reduceTransparency: false), "the app-wide switch left widget glass on")
        #expect(!AdaptiveGlass.isAvailable, "the app-wide switch left Liquid Glass available to the shared modifiers")
    }
}
