#if !LITE_BUILD && DEBUG
import Foundation
@testable import LiveWallpaper
import LiveWallpaperProWPE
import Metal
import XCTest

/// A Workshop scene's script must not be able to grow the app's memory without bound.
final class WPEParityScriptMemoryQuotaTests: XCTestCase {
    func testLocalStorageRejectsWritesPastTheLocationQuota() {
        let storage = WPEParitySceneScript.Storage().provider
        let value = String(repeating: "x", count: 10000)
        for index in 0 ..< 10 {
            XCTAssertTrue(storage.set("k\(index)", value, .global))
        }

        XCTAssertFalse(storage.set("k10", "x", .global), "a write past the quota reported success")
        XCTAssertNil(storage.get("k10", .global), "a write past 100000 value bytes was stored")
        XCTAssertFalse(storage.set("k1", value + "y", .global))
        XCTAssertEqual(storage.get("k1", .global), value, "an overwrite past the quota replaced the value")
        XCTAssertTrue(storage.set("k10", value, .screen))
        XCTAssertEqual(storage.get("k10", .screen), value, "one location was charged for the other")

        XCTAssertTrue(storage.delete("k0", .global))
        XCTAssertTrue(storage.set("k10", value, .global))
        XCTAssertEqual(storage.get("k10", .global), value)

        XCTAssertFalse(storage.set(String(repeating: "k", count: 100_001), "", .screen))
        XCTAssertNil(storage.get(String(repeating: "k", count: 100_001), .screen), "keys past the bound were stored")
    }

    func testDeletingThroughAnotherSpellingOfAKeyDoesNotRefundExtraKeyBytes() {
        let storage = WPEParitySceneScript.Storage().provider
        for _ in 0 ..< 1000 {
            XCTAssertTrue(storage.set("\u{E9}", "", .global))
            XCTAssertTrue(storage.delete("e\u{301}", .global))
        }

        XCTAssertFalse(storage.set(String(repeating: "k", count: 100_001), "", .global),
                       "deleting a composed key by its decomposed spelling pushed the key budget below zero")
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
