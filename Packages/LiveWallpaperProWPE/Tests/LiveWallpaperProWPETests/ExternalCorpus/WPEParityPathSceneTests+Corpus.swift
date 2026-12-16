import Foundation
@testable import LiveWallpaperProWPE
import simd
import Testing

private func close(_ lhs: SIMD3<Float>, _ rhs: SIMD3<Float>, _ tolerance: Float = 1e-3) -> Bool {
    simd_length(lhs - rhs) <= tolerance
}

extension WPEParityPathSceneTests {
    @Test
    func layerPathSceneSamplesItsAuthoredEnds() throws {
        let url = try CorpusFixtures.url("WPE_ASSETS_DIR")
            .appendingPathComponent("scenes/particleelementpreviews/layerpath/scene.json")
        let document = try WPESceneDocumentParser.parse(data: Data(contentsOf: url))
        let object = try #require(document.pathObjects.first { $0.id == "26" })
        let path = object.path
        #expect(path.points.count == 4 && !path.closed && path.quality == 1)
        #expect(close(path.sample(at: 0, wrap: true).position, SIMD3(-105.070503, 105.902138, 0)))
        #expect(close(path.sample(at: 1, wrap: true).position, SIMD3(105.543854, -95.700928, 0)))
        #expect(close(path.resolvedPoints[1].incoming, -path.points[1].outgoing))
        #expect(path.length > simd_distance(path.points[0].position, path.points[1].position))
        #expect(path.samples.count > 4)
    }
}
