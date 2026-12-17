import Foundation
@testable import LiveWallpaperProWPE
import Testing

@Suite("WPESceneDocumentParser spatial sound fields")
struct WPESceneSoundSpatialParsingTests {
    private static let json = #"""
    {
        "camera": {"center":"0 0 0"},
        "general": {"orthogonalprojection":{"width":100,"height":100}},
        "objects": [
            {"id": 7, "type": "sound", "sound": ["a.wav"], "origin": "10 20 30",
             "spatialization": true, "attenuation": 2.5, "mindistance": 40},
            {"id": 8, "type": "sound", "sound": ["b.wav"], "spatialization": {"user": "s", "value": true}},
            {"id": 9, "type": "sound", "sound": ["c.wav"]}
        ]
    }
    """#

    private func sounds() throws -> [String: WPESceneSoundObject] {
        let document = try WPESceneDocumentParser.parse(data: Data(Self.json.utf8))
        return Dictionary(document.soundObjects.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
    }

    @Test("Authored spatialization, attenuation, mindistance and origin reach the sound object")
    func authoredFields() throws {
        let sound = try #require(try sounds()["7"])
        #expect(sound.spatial)
        #expect(sound.attenuation == 2.5)
        #expect(sound.minDistance == 40)
        #expect(sound.localOrigin == SIMD3(10, 20, 30))
    }

    @Test("A bound spatialization reads its value; absent fields take the native defaults")
    func defaults() throws {
        let sounds = try sounds()
        #expect(sounds["8"]?.spatial == true)
        let plain = try #require(sounds["9"])
        #expect(!plain.spatial)
        #expect(plain.attenuation == 1)
        #expect(plain.minDistance == 1)
        #expect(plain.localOrigin == .zero)
    }

    @Test("Scene state seeds a sound object's origin from its authored origin")
    func stateOrigin() throws {
        let document = try WPESceneDocumentParser.parse(data: Data(Self.json.utf8))
        let state = WPEParitySceneState(document: document, hdr: false)
        #expect(state.value(.origin, of: "7") == SIMD4(10, 20, 30, 0))
    }

    @Test("A sound joins the layer transforms with its parent, scale and attachment")
    func soundWorldFollowsLayerHierarchy() throws {
        let json = #"""
        {
            "camera": {"center":"0 0 0"},
            "general": {"orthogonalprojection":{"width":100,"height":100}},
            "objects": [
                {"id": 1, "name": "group", "origin": "100 0 0", "scale": "2 2 2"},
                {"id": 2, "type": "sound", "sound": ["a.wav"], "parent": 1, "origin": "10 20 30",
                 "attachment": "hand", "spatialization": true}
            ]
        }
        """#
        let document = try WPESceneDocumentParser.parse(data: Data(json.utf8))
        let layers = WPEParityLayerTransformSet(document: document, renderTargetSize: SIMD2(100, 100))
        #expect(layers.layers["2"]?.parentID == "1")
        #expect(layers.layers["2"]?.attachment == "hand")
        let world = layers.world("2").columns.3
        #expect(SIMD3(world.x, world.y, world.z) == SIMD3(120, 40, 60))
    }

    @Test("A sound named by its name or its first path has a layer transform under the same id")
    func soundIDMatchesItsTransformHost() throws {
        let json = #"""
        {
            "camera": {"center":"0 0 0"},
            "general": {"orthogonalprojection":{"width":100,"height":100}},
            "objects": [
                {"id": "", "name": "music", "type": "sound", "sound": ["a.wav"], "origin": "10 20 30"},
                {"type": "sound", "sound": ["b.wav"], "origin": "1 2 3"}
            ]
        }
        """#
        let document = try WPESceneDocumentParser.parse(data: Data(json.utf8))
        let layers = WPEParityLayerTransformSet(document: document, renderTargetSize: SIMD2(100, 100))
        let worlds = document.soundObjects.map { sound in
            layers.layers[sound.id].map { _ in SIMD3(layers.world(sound.id).columns.3.x, layers.world(sound.id).columns.3.y,
                                                     layers.world(sound.id).columns.3.z) }
        }
        #expect(document.soundObjects.map(\.id) == ["music", "b.wav"])
        #expect(worlds == [SIMD3(10, 20, 30), SIMD3(1, 2, 3)])
    }
}
