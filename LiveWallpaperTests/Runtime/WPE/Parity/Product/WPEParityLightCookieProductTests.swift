#if !LITE_BUILD && DEBUG
import CoreGraphics
import Foundation
@testable import LiveWallpaper
import LiveWallpaperProWPE
import Metal
import QuartzCore
import XCTest

extension WPEParitySceneDriverTests {
    func testCookieOnlySpotLightsTheFloorThroughItsCookie() async throws {
        let white = try await renderCookieProbes(cookie: "util/white", castsShadow: false)
        XCTAssertGreaterThan(white.open, 64, "a white cookie must keep the floor lit \(white)")
        XCTAssertLessThanOrEqual(abs(white.inside - white.open), 2, "a cookie alone must not cast a shadow \(white)")
        let black = try await renderCookieProbes(cookie: "util/black", castsShadow: false)
        XCTAssertLessThanOrEqual(max(black.inside, black.open), 2, "a black cookie must block the light \(black)")
    }

    func testCookieAndShadowSpotKeepsTheShadowUnderTheCookie() async throws {
        let white = try await renderCookieProbes(cookie: "util/white", castsShadow: true)
        XCTAssertGreaterThan(white.open, 64, "a white cookie must keep the floor lit \(white)")
        XCTAssertLessThan(Double(white.inside), Double(white.open) * 0.75, "the blocker's shadow is gone \(white)")
        let black = try await renderCookieProbes(cookie: "util/black", castsShadow: true)
        XCTAssertLessThanOrEqual(max(black.inside, black.open), 2, "a black cookie must block the light \(black)")
    }

    func testAHiddenLaterCookieSpotDoesNotReplaceTheVisibleSpotsCookie() async throws {
        let hidden: [String: Any] = [
            "id": 4, "light": "lspot", "origin": "8 32 30", "angles": "0 0.695 0", "color": "1 1 1", "intensity": 6,
            "radius": 200, "innercone": 30, "outercone": 45, "usecookie": true, "cookie": "util/black", "visible": false,
        ]
        let probes = try await renderCookieProbes(cookie: "util/white", castsShadow: false, extraObjects: [hidden])
        XCTAssertGreaterThan(probes.open, 64, "the hidden spot's black cookie must not mask the visible spot \(probes)")
    }

    func testAnUnresolvableCookieProjectsTheDefaultFlashlight() async throws {
        let probes = try await renderCookieProbes(cookie: "util/no_such_cookie", castsShadow: false)
        let flashlight = try XCTUnwrap(probes.flashlight, "the default flashlight cookie was never loaded")
        XCTAssertFalse(probes.bound.isEmpty)
        XCTAssertTrue(probes.bound.allSatisfy { $0 === flashlight }, "a missing cookie must fall back to cookie/flashlight1")
    }

    func testAScriptEnabledCookieWithoutAnAuthoredOneBindsTheErrorTexture() async throws {
        let script: [String: Any] = ["value": 6,
                                     "script": "export function update(v) { thisObject.usecookie = true; return v; }"]
        let probes = try await renderCookieProbes(cookie: nil, castsShadow: false, intensity: script)
        let error = try XCTUnwrap(probes.error, "the error texture was never loaded")
        XCTAssertFalse(probes.bound.isEmpty)
        XCTAssertTrue(probes.bound.allSatisfy { $0 === error }, "a cookie no load resolved must bind the error texture")
    }

    func testAnUndecodableCookieProjectsTheDefaultFlashlight() async throws {
        let probes = try await renderCookieProbes(cookie: "util/corrupt", castsShadow: false,
                                                  files: ["materials/util/corrupt.tex": Data("TEXV0005 truncated".utf8)])
        let flashlight = try XCTUnwrap(probes.flashlight, "the default flashlight cookie was never loaded")
        XCTAssertFalse(probes.bound.isEmpty)
        XCTAssertTrue(probes.bound.allSatisfy { $0 === flashlight }, "an undecodable cookie must fall back to cookie/flashlight1")
    }

    func testALivePropertyReplacesAConditionalCookieOnTheLitDraws() async throws {
        let tex = try XCTUnwrap(Data(base64Encoded: "VEVYVjAwMDUAVEVYSTAwMDEAAAAAAAMAAAACAAAAAgAAAAIAAAACAAAAAAAAAFRFWEIwMDA0AAEAAAD/////AQAAAEcAAAAoIwAAAgAAAHsiY29uZGl0aW9uIjoiZW5hYmxlZCJ9AAEAAAACAAAAAgAAAAAAAAAQAAAAEAAAAP8AAP//AAD//wAA//8AAP8BAAAAAQAAABMAAAAoIwAAAAAAAAAAAAACAAAAAgAAAP////8QAAAAAP8A/wD/AP8A/wD/AP8A/w=="))
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice(), "required product GPU")
        let (original, compiler) = try shadowInputs()
        _ = try writeShadowScene()
        let assets = WPEParityProgramAssets(sources: [.lookup(scratch) { $0 == "materials/conditional-cookie.tex" ? tex : nil }]
            + original.sources)
        let scene: [String: Any] = [
            "camera": ["eye": "0 0 0", "center": "0 0 -1", "up": "0 1 0"],
            "general": ["orthogonalprojection": ["width": 64, "height": 64],
                        "ambientcolor": "0 0 0", "skylightcolor": "0 0 0", "clearenabled": true,
                        "clearcolor": "0 0 0", "camerashake": false, "cameraparallax": false],
            "objects": [
                ["id": 1, "name": "floor", "image": "models/floor.mdl", "origin": "32 32 0"],
                ["id": 3, "light": "lspot", "origin": "8 32 30", "angles": "0 0.695 0", "color": "1 1 1",
                 "intensity": 6, "radius": 200, "innercone": 30, "outercone": 45, "usecookie": true,
                 "cookie": "conditional-cookie"],
            ],
        ]
        let sceneJSON = try JSONSerialization.data(withJSONObject: scene)
        let driver = try WPEParitySceneDriver(device: device)
        defer { driver.cleanup() }
        try await driver.load(document: WPESceneDocumentParser.parse(data: sceneJSON, userValues: [:]), assets: assets,
                              settings: .init(bloom: false), drawableSize: CGSize(width: 64, height: 64),
                              pixelFormat: .rgba8Unorm, compiler: compiler,
                              diskCache: WPEParityShaderDiskCache(cachesURL: scratch),
                              scriptHost: .init(userPropertiesJSON: #"{"enabled":{"type":"bool","value":true}}"#))
        XCTAssertNil(driver.loadDiagnostics)
        let layer = RecordingLayer()
        layer.device = device
        layer.pixelFormat = .rgba8Unorm
        layer.drawableSize = CGSize(width: 64, height: 64)
        layer.framebufferOnly = false
        func cookies() throws -> Set<ObjectIdentifier> {
            let renderer = try XCTUnwrap(driver.renderer)
            XCTAssertTrue(renderer.skipped.isEmpty, "\(renderer.skipped)")
            return Set(renderer.lastFrameDraws.compactMap { $0.draw.textures["g_TextureLightCookie"] }.map(ObjectIdentifier.init))
        }
        try await present(driver, layer: layer, label: "conditional cookie enabled")
        let initial = try cookies()
        XCTAssertEqual(initial.count, 1)
        let patch = WPEScenePropertyPatch(bindingsByProperty: driver.userPropertyBindings,
                                          oldValues: ["enabled": .bool(true)], newValues: ["enabled": .bool(false)])
        let updated = try WPESceneDocumentParser.parse(data: sceneJSON, userValues: ["enabled": .bool(false)])
        XCTAssertTrue(driver.canApplyUserPropertiesLive(patch))
        XCTAssertTrue(driver.prepareUserProperties(patch, document: updated))
        XCTAssertTrue(driver.commitUserProperties(patch))
        try await present(driver, layer: layer, label: "conditional cookie disabled")
        let replaced = try cookies()
        XCTAssertEqual(replaced.count, 1)
        XCTAssertTrue(replaced.isDisjoint(with: initial), "the lit draw kept sampling the replaced cookie")
    }

    private func renderCookieProbes(cookie: String?, castsShadow: Bool, intensity: Any = 6,
                                    extraObjects: [[String: Any]] = [], files: [String: Data] = [:]) async throws
        -> (inside: Int, open: Int, bound: [MTLTexture], flashlight: MTLTexture?, error: MTLTexture?) {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice(), "required product GPU")
        let (original, compiler) = try shadowInputs()
        let assets = WPEParityProgramAssets(sources: [.lookup(scratch) { files[$0] }] + original.sources)
        _ = try writeShadowScene()
        let scene: [String: Any] = [
            "camera": ["eye": "0 0 0", "center": "0 0 -1", "up": "0 1 0"],
            "general": ["orthogonalprojection": ["width": 64, "height": 64],
                        "ambientcolor": "0 0 0", "skylightcolor": "0 0 0", "clearenabled": true,
                        "clearcolor": "0 0 0", "camerashake": false, "cameraparallax": false],
            "objects": [
                ["id": 1, "name": "floor", "image": "models/floor.mdl", "origin": "32 32 0"],
                ["id": 2, "name": "blocker", "image": "models/blocker.mdl", "origin": "32 36 10", "castshadow": 1],
                ["id": 3, "light": "lspot", "origin": "8 32 30", "angles": "0 0.695 0", "color": "1 1 1",
                 "intensity": intensity, "radius": 200, "innercone": 30, "outercone": 45, "castshadow": castsShadow,
                 "usecookie": cookie != nil, "cookie": cookie ?? ""],
            ] + extraObjects,
        ]
        let document = try WPESceneDocumentParser.parse(data: JSONSerialization.data(withJSONObject: scene), userValues: [:])
        let defaults = UserDefaults.appScoped()
        let key = WPEMetalFXSpatialUpscaler.renderScaleDefaultsKey
        let saved = defaults.object(forKey: key)
        defaults.set(1.0, forKey: key)
        defer {
            if let saved {
                defaults.set(saved, forKey: key)
            } else {
                defaults.removeObject(forKey: key)
            }
        }
        let driver = try WPEParitySceneDriver(device: device)
        defer { driver.cleanup() }
        try await driver.load(document: document, assets: assets, settings: .init(bloom: false, shadowQuality: 2),
                              drawableSize: CGSize(width: 64, height: 64), pixelFormat: .rgba8Unorm,
                              compiler: compiler, diskCache: WPEParityShaderDiskCache(cachesURL: scratch))
        XCTAssertNil(driver.loadDiagnostics)
        let layer = RecordingLayer()
        layer.device = device
        layer.pixelFormat = .rgba8Unorm
        layer.colorspace = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        layer.framebufferOnly = false
        layer.drawableSize = CGSize(width: 64, height: 64)
        for frame in 1 ... 2 {
            try await present(driver, layer: layer, label: "cookie \(cookie ?? "-") frame \(frame)")
        }
        let renderer = try XCTUnwrap(driver.renderer)
        XCTAssertTrue(renderer.skipped.isEmpty, "\(renderer.skipped)")
        let pixels = try readBack(XCTUnwrap(layer.lastTexture), device: device)
        func red(_ x: Double, _ y: Double) -> Int {
            Int(pixels[(Int(64 - y) * 64 + Int(x)) * 4])
        }
        return (inside: red(44.25, 40.25), open: red(44.25, 23.75),
                bound: renderer.lastFrameDraws.compactMap { $0.draw.textures["g_TextureLightCookie"] },
                flashlight: renderer.planner.assetImages["cookie/flashlight1"]?.texture,
                error: renderer.planner.assetImages["error"]?.texture)
    }
}
#endif
