@testable import LiveWallpaper
import Testing

@Suite("Now Playing visibility keeps one dial per part of the tile")
struct NowPlayingVisibilityTests {
    private typealias Visibility = NowPlayingVisibility
    private typealias Backing = NowPlayingVisibility.TextBacking

    private func resolve(
        opacity: Double = NowPlayingOptions.Defaults.opacity,
        brightness: Double = NowPlayingOptions.Defaults.textBrightness,
        dimmed: Bool = false,
        reduceTransparency: Bool = false,
        increaseContrast: Bool = false
    ) -> Visibility {
        var options = NowPlayingOptions()
        options.opacity = opacity
        options.textBrightness = brightness
        return Visibility.resolve(
            options: options,
            dimmed: dimmed,
            reduceTransparency: reduceTransparency,
            increaseContrast: increaseContrast
        )
    }

    // MARK: Accessibility display settings

    @Test(
        "Reduce Transparency makes the backing opaque at every dial position",
        arguments: [0.2, 0.6, 1.0]
    )
    func reduceTransparencyMakesTheBackingOpaque(opacity: Double) {
        #expect(resolve(opacity: opacity, reduceTransparency: true).textBacking == .opaquePlate)
        #expect(
            resolve(opacity: opacity, reduceTransparency: true, increaseContrast: true).textBacking
                == .opaquePlate,
            "Reduce Transparency already gives the most contrast there is"
        )
    }
}
