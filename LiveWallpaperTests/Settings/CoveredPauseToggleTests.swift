@testable import LiveWallpaper
import LiveWallpaperCore
import SwiftUI
import Testing

@MainActor
@Suite("Pause when covered by windows switch")
struct CoveredPauseToggleTests {
    @MainActor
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

    @Test("The switch writes full screen and occlusion together")
    func switchWritesFullScreenAndOcclusion() {
        let box = SettingsBox(GlobalSettings())
        let toggle = Self.toggle(box)

        toggle.wrappedValue = false
        #expect(!box.settings.pauseOnFullScreen)
        #expect(!box.settings.pauseOnWindowOcclusion)

        toggle.wrappedValue = true
        #expect(box.settings.pauseOnFullScreen)
        #expect(box.settings.pauseOnWindowOcclusion)
    }
}
