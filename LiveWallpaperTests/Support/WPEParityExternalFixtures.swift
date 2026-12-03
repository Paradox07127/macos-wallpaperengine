#if !LITE_BUILD && DEBUG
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
        guard FileManager.default.isReadableFile(atPath: engine.appending(path: "materials/util").path) else {
            throw CocoaError(.fileReadNoSuchFile, userInfo: [NSURLErrorKey: engine])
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
