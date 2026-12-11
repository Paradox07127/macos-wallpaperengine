@testable import LiveWallpaperProWPE
import XCTest

final class ParityLayerQuadTests: XCTestCase {
    /// RenderDoc vertex input for a 3840×2160 layer (windows-capture-20261007 center-a1 phase2).
    func testLayerQuadMatchesCapture() {
        let quad = WPEParityLayerQuad.layer(size: SIMD2(3840, 2160))
        XCTAssertEqual(quad.vertices.map(\.position), [
            SIMD3(-1920, 1080, 0), SIMD3(1920, 1080, 0), SIMD3(-1920, -1080, 0), SIMD3(1920, -1080, 0),
        ])
        XCTAssertEqual(quad.vertices.map(\.texcoord), [SIMD2(0, 0), SIMD2(1, 0), SIMD2(0, 1), SIMD2(1, 1)])
        XCTAssertEqual(WPEParityLayerQuad.indices, [0, 2, 1, 1, 2, 3])
    }

    func testMeshSizeIsTruncated() {
        let quad = WPEParityLayerQuad.layer(size: SIMD2(101.9, 50.5))
        XCTAssertEqual(quad.vertices[3].position, SIMD3(50.5, -25, 0))
    }

    func testUVMaxAndUnflippedEffectQuad() {
        let scaled = WPEParityLayerQuad(size: SIMD2(100, 50), uvMax: SIMD2(0.5, 0.25))
        XCTAssertEqual(scaled.vertices[3].texcoord, SIMD2(0.5, 0.25))
        let effect = WPEParityLayerQuad.effectPass
        XCTAssertEqual(effect.vertices.map(\.position), [SIMD3(-1, 1, 0), SIMD3(1, 1, 0), SIMD3(-1, -1, 0),
                                                         SIMD3(1, -1, 0)])
        // Main+0x118 bit0 is set on Windows, so the 2×2 quad keeps v = 0 on its y = +1 edge.
        XCTAssertEqual(effect.vertices.map(\.texcoord), [SIMD2(0, 0), SIMD2(1, 0), SIMD2(0, 1), SIMD2(1, 1)])
    }
}
