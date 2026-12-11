import Foundation
@testable import LiveWallpaper
@testable import LiveWallpaperCore
import Testing

@Suite("WeatherReactivePolicy")
struct WeatherReactivePolicyTests {
    @Test("Global wallpaper disable suppresses both weather particle and widget demand")
    func disabledWallpapersNeverDemandWeather() {
        let overlay = WeatherOverlayConfiguration(particleEffect: .rain, weatherReactive: true)
        for widgetPlaced in [false, true] {
            #expect(!WeatherReactivePolicy.shouldMonitor(
                overlays: [overlay], weatherWidgetPlaced: widgetPlaced, wallpapersEnabled: false
            ))
            #expect(WeatherReactivePolicy.shouldMonitor(
                overlays: [overlay], weatherWidgetPlaced: widgetPlaced, wallpapersEnabled: true
            ))
        }
    }

    @Test("Turning the display's particles off beats Match local weather")
    func displayParticlesOffWinsOverWeather() {
        // `.none` is exactly what "Show on This Display" writes when it is switched off.
        #expect(WeatherReactivePolicy.resolvedParticleEffect(
            chosen: .none, weatherReactive: true, weatherEffect: .snow
        ) == .none)

        #expect(WeatherReactivePolicy.resolvedParticleEffect(
            chosen: .rain, weatherReactive: true, weatherEffect: .snow
        ) == .snow)

        #expect(WeatherReactivePolicy.resolvedParticleEffect(
            chosen: .rain, weatherReactive: false, weatherEffect: .snow
        ) == .rain)
        #expect(WeatherReactivePolicy.resolvedParticleEffect(
            chosen: .none, weatherReactive: false, weatherEffect: .snow
        ) == .none)
    }
}
