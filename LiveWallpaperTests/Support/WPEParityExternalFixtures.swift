#if !LITE_BUILD && DEBUG
import CryptoKit
import Foundation
@testable import LiveWallpaper
import LiveWallpaperProWPE
import XCTest

enum WPEParityExternalFixtures {
    static var isEnabled: Bool {
        ProcessInfo.processInfo.environment["LIVEWALLPAPER_EXTERNAL_FIXTURES"] == "1"
    }

    static func requireOptIn() throws {
        try XCTSkipUnless(isEnabled,
                          "Enable LIVEWALLPAPER_EXTERNAL_FIXTURES to run the external fixture cases")
    }

    static func directory(_ key: String) throws -> URL {
        try requireOptIn()
        return try XCTUnwrap(TestScratch.externalFixtureURL(pathKey: key), "Supply an absolute path for \(key)")
    }

    static func compiler(at directory: URL) throws -> WPEParityHelperShaderCompiler {
        do {
            return try WPEParityHelperShaderCompiler.local(workDirectory: directory)
        } catch let skip as XCTSkip {
            throw TestScratch.requiredInputError(skip, failure: NSError(
                domain: "WPEParityExternalFixtures", code: 1,
                userInfo: [NSLocalizedDescriptionKey: "The external run requires the shader toolchain: \(skip)"]
            ))
        }
    }

    static func engineAssets() throws -> URL {
        let engine = try directory("WPE_ASSETS_DIR")
        for (path, expected) in [
            ("shaders/genericimage2.vert", "353fa89ab1a186d714610b636409935c885e9f6dc4bee395404c6cd39f287fb3"),
            ("shaders/genericparticle.geom", "6df52ef81c49fc28b891579ae80774343594373a9a0c9f45384a323b2e8af0b9"),
            ("materials/util/white.tex", "ac8a6c0726bf5744e816300278cf42bbe660ea885088e77bbbfb136725a26bdd"),
        ] where try SHA256.hash(data: Data(contentsOf: engine.appending(path: path)))
            .map({ String(format: "%02x", $0) }).joined() != expected {
            throw NSError(domain: "WPEParityExternalFixtures.EngineAssets", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "WPE_ASSETS_DIR is not a Wallpaper Engine 2.9.50 assets root: \(path) differs",
            ])
        }
        return engine
    }

    static func workshop(_ id: String) throws -> (folder: URL, assets: WPEParityProgramAssets) {
        let folder = try directory("WPE_WORKSHOP_ROOT").appending(path: id, directoryHint: .isDirectory)
        let engine = try engineAssets()
        let provider = try WPEPackageSceneAssetProvider(packageURL: folder.appending(path: "scene.pkg"))
        let scene = WPEParitySceneAssets.make(provider: provider, projectRoot: folder, dependencyMounts: [], engineAssetsRootURL: nil)
        return (folder, WPEParityProgramAssets(sources: scene.sources + [.engine(.directory(engine))]))
    }
}
#endif
