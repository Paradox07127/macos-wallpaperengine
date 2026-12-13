@testable import LiveWallpaper
import LiveWallpaperCore
import SwiftUI
import Testing

@MainActor
@Suite("Pause when covered by windows switch")
struct CoveredPauseToggleTests {
    private final class SettingsBox {
        var settings: GlobalSettings

        init(_ settings: GlobalSettings) {
            self.settings = settings
        }

        func flag(_ keyPath: WritableKeyPath<GlobalSettings, Bool>) -> Binding<Bool> {
            Binding(get: { self.settings[keyPath: keyPath] }, set: { self.settings[keyPath: keyPath] = $0 })
        }
    }

    private static func toggle(_ box: SettingsBox) -> Binding<Bool> {
        CoveredPauseToggle.binding(
            fullScreen: box.flag(\.pauseOnFullScreen),
            windowOcclusion: box.flag(\.pauseOnWindowOcclusion),
            commit: {}
        )
    }

    @Test("Default settings pause on full screen and occlusion, so the switch reads on")
    func defaultSettingsReadOn() {
        #expect(Self.toggle(SettingsBox(GlobalSettings())).wrappedValue)
    }

    @Test("The switch writes full screen and occlusion and leaves any-app-window pausing as it was", arguments: [false, true])
    func switchLeavesAppWindowPausing(appWindow: Bool) {
        let box = SettingsBox(GlobalSettings(pauseOnAppWindow: appWindow))
        let toggle = Self.toggle(box)

        toggle.wrappedValue = false
        #expect(!box.settings.pauseOnFullScreen)
        #expect(!box.settings.pauseOnWindowOcclusion)
        #expect(box.settings.pauseOnAppWindow == appWindow)

        toggle.wrappedValue = true
        #expect(box.settings.pauseOnFullScreen)
        #expect(box.settings.pauseOnWindowOcclusion)
        #expect(box.settings.pauseOnAppWindow == appWindow)
    }
}
