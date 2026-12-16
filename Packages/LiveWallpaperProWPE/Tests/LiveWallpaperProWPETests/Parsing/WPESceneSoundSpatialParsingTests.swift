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
}
