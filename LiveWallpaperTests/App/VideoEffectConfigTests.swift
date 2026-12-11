import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import Testing

@Suite("VideoEffectConfig")
struct VideoEffectConfigTests {
    @Test("Legacy JSON without particleDensity decodes to 1.0")
    func legacyJsonDefaultsParticleDensityToOne() throws {
        let legacyJSON = Data("""
        {
            "blurRadius": 0,
            "saturation": 1.0,
            "brightness": 0,
            "warmth": 6500,
            "vignetteIntensity": 0,
            "autoTimeTint": false,
            "weatherReactive": false
        }
        """.utf8)

        let decoded = try JSONDecoder().decode(VideoEffectConfig.self, from: legacyJSON)
        #expect(decoded.particleDensity == 1.0)
    }
}
