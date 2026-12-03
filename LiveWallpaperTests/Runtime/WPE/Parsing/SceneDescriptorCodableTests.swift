import Foundation
import LiveWallpaperCore
import LiveWallpaperProWPE
import Testing
@testable import LiveWallpaper

@Suite("SceneDescriptor / WallpaperContent.scene persistence")
struct SceneDescriptorCodableTests {
    // MARK: - SceneDescriptor

    @Test("SceneDescriptor round-trips through JSON")
    func sceneDescriptorRoundTrips() throws {
        let descriptor = SceneDescriptor(
            workshopID: "3351072238",
            cacheRelativePath: "wpe-cache/3351072238",
            entryFile: "scene.json",
            capabilityTier: .imageOnly
        )

        let data = try JSONEncoder().encode(descriptor)
        let decoded = try JSONDecoder().decode(SceneDescriptor.self, from: data)

        #expect(decoded == descriptor)
    }

    // MARK: - WallpaperContent.scene

    @Test("WallpaperContent.scene round-trips through ScreenConfiguration")
    func wallpaperContentSceneRoundTrips() throws {
        let descriptor = SceneDescriptor(
            workshopID: "rt",
            cacheRelativePath: "wpe-cache/rt",
            entryFile: "scene.json",
            capabilityTier: .imageOnly
        )
        let config = ScreenConfiguration(
            screenID: 42,
            wallpaper: .scene(descriptor)
        )

        let data = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(ScreenConfiguration.self, from: data)

        #expect(decoded.activeWallpaper == .scene(descriptor))
        #expect(decoded.wallpaperType == .scene)
    }
}
