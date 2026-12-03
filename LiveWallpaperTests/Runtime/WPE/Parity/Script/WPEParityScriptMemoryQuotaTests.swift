#if !LITE_BUILD && DEBUG
import Foundation
@testable import LiveWallpaper
import LiveWallpaperProWPE
import Metal
import XCTest

/// A Workshop scene's script must not be able to grow the app's memory without bound.
final class WPEParityScriptMemoryQuotaTests: XCTestCase {
    func testLocalStorageRejectsWritesPastTheSceneQuota() {
        let storage = WPEParitySceneScript.Storage().provider
        let value = String(repeating: "x", count: 10000)
        for index in 0 ..< 10 {
            storage.set("k\(index)", value, .global)
        }

        storage.set("k10", value, .screen)

        XCTAssertNil(storage.get("k10", .screen), "a write past 100 KB was stored")
        for index in 0 ..< 10 {
            XCTAssertEqual(storage.get("k\(index)", .global), value)
        }
        storage.set("k1", value + String(repeating: "y", count: 3000), .global)
        XCTAssertEqual(storage.get("k1", .global), value, "an overwrite past the quota replaced the value")

        XCTAssertTrue(storage.delete("k0", .global))
        storage.set("k10", value, .screen)
        XCTAssertEqual(storage.get("k10", .screen), value)
        storage.set("k1", "short", .global)
        XCTAssertEqual(storage.get("k1", .global), "short")
    }

    func testModelDataBufferBudgetRejectsDeclaredBytesPast256MiB() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let scene: [String: Any] = ["camera": ["eye": "0 0 1", "center": "0 0 0", "up": "0 1 0"],
                                    "general": ["orthogonalprojection": ["width": 32, "height": 32]],
                                    "objects": [[String: Any]]()]
        let document = try WPESceneDocumentParser.parse(data: JSONSerialization.data(withJSONObject: scene), userValues: [:])
        let plan = try WPEParityFramePlan(document: document, assets: WPEParityProgramAssets(sources: []),
                                          settings: .init(bloom: false), width: 32, height: 32)
        let provider = WPEParityModelDataLayerAdmission.provider(plan: plan, device: device) { _, _ in nil }
        let budget = 268_435_456

        XCTAssertTrue(budget <= provider.maximumBufferBytes, "256 MiB of model data was rejected")
        XCTAssertFalse(budget + 1 <= provider.maximumBufferBytes, "model data past 256 MiB was admitted")
    }
}
#endif
