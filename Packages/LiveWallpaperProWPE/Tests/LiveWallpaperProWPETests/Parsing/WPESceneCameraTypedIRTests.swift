import Foundation
import LiveWallpaperCore
import Testing
@testable import LiveWallpaperProWPE

@Suite("WPE camera typed lossless IR")
struct WPESceneCameraTypedIRTests {
    @Test("Distinguishes missing, null, and unexpected camera metadata")
    func distinguishesPresenceAndUnexpectedShapes() throws {
        let nullDocument = try parse([
            "camera": ["center": "0 0 0", "paths": NSNull()],
            "general": ["orthogonalprojection": ["width": 1, "height": 1]],
            "objects": [[
                "id": 1,
                "camera": NSNull(),
                "path": NSNull(),
                "queuemode": 7,
                "origin": false,
                "angles": NSNull(),
                "fov": "bad",
            ] as [String: Any]],
        ])
        #expect(nullDocument.authoredCamera.paths == .null)
        let malformed = try #require(nullDocument.authoredCameraObjects.first)
        #expect(malformed.camera == .null)
        #expect(malformed.path == .null)
        #expect(malformed.queueMode == .unparsed(.number(7)))
        #expect(malformed.origin == .unparsed(.bool(false)))
        #expect(malformed.angles == .null)
        #expect(malformed.fov == .unparsed(.string("bad")))
        #expect(malformed.zoom == nil)

        let missingDocument = try parse([
            "camera": ["center": "0 0 0"],
            "general": ["orthogonalprojection": ["width": 1, "height": 1]],
            "objects": [["id": 1, "camera": "default"]],
        ])
        #expect(missingDocument.authoredCamera.paths == nil)
        let missing = try #require(missingDocument.authoredCameraObjects.first)
        #expect(missing.path == nil)
        #expect(missing.queueMode == nil)
        #expect(missing.origin == nil)
        #expect(missing.angles == nil)
        #expect(missing.fov == nil)
        #expect(missing.zoom == nil)
    }

    @Test("Mixed root path arrays remain raw instead of being partially accepted")
    func mixedPathArrayIsUnparsed() throws {
        let document = try parse([
            "camera": ["center": "0 0 0", "paths": ["scripts/a.json", 7]],
            "general": ["orthogonalprojection": ["width": 1, "height": 1]],
        ])

        #expect(document.authoredCamera.paths == .unparsed(.array([
            .string("scripts/a.json"),
            .number(7),
        ])))
    }

    private func parse(_ payload: [String: Any]) throws -> WPESceneDocument {
        try WPESceneDocumentParser.parse(
            data: JSONSerialization.data(withJSONObject: payload),
            userValues: [:]
        )
    }
}
