import Foundation
import LiveWallpaperCore
import Testing
@testable import LiveWallpaper

@MainActor
@Suite("Scene preset registration")
struct ScenePresetLibraryRegistrationTests {
    private func manager(function: String = #function) throws -> (manager: SettingsManager, directory: URL) {
        let defaults = try TestScratch.defaultsSuite(prefix: "preset-reg", function: function).defaults
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("preset-reg-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return (SettingsManager(directory: ConfigurationDirectory(root: root), defaults: defaults), root)
    }

    private func workshopPreset(
        name: String,
        values: [String: WallpaperEngineProjectPropertyValue]
    ) -> ScenePreset {
        .workshop(
            workshopID: "3471679253",
            name: name,
            baseWorkshopID: "3470764447",
            values: values
        )
    }

    @Test("A re-download refreshes values but keeps the name the user gave it")
    func redownloadPreservesLocalRename() async throws {
        let (sut, root) = try manager()
        await sut.registerScenePreset(workshopPreset(name: "Steam Title", values: ["a": .number(1)]))
        sut.renameScenePreset(id: "3471679253", to: "My Night Look")

        // Same id, Steam's title back, different values — exactly a re-download.
        await sut.registerScenePreset(workshopPreset(name: "Steam Title", values: ["a": .number(2)]))

        let stored = try #require(sut.loadGlobalSettings().scenePresets["3471679253"])
        #expect(stored.name == "My Night Look")
        // Control: the refresh must still land, or this "fix" would just be
        // pinning presets to whatever was downloaded first.
        #expect(stored.values == ["a": .number(2)])
        await TestScratch.discard(root, flushing: sut)
    }
}
