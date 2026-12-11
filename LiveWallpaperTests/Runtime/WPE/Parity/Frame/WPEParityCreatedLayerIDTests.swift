#if !LITE_BUILD && DEBUG
import Foundation
@testable import LiveWallpaper
import LiveWallpaperProWPE
import Testing

struct WPEParityCreatedLayerIDTests {
    @Test func createdImageKeepsOnlyANonzeroNumericID() throws {
        let scene: [String: Any] = ["camera": ["eye": "0 0 1", "center": "0 0 0", "up": "0 1 0"],
                                    "general": ["orthogonalprojection": ["width": 32, "height": 32]],
                                    "objects": [[String: Any]]()]
        let document = try WPESceneDocumentParser.parse(data: JSONSerialization.data(withJSONObject: scene), userValues: [:])
        let model = Data("{}".utf8)
        let assets = WPEParityProgramAssets(sources: [
            .lookup(URL(fileURLWithPath: NSTemporaryDirectory())) { $0 == "models/created.json" ? model : nil },
        ])
        let plan = try WPEParityFramePlan(document: document, assets: assets, settings: .init(bloom: false),
                                          width: 32, height: 32)
        let create = WPEParityModelDataLayerAdmission.create(plan: plan) { _, _ in false }
        var state = WPEParitySceneState(document: document, hdr: false)
        func created(id: Any) throws -> String? {
            let config = try JSONSerialization.data(withJSONObject: ["image": "models/created.json", "id": id])
            let json = try #require(String(bytes: config, encoding: .utf8))
            return create(json, &state)?.id
        }

        #expect(try created(id: 5) == "5")
        #expect(try created(id: true) == "1", "a boolean id must take the counter")
        #expect(try created(id: 0) == "2", "a zero id must take the counter")
    }
}
#endif
