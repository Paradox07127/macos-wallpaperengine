import Foundation
@testable import LiveWallpaperProWPE
import simd
import Testing

struct ParityLightCookieTests {
    private static func lights(_ objects: String, quality: Int32)
        throws -> (lights: WPEParityUniformLights, transforms: WPEParityLayerTransformSet) {
        let document = try ParityCameraFixture.document(json: """
        {"camera":{"eye":"0 0 0","center":"0 0 -1","up":"0 1 0"},
         "general":{"orthogonalprojection":{"width":64,"height":64}},"objects":[\(objects)]}
        """)
        let transforms = WPEParityLayerTransformSet(document: document, renderTargetSize: SIMD2(64, 64))
        let lights = WPEParityUniformLights(
            document: document, transforms: transforms, state: WPEParitySceneState(document: document, hdr: false),
            shadowQuality: quality,
            view: .init(viewProjection: simd_float4x4(diagonal: SIMD4(0.001, 0.001, 0, 1)), depthRange: nil,
                        viewport: SIMD2(64, 64))
        )
        return (lights, transforms)
    }

    private static func spotViewProjection(_ transforms: WPEParityLayerTransformSet, id: String = "1") -> simd_float4x4 {
        let spot = WPEParityShadowLayout.spotProjection(world: transforms.world(id), radius: 200, outerCone: 30,
                                                        orthographic: true)
        return spot.projection * spot.view
    }

    @Test(arguments: [Int32(0), 2])
    func cookieOnlySpotTakesAProjectedSlotWithoutAShadow(quality: Int32) throws {
        let (lights, transforms) = try Self.lights("""
        {"id":1,"light":"lspot","origin":"0 0 100","outercone":30,"radius":200,"usecookie":true}
        """, quality: quality)
        #expect(lights.clusterExtra.map(\.y) == [6])
        #expect(lights.clusterExtra.map(\.x) == [1])
        #expect(lights.clusterExtra.map(\.z) == [0])
        #expect(lights.clusterDirection.map(\.w) == [0])
        #expect(lights.clusterProjection == [Self.spotViewProjection(transforms)])
        #expect(lights.shadowCasters.isEmpty)
        #expect(lights.counts.z == 1)
    }

    @Test func cookieAndShadowSpotSetsBothProjectedFlagsAndKeepsItsCaster() throws {
        let (lights, transforms) = try Self.lights("""
        {"id":1,"light":"lspot","origin":"0 0 100","outercone":30,"radius":200,"usecookie":true,"castshadow":true}
        """, quality: 2)
        #expect(lights.clusterExtra.map(\.y) == [7])
        #expect(lights.clusterExtra.map(\.x) == [1])
        #expect(lights.clusterDirection.map(\.w) == [0])
        #expect(lights.shadowCasters.map(\.slot) == [0])
        let shadows = WPEParityShadowLayout(casters: lights.shadowCasters, transforms: transforms, state: nil,
                                            quality: 2, eye: .zero, forward: SIMD3(0, 0, -1), orthographic: true)
        var applied = lights
        applied.apply(shadows)
        #expect(applied.clusterProjection == [Self.spotViewProjection(transforms)])
        #expect(shadows.entries.map(\.viewProjection) == [Self.spotViewProjection(transforms)])
    }

    @Test func aCookieSpotPastTheSixteenthSlotKeepsItsCone() throws {
        let objects = (1 ... 17).map {
            #"{"id":\#($0),"light":"lspot","origin":"0 0 100","outercone":30,"innercone":20,"radius":200,"usecookie":true}"#
        }.joined(separator: ",")
        let (lights, _) = try Self.lights(objects, quality: 0)
        #expect(lights.clusterExtra.map(\.y) == Array(repeating: 6, count: 16) + [0])
        #expect(lights.clusterExtra.map(\.z) == (0 ..< 16).map(Float.init) + [0])
        #expect(lights.clusterProjection.count == 16)
        let cosine = cos(Float(30) * 0.017453292), scale = 1 / max(cos(Float(20) * 0.017453292) - cosine, 0.001)
        #expect(lights.clusterDirection[16].w == scale)
        #expect(lights.clusterExtra[16].x == -cosine * scale)
        #expect(lights.counts.z == 16)
    }

    @Test func aPointLightIgnoresItsCookie() throws {
        let (lights, _) = try Self.lights("""
        {"id":1,"light":"lpoint","origin":"0 0 100","radius":200,"usecookie":true}
        """, quality: 0)
        #expect(lights.clusterExtra.map(\.y) == [0])
        #expect(lights.clusterProjection.isEmpty)
        #expect(lights.counts.z == 0)
    }

    @Test func theLightReadsUseCookieAndItsTextureName() throws {
        func light(_ keys: String) throws -> WPESceneLightObject {
            try #require(ParityCameraFixture.document(json: """
            {"camera":{"eye":"0 0 0","center":"0 0 -1","up":"0 1 0"},"general":{},
             "objects":[{"id":1,"light":"lspot"\(keys)}]}
            """).lightObjects.first)
        }
        let plain = try light("")
        #expect(!plain.useCookie && plain.cookie == nil && plain.cookieTexture == nil)
        let named = try light(#","usecookie":true,"cookie":"cookie/flashlight3""#)
        #expect(named.useCookie && named.cookieTexture == "cookie/flashlight3")
        #expect(try light(#","usecookie":true,"cookie":"""#).cookieTexture == "cookie/flashlight1")
        #expect(try light(#","usecookie":true"#).cookieTexture == "cookie/flashlight1")
        #expect(try light(#","cookie":"cookie/flashlight3""#).cookieTexture == nil)
    }
}

struct ParityVolumetricCookieTests {
    private static func scene() throws -> WPEParitySceneDescription {
        let document = try ParityCameraFixture.document(json: """
        {"camera":{"eye":"0 0 0","center":"0 0 -1","up":"0 1 0"},"general":{},"objects":[
         {"id":1,"light":"lspot","castvolumetrics":true,"usecookie":true,"cookie":"cookie/flashlight2"},
         {"id":2,"light":"lpoint","castvolumetrics":true,"usecookie":true},
         {"id":3,"light":"lspot","castvolumetrics":true},
         {"id":4,"light":"lspot","castvolumetrics":true,"castshadow":true,"usecookie":true}]}
        """)
        return WPEParityProgramScene(document: document,
                                     assets: WPEParityProgramAssets(sceneDirectory: URL(fileURLWithPath: "/nonexistent"),
                                                                    assetRoots: []),
                                     settings: WPEParityProgramSettings(shadowQuality: 2, volumetricsQuality: 2)).scene
    }

    @Test func cookieLightsDrawABoxWithTheCookieCombo() throws {
        let lights = try Self.scene().volumetricLights
        #expect(lights.map(\.shape) == [.box, .sphere, .cone, .box])
        #expect(lights.map(\.cookie) == ["cookie/flashlight2", "cookie/flashlight1", nil, "cookie/flashlight1"])
        #expect(lights[0].combos == ["QUALITY": 2, "COOKIE": 1])
        #expect(lights[1].combos == ["QUALITY": 2, "POINTLIGHT": 1, "LIGHTS_SHADOW_MAPPING_QUALITY": 2, "COOKIE": 1])
        #expect(lights[2].combos == ["QUALITY": 2])
        #expect(lights[3].combos == ["QUALITY": 2, "COOKIE": 1, "SHADOW": 1])
    }

    @Test func theFrontAndFullscreenDrawsBindTheCookieInSlotTwo() throws {
        let frame = try WPEParitySceneFrameBuilder.build(Self.scene())
        for pass in ["volumetrics/1/front", "volumetrics/1/fullscreen"] {
            let draw = try #require(frame.draws[WPEPassIdentity(pass)])
            #expect(draw.source?.textures[2] == "cookie/flashlight2", "\(pass)")
        }
        #expect(frame.draws["volumetrics/1/front"]?.geometry == .lightVolume(.box, back: false))
        #expect(frame.draws["volumetrics/1/back"]?.geometry == .lightVolume(.box, back: true))
        #expect(frame.draws["volumetrics/3/front"]?.source?.textures[2] == nil)
        _ = try WPERenderGraphCompiler.compile(resources: frame.resources, operations: frame.operations)
    }

    @Test func theCookieBoxHasNoFarPlaneInItsInsideTest() {
        let spot = WPEParityShadowLayout.spotProjection(world: matrix_identity_float4x4, radius: 10, outerCone: 30,
                                                        orthographic: false)
        func inside(_ x: Float) -> Bool {
            WPEParityVolumetrics.cameraInside(.box, eye: SIMD3(x, 0, 0), forward: SIMD3(1, 0, 0), origin: .zero,
                                              axis: SIMD4(1, 0, 0, 0), radius: 10,
                                              lightViewProjection: spot.projection * spot.view)
        }
        #expect(inside(9.95))
        #expect(inside(12))
        #expect(inside(1000))
        #expect(!inside(-0.08))
    }
}
