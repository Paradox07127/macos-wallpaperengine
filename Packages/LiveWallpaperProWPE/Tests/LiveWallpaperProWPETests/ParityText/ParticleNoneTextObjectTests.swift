import Foundation
@testable import LiveWallpaperProWPE
import Testing

@Suite("A \"particle\" field only marks a particle object when it names a system")
struct ParticleNoneTextObjectTests {
    private func document(objects: [[String: Any]]) throws -> WPESceneDocument {
        let json: [String: Any] = [
            "camera": ["center": "0 0 0"],
            "general": ["orthogonalprojection": ["width": 1920, "height": 1080]],
            "objects": objects,
        ]
        return try WPESceneDocumentParser.parse(data: JSONSerialization.data(withJSONObject: json))
    }

    @Test("A text object with particle \"None\" parses as text and not as a particle")
    func textWithParticleNoneIsText() throws {
        let scene = try document(objects: [["id": 1, "name": "Clock", "text": "12:00", "particle": "None"]])
        #expect(scene.particleObjects.isEmpty)
        #expect(scene.textObjects.count == 1)
        #expect(WPEParityTextObject.textObjects(in: scene).count == 1)
    }

    @Test("A particle path still parses as a particle")
    func particlePathIsParticle() throws {
        let scene = try document(objects: [["id": 1, "particle": "particles/x.json"]])
        #expect(scene.particleObjects.count == 1)
    }

    @Test("An empty particle string is not a particle")
    func emptyParticleIsNotParticle() throws {
        let scene = try document(objects: [["id": 1, "text": "Hi", "particle": ""]])
        #expect(scene.particleObjects.isEmpty)
        #expect(scene.textObjects.count == 1)
        #expect(WPEParityTextObject.textObjects(in: scene).count == 1)
    }
}
