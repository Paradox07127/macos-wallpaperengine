import Foundation
@testable import LiveWallpaper
import LiveWallpaperProWPE
import Testing

struct WPEScenePreflightTests {
    @Test("Image-only scene with built-in shaders classifies as native playable")
    func imageOnlyScenePlaysNatively() {
        let project = Self.makeProject(requiresWindowsPlugin: false)
        let document = Self.makeDocument(imageObjects: [Self.makeImageObject()])

        let result = WPEScenePreflight.classify(
            document: document,
            project: project,
            scenePackageEntries: ["scene.json", "materials/sky.json"]
        )

        #expect(result.tier == .nativePlayable)
        #expect(result.featureFlags.isEmpty)
    }

    @Test("Windows plugin always unsupported")
    func windowsPluginUnsupported() {
        let project = Self.makeProject(requiresWindowsPlugin: true)
        let document = Self.makeDocument(imageObjects: [Self.makeImageObject()])

        let result = WPEScenePreflight.classify(
            document: document,
            project: project,
            scenePackageEntries: ["bin/plugin.dll", "scene.json"]
        )

        #expect(result.tier == .unsupported)
        #expect(result.featureFlags.contains(.windowsPlugin))
    }

    private static func makeProject(requiresWindowsPlugin: Bool = false) -> WallpaperEngineProject {
        WallpaperEngineProject(
            workshopID: "100000001",
            title: "Test Scene",
            entryFile: "scene.json",
            type: .scene,
            previewFileName: nil,
            propertyCount: 0,
            dependencyWorkshopIDs: [],
            requiresWindowsPlugin: requiresWindowsPlugin
        )
    }

    private static func makeDocument(
        imageObjects: [WPESceneImageObject] = [],
        particleObjects: [WPESceneParticleObject] = []
    ) -> WPESceneDocument {
        WPESceneDocument(
            camera: .defaultCamera,
            general: .defaultGeneral,
            imageObjects: imageObjects,
            particleObjects: particleObjects
        )
    }

    private static func makeImageObject(
        effects: [WPESceneImageEffect] = [],
        animationLayers: [WPESceneAnimationLayer] = []
    ) -> WPESceneImageObject {
        WPESceneImageObject(
            id: "1",
            name: "bg",
            imageRelativePath: "materials/bg.json",
            materialRelativePath: nil,
            origin: SIMD3<Double>(0, 0, 0),
            scale: SIMD3<Double>(1, 1, 1),
            angles: SIMD3<Double>(0, 0, 0),
            visible: true,
            alpha: 1,
            color: SIMD3<Double>(1, 1, 1),
            brightness: 1,
            blendMode: .normal,
            alignment: .center,
            size: nil,
            effects: effects,
            animationLayers: animationLayers,
            parallaxDepth: SIMD2<Double>(0, 0)
        )
    }
}
