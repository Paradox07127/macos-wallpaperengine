@testable import LiveWallpaperCore
import Testing

@Suite("Floating glyph backing honours accessibility display settings")
struct FloatingGlyphBackingTests {
    @Test("Reduce Transparency outranks glass availability", arguments: [true, false])
    func reduceTransparencyOutranksAvailability(glassAvailable: Bool) {
        let backing = FloatingGlyphBacking.resolve(
            glassAvailable: glassAvailable,
            reduceTransparency: true,
            increasedContrast: false
        )
        #expect(backing == .opaque(bordered: false))
    }
}
