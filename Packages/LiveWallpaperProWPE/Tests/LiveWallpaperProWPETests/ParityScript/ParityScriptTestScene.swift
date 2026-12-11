import Foundation
import LiveWallpaperCore
@testable import LiveWallpaperProWPE

struct ParityScriptTestScene {
    let document: WPESceneDocument
    var state: WPEParitySceneState
    let engine: WPEParityScriptEngine

    static func fixedAssets(files: [String: Any] = [:]) throws -> WPEParityProgramAssets {
        // Fixed shipped helper, SHA256 708e6636167f0456eebf3ba05274d7b7763d17dfbd44c2711dc3d6d98f0cb294.
        // Kept outside the test target's source directory; these guards need no installed Steam assets.
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Fixtures/ParityScript/baseclasses.js")
        let baseClasses = try Data(contentsOf: fixture)
        let resources = try files.mapValues { try JSONSerialization.data(withJSONObject: $0) }
        return WPEParityProgramAssets(sources: [.engine(.lookup(fixture.deletingLastPathComponent()) { path in
            path == "scripts/jsclasses/baseclasses.js" ? baseClasses : resources[path]
        })])
    }

    init(_ objects: [[String: Any]],
         constants: [WPEParityMaterialPassKey: [String: [Double]]] = [:],
         angleConstants: Set<WPEParityScriptEngine.ConstantKey> = [],
         general: [String: Any] = [:],
         assets: WPEParityProgramAssets? = nil,
         resolveEffectResources: Bool = false,
         configure: (inout WPEParityScriptEngine.Configuration) -> Void = { _ in }) throws {
        var generalJSON: [String: Any] = ["orthogonalprojection": ["width": 1920, "height": 1080]]
        generalJSON.merge(general) { _, new in new }
        let json: [String: Any] = ["camera": ["center": "0 0 -1", "eye": "0 0 0", "up": "0 1 0"], "general": generalJSON,
                                   "objects": objects]
        let document = try WPESceneDocumentParser.parse(
            data: JSONSerialization.data(withJSONObject: json), userValues: [:]
        )
        let state = WPEParitySceneState(document: document, hdr: false, constants: constants)
        var configuration = try WPEParityScriptEngine.Configuration(
            assets: assets ?? Self.fixedAssets(),
            canvasSize: SIMD2(1920, 1080), screenResolution: SIMD2(1920, 1080), angleConstants: angleConstants
        )
        if resolveEffectResources {
            configuration.resolvedEffectRecords = WPEParityProgramScene(
                document: document, assets: configuration.assets, settings: .init()
            ).resolvedEffectRecords
        }
        configure(&configuration)
        engine = try WPEParityScriptEngine(document: document, state: state, configuration: configuration)
        self.document = document
        self.state = state
    }
}
