#if !LITE_BUILD && DEBUG
import AppKit
import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import LiveWallpaperProWPE
import Metal
import os
import QuartzCore
import simd
import XCTest

/// Captures, hibernate, static-scene pacing, activity and QA diagnostics of a parity scene on the render actor.
final class WPEParityProductRuntimeTests: XCTestCase {
    /// Under the poster's downsample limit, so the poster keeps every backbuffer pixel.
    private static let size = CGSize(width: 1280, height: 720)
    private static let sceneID = "3815666789"

    private var scratch: URL!
    private var actors: [WPEDisplayRenderActor] = []

    override func setUp() {
        super.setUp()
        scratch = FileManager.default.temporaryDirectory.appending(path: "parity-runtime-\(UUID().uuidString)",
                                                                   directoryHint: .isDirectory)
    }

    override func tearDown() async throws {
        for actor in actors {
            await actor.teardownRenderer()
            await actor.shutdown()
        }
        try? FileManager.default.removeItem(at: scratch)
        try await super.tearDown()
    }

    func testCapturesReturnThePresentedFrame() async throws {
        let harness = try await makeHarness()
        for _ in 1 ... 2 {
            try await renderFrame(harness)
        }
        let drawable = try XCTUnwrap(harness.layer.lastTexture)
        let capture = await harness.actor.captureDisplayedFrame()
        let displayed = try XCTUnwrap(capture)
        XCTAssertEqual([displayed.texture.width, displayed.texture.height], [drawable.width, drawable.height])
        XCTAssertEqual(displayed.pixelFormat, drawable.pixelFormat)
        let drawablePixels = try readBack(drawable)
        XCTAssertEqual(try readBack(displayed.texture), drawablePixels, "the capture replays the presented pass")
        let first = Array(drawablePixels.prefix(4))
        XCTAssertTrue(stride(from: 0, to: drawablePixels.count, by: 4).contains {
            Array(drawablePixels[$0 ..< $0 + 4]) != first
        }, "the drawable is one flat colour \(first)")

        let poster = await harness.actor.captureLivePoster()
        let backbuffer = try await harness.actor.run { actor in
            try XCTUnwrap(actor.parityDriverForTesting?.renderer?.backbuffer).snapshotSource
        }
        let reference = try XCTUnwrap(WPEMetalTextureSnapshotter.shared.snapshot(from: backbuffer.texture))
        XCTAssertEqual([backbuffer.texture.width, backbuffer.texture.height], [1280, 720])
        XCTAssertEqual(try pixels(XCTUnwrap(poster)), try pixels(reference), "the poster is the backbuffer")

        await harness.actor.applyPerformanceProfile(.suspended)
        let suspendedPoster = await harness.actor.captureLivePoster()
        XCTAssertNil(suspendedPoster, "a suspended scene gives no poster")
    }

    func testHibernateReleasesTheSceneAndWakeRendersAgain() async throws {
        let harness = try await makeHarness()
        let device = harness.device
        for _ in 1 ... 2 {
            try await renderFrame(harness)
        }
        XCTAssertEqual(harness.activity.latest?.producesFrames, true)
        let loaded = device.currentAllocatedSize
        let hibernated = await harness.actor.hibernate()
        XCTAssertTrue(hibernated)
        try await settle(harness)
        let released = device.currentAllocatedSize
        print("parity hibernate: GPU allocated \(loaded) -> \(released) bytes")
        XCTAssertLessThan(released, loaded)
        XCTAssertEqual(harness.activity.latest?.producesFrames, false)
        XCTAssertEqual(harness.surface.lastIsPaused, true)
        let state = await harness.actor.rendererStateSnapshot()
        XCTAssertEqual(state?.isLoaded, false)
        let capture = await harness.actor.captureDisplayedFrame()
        XCTAssertNil(capture)
        let again = await harness.actor.hibernate()
        XCTAssertFalse(again, "nothing loaded to release")

        try await harness.actor.reload()
        try await renderFrame(harness)
        let wokenState = await harness.actor.rendererStateSnapshot()
        let woken = try XCTUnwrap(wokenState)
        XCTAssertTrue(woken.isLoaded)
        XCTAssertTrue(woken.hasPresentedFrame)
        let cache = try XCTUnwrap(woken.parity?.shaderCache)
        XCTAssertEqual(cache.compilations, cache.compilationFailures, "the wake recompiled a program the disk had")
        XCTAssertGreaterThan(cache.diskHits, 0)
        XCTAssertEqual(harness.activity.latest?.producesFrames, true)
        print("parity wake: GPU allocated \(device.currentAllocatedSize) bytes")
    }

    func testStaticSceneParksTheLinkAfterItsFirstFrame() async throws {
        let harness = try await makeHarness { Self.edit(&$0) { $0["effects"] = [] } }
        XCTAssertEqual(harness.surface.lastIsPaused, false, "the first frame runs the link")
        try await renderFrame(harness)
        XCTAssertEqual(harness.surface.lastIsPaused, true, "parked after the first frame")
        XCTAssertEqual(harness.surface.lastEnableSetNeedsDisplay, true)
        XCTAssertEqual(harness.activity.latest, WPESceneRuntimeActivity(producesFrames: false, audible: false))
        let state = await harness.actor.rendererStateSnapshot()
        XCTAssertEqual(state?.parity?.isStatic, true)

        // A resume draws one frame, then parks again.
        await harness.actor.applyPerformanceProfile(.suspended)
        await harness.actor.applyPerformanceProfile(.quality)
        XCTAssertEqual(harness.surface.lastIsPaused, false)
        try await renderFrame(harness)
        XCTAssertEqual(harness.surface.lastIsPaused, true)

        let alpha: [String: Any] = ["value": 1, "animation": [
            "c0": [["frame": 0, "value": 1], ["frame": 30, "value": 0]],
            "options": ["fps": 30, "length": 30, "mode": "loop"],
        ]]
        let animated = try await makeHarness {
            Self.edit(&$0) { object in
                object["effects"] = []
                object["alpha"] = alpha
            }
        }
        try await renderFrame(animated)
        try await renderFrame(animated)
        XCTAssertEqual(animated.surface.lastIsPaused, false, "an animated alpha keeps the link running")
        XCTAssertEqual(animated.activity.latest?.producesFrames, true)
    }

    func testParkedStaticSceneWakesOnlyForAScriptLanguageChange() async throws {
        let harness = try await makeHarness { Self.edit(&$0) { $0["effects"] = [] } }
        try await renderFrame(harness)
        XCTAssertEqual(harness.surface.lastIsPaused, true)
        var marker = 30
        // Config commands apply in order, so the marker's frame rate landing means the defaults change applied too.
        func applyQueuedConfig() async throws {
            marker += 1
            harness.actor.submitConfig(.frameRateCeiling(marker))
            let deadline = Date().addingTimeInterval(5)
            while harness.surface.lastFramesPerSecond != marker, Date() < deadline {
                try await Task.sleep(for: .milliseconds(1))
            }
            XCTAssertEqual(harness.surface.lastFramesPerSecond, marker)
        }

        let unrelated = try TestScratch.defaultsSuite(prefix: "parity-runtime")
        unrelated.defaults.set(true, forKey: "unrelatedPreference")
        defer { unrelated.discard() }
        try await applyQueuedConfig()
        XCTAssertEqual(harness.surface.lastIsPaused, true, "a defaults write that changes no scene input woke the link")

        let defaults = UserDefaults.appScoped()
        let current = AppLanguagePreference.current(in: defaults).wallpaperEngineLanguageCode()
        let other: AppLanguagePreference = current == "ja-jp" ? .english : .japanese
        defaults.set(other.rawValue, forKey: AppLanguagePreference.storageKey)
        defer { defaults.removeObject(forKey: AppLanguagePreference.storageKey) }
        try await applyQueuedConfig()
        XCTAssertEqual(harness.surface.lastIsPaused, false, "a new script language did not wake the parked link")
        try await renderFrame(harness)
        XCTAssertEqual(harness.surface.lastIsPaused, true)
    }

    /// The parity sound runtime counts random play intervals down by frame time.
    func testStaticSceneWithSoundKeepsTheLinkRunning() async throws {
        let sound: [String: Any] = [
            "id": 900, "name": "sound", "sound": ["sounds/Melodysheep - Ether.flac"], "playbackmode": "random",
            "mintime": 1.0, "maxtime": 2.0, "volume": 1.0, "startsilent": false,
        ]
        let harness = try await makeHarness(withSound: true) { json in
            Self.edit(&json) { $0["effects"] = [] }
            json["objects"] = (json["objects"] as? [[String: Any]] ?? []) + [sound]
        }
        try await renderFrame(harness)
        try await renderFrame(harness)
        XCTAssertEqual(harness.surface.lastIsPaused, false, "a sound layer keeps the link running")
    }

    func testScriptPlayStartsAStartSilentSound() async throws {
        let sound: [String: Any] = [
            "id": 901, "name": "sfx", "sound": ["sounds/Melodysheep - Ether.flac"], "playbackmode": "loop",
            "startsilent": true,
            "volume": ["value": 1, "script": "export function init(value){ thisLayer.play(); return value; }"],
        ]
        let harness = try await makeHarness(withSound: true) { json in
            json["objects"] = (json["objects"] as? [[String: Any]] ?? []) + [sound]
        }
        try await renderFrame(harness)
        let enabled = await harness.actor.run { actor in
            actor.parityDriverForTesting?.soundRuntime?.debugTrackSnapshots().first { $0.id == "901" }?.isEnabled
        }
        XCTAssertEqual(enabled, true, "init's thisLayer.play() never reached the sound runtime")
    }

    func testScriptPlayUsesTheMinAndMaxTimeTheScriptJustWrote() async throws {
        let script = "export function init(value){ thisLayer.mintime=4; thisLayer.maxtime=4; thisLayer.play(); return value; }"
        let sound: [String: Any] = [
            "id": 902, "name": "sfx", "sound": ["sounds/Melodysheep - Ether.flac"], "playbackmode": "random",
            "startsilent": true, "mintime": 1.0, "maxtime": 1.0, "volume": ["value": 1, "script": script],
        ]
        let harness = try await makeHarness(withSound: true) { json in
            json["objects"] = (json["objects"] as? [[String: Any]] ?? []) + [sound]
        }
        let delay = await harness.actor.run { actor -> Double? in
            let runtime = actor.parityDriverForTesting?.soundRuntime
            runtime?.debugCompleteHeadSegment(forSoundID: "902")
            return runtime?.debugTrackSnapshots().first { $0.id == "902" }?.pendingDelay
        }
        XCTAssertEqual(delay, 4, "play() scheduled its wait from the bounds before the script's writes")
    }

    func testScriptPlayStartsASpatialSoundWhereTheScriptJustMovedIt() async throws {
        let script = """
        let n = 0;
        export function update(value) {
          n++;
          if (n === 3) { thisLayer.origin = new Vec3(900, 100, 0); thisLayer.play(); }
          return value;
        }
        """
        let sound: [String: Any] = [
            "id": 903, "name": "sfx", "sound": ["sounds/Melodysheep - Ether.flac"], "playbackmode": "loop",
            "startsilent": true, "spatialization": true, "origin": "100 100 0",
            "volume": ["value": 1, "script": script],
        ]
        let harness = try await makeHarness(withSound: true, muted: false) { json in
            json["objects"] = (json["objects"] as? [[String: Any]] ?? []) + [sound]
        }
        func track() async -> WPESoundRuntimeDebugTrackSnapshot? {
            await harness.actor.run { actor in
                actor.parityDriverForTesting?.soundRuntime?.debugTrackSnapshots().first { $0.id == "903" }
            }
        }
        try await renderFrame(harness)
        try await renderFrame(harness)
        let idle = await track()
        let before = try XCTUnwrap(idle?.spatialPosition)
        XCTAssertNil(idle?.startedPosition)
        try await renderFrame(harness)
        let after = await track()
        let moved = try XCTUnwrap(after?.spatialPosition)
        let started = try XCTUnwrap(after?.startedPosition, "the script's play() never started the stream")
        XCTAssertGreaterThan(simd_length(before - moved), 0.01)
        XCTAssertLessThan(simd_length(started - moved), 1e-4,
                          "the stream started at the previous frame's position \(before), not the moved one \(moved)")
    }

    func testCameraFollowsAScriptResizeOfTheAutomaticCanvasLayer() async throws {
        let script = "export function update(value){ thisLayer.size = new Vec2(1280, 720); return value; }"
        let harness = try await makeHarness { json in
            json["general"] = (json["general"] as? [String: Any] ?? [:]).merging(
                ["orthogonalprojection": ["width": 3840, "height": 2160, "auto": true]]
            ) { $1 }
            Self.edit(&json) { $0["alpha"] = ["value": 1, "script": script] }
        }
        for _ in 1 ... 3 {
            try await renderFrame(harness)
        }
        let size = await harness.actor.run { $0.parityDriverForTesting?.renderer?.instance.camera.size }
        XCTAssertEqual(size, SIMD2(1280, 720), "the projection kept the canvas size from load")
    }

    func testAutomaticCanvasLayerReturnsToTheCanvasCentreAfterAScriptMove() async throws {
        let script = """
        export function update(value){
          thisLayer.origin = new Vec3(10, 20, 30); thisLayer.size = new Vec2(1280, 720); return value;
        }
        """
        let harness = try await makeHarness { json in
            json["general"] = (json["general"] as? [String: Any] ?? [:]).merging(
                ["orthogonalprojection": ["width": 3840, "height": 2160, "auto": true]]
            ) { $1 }
            Self.edit(&json) { $0["alpha"] = ["value": 1, "script": script] }
        }
        for _ in 1 ... 3 {
            try await renderFrame(harness)
        }
        let origins = await harness.actor.run { actor -> (layer: SIMD3<Float>?, state: SIMD3<Float>?) in
            let renderer = actor.parityDriverForTesting?.renderer
            return (renderer?.layers.layers["17"]?.origin, renderer?.instance.state.object("17")?.origin)
        }
        XCTAssertEqual(origins.layer, SIMD3(640, 360, 0), "the drawn layer kept the script's origin")
        XCTAssertEqual(origins.state, SIMD3(640, 360, 0), "scripts read back their own origin, not the centred one")
    }

    func testAutomaticCanvasSizesTheCameraBeforeTheFirstFrame() async throws {
        let harness = try await makeHarness { json in
            json["general"] = (json["general"] as? [String: Any] ?? [:]).merging(
                ["orthogonalprojection": ["width": 3840, "height": 2160, "auto": true]]
            ) { $1 }
            Self.edit(&json) { $0["size"] = "640 480" }
        }
        let sizes = await harness.actor.run { actor -> (camera: SIMD2<Float>?, canvas: SIMD2<Float>?) in
            let renderer = actor.parityDriverForTesting?.renderer
            return (renderer?.instance.camera.size, renderer?.automaticCanvas?.size)
        }
        let canvas = try XCTUnwrap(sizes.canvas)
        XCTAssertNotEqual(canvas, SIMD2(640, 480), "the autosize layer kept its authored size")
        XCTAssertEqual(sizes.camera, canvas, "scripts start from the authored size of the automatic canvas layer")
    }

    func testFrameUsesTheAutomaticCanvasSizeItsScriptWrote() async throws {
        let script = "export function update(value){ thisLayer.size = new Vec2(1280, 720); return value; }"
        let harness = try await makeHarness { json in
            json["general"] = (json["general"] as? [String: Any] ?? [:]).merging(
                ["orthogonalprojection": ["width": 3840, "height": 2160, "auto": true]]
            ) { $1 }
            Self.edit(&json) { $0["alpha"] = ["value": 1, "script": script] }
        }
        for frame in 1 ... 3 {
            try await renderFrame(harness)
            let sizes = await harness.actor.run { actor -> (camera: SIMD2<Float>?, canvas: SIMD2<Float>?) in
                let renderer = actor.parityDriverForTesting?.renderer
                return (renderer?.instance.camera.size, renderer?.automaticCanvas?.size)
            }
            XCTAssertEqual(sizes.camera, sizes.canvas, "frame \(frame) drew the new layer size through the old projection")
            if frame == 3 {
                XCTAssertEqual(sizes.canvas, SIMD2(1280, 720))
            }
        }
    }

    func testWindSamplesTheAutomaticCanvasWidth() async throws {
        let harness = try await makeHarness { json in
            json["general"] = (json["general"] as? [String: Any] ?? [:]).merging(
                ["orthogonalprojection": ["width": 3840, "height": 2160, "auto": true], "windenabled": true]
            ) { $1 }
        }
        try await renderFrame(harness)
        let widths = await harness.actor.run { actor -> (wind: Float?, canvas: Float?) in
            let renderer = actor.parityDriverForTesting?.renderer
            return (renderer?.sceneForces.orthogonalWidth, renderer?.automaticCanvas?.size.x)
        }
        let canvas = try XCTUnwrap(widths.canvas)
        XCTAssertGreaterThan(canvas, 0)
        XCTAssertEqual(widths.wind, canvas, "wind divides its sample position by a zero canvas width")
    }

    func testRendererStateCarriesParityDiagnostics() async throws {
        let harness = try await makeHarness()
        for _ in 1 ... 2 {
            try await renderFrame(harness)
        }
        let state = await harness.actor.rendererStateSnapshot()
        let snapshot = try XCTUnwrap(state)
        let parity = try XCTUnwrap(snapshot.parity)
        print("parity diagnostics: \(parity)")
        XCTAssertEqual(parity.loadGeneration, snapshot.currentLoadGeneration)
        XCTAssertGreaterThan(parity.drawCount, 0)
        XCTAssertGreaterThan(parity.encodedDrawCount, 0)
        XCTAssertGreaterThanOrEqual(parity.skippedDraws.values.reduce(0, +), snapshot.shaderErrorCount)
        XCTAssertGreaterThan(try XCTUnwrap(parity.encodeFrameCPUMeanMilliseconds), 0)
        XCTAssertGreaterThan(parity.arenaBytes, 0)
        XCTAssertGreaterThan(parity.dedicatedTextureBytes, 0)
        XCTAssertFalse(parity.isStatic, "the waterripple and foliagesway effects read g_Time")
        XCTAssertEqual(Set(parity.qaFields.keys), [
            "loadGeneration", "drawCount", "encodedDrawCount", "skippedDraws", "encodeFrameCPUMeanMs", "arenaBytes",
            "heapBytes", "dedicatedTextureBytes", "static", "shaderCache",
        ])
        let cache = try XCTUnwrap(parity.shaderCache)
        XCTAssertGreaterThan(cache.requests, 0)
        XCTAssertEqual(cache.requests, cache.memoryHits + cache.joinedRequests + cache.diskHits + cache.compilations)
        let diagnostics = SceneRendererDiagnostics(loadDiagnostics: nil,
                                                   shaderErrors: .init(count: 0, entries: []),
                                                   gpuErrors: .init(count: 0, last: nil), parity: snapshot.parity)
        XCTAssertEqual(diagnostics.parity, parity)
    }

    // MARK: Harness

    private struct Harness {
        let actor: WPEDisplayRenderActor
        let device: MTLDevice
        let layer: RecordingLayer
        let surface: PacingRecorder
        let activity: ActivityRecorder
    }

    private func makeHarness(withSound: Bool = false, muted: Bool = true,
                             edit: ((inout [String: Any]) -> Void)? = nil) async throws -> Harness {
        guard let root = TestScratch.externalFixtureURL(pathKey: "WPE_HLSL_CAPTURE_DIR") else {
            throw XCTSkip("Set LIVEWALLPAPER_EXTERNAL_FIXTURES=1 and WPE_HLSL_CAPTURE_DIR=<hlsl-capture directory>")
        }
        // An unsigned Debug test host cannot supply the shipping helper's inherited sandbox.
        // Xcode forwards TEST_RUNNER_WPE_* as WPE_*; explicit test inputs must select all three together.
        let environment = ProcessInfo.processInfo.environment
        let keys = ["WPE_SHADERC", "WPE_DXCOMPILER", "WPE_METALIRCONVERTER"]
        let compiler: WPEParityHelperShaderCompiler
        let compilerOrigin: String
        if keys.contains(where: { environment[$0] != nil }) {
            let urls = try keys.map { key in
                let path = try XCTUnwrap(environment[key].flatMap { $0.isEmpty ? nil : $0 },
                                         "Supply all three nonempty test toolchain paths: \(keys.joined(separator: ", "))")
                return URL(fileURLWithPath: path)
            }
            compiler = try WPEParityHelperShaderCompiler(helper: urls[0], dxcompiler: urls[1], metalIRConverter: urls[2],
                                                         workDirectory: scratch.appending(path: "shaderc"))
            compilerOrigin = "test-environment"
        } else {
            switch WPEParityShaderToolchain.makeCompiler() {
            case let .success(found): compiler = found
            case let .failure(reason): throw reason
            }
            compilerOrigin = "product-default"
        }
        print("parity runtime compilerOrigin=\(compilerOrigin) compilerIdentity=\(compiler.compilerIdentity)")
        let wpeAssets = try WPEParityExternalFixtures.engineAssets()
        let relativePath = "wpe-cache/\(UUID().uuidString)"
        let sceneDirectory = scratch.appending(path: relativePath, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: sceneDirectory.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: root.appending(path: "scene-sources/\(Self.sceneID)"), to: sceneDirectory)
        if withSound {
            try FileManager.default.createDirectory(at: sceneDirectory.appending(path: "sounds"),
                                                    withIntermediateDirectories: true)
            try FileManager.default.copyItem(
                at: root.appending(path: "scene-sources/3509243656/sounds/Melodysheep - Ether.flac"),
                to: sceneDirectory.appending(path: "sounds/Melodysheep - Ether.flac")
            )
        }
        if let edit {
            let file = sceneDirectory.appending(path: "scene.json")
            var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
            edit(&json)
            try JSONSerialization.data(withJSONObject: json).write(to: file)
        }

        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let layer = RecordingLayer()
        layer.device = device
        layer.pixelFormat = .rgba8Unorm_srgb
        layer.drawableSize = Self.size
        layer.framebufferOnly = false
        let surface = PacingRecorder()
        let activity = ActivityRecorder()
        let inputs = WPEParitySceneInputs(
            descriptor: SceneDescriptor(workshopID: Self.sceneID, cacheRelativePath: relativePath,
                                        entryFile: "scene.json", capabilityTier: .degraded),
            entryResolver: SceneResourceResolver(cacheRootURL: sceneDirectory),
            projectRoot: sceneDirectory,
            assets: WPEParityProgramAssets(sceneDirectory: sceneDirectory, assetRoots: [wpeAssets]),
            settings: WPEParityProgramSettings(),
            compiler: compiler,
            device: device,
            presentLayer: WPEPresentLayer(layer: layer),
            mailbox: WPEPointerMailbox(),
            surfaceControl: surface,
            drawableSize: Self.size,
            pixelFormat: layer.pixelFormat,
            soundResolver: withSound
                ? WPEMultiRootResourceResolver(primaryRootURL: sceneDirectory, dependencyMounts: []) : nil,
            onRuntimeActivityChange: { activity.record($0) }
        )
        let actor = WPEDisplayRenderActor()
        actors.append(actor)
        try await actor.adoptParity(inputs)
        await actor.setAudioMuted(muted)
        try await actor.load()
        return Harness(actor: actor, device: device, layer: layer, surface: surface, activity: activity)
    }

    /// One display-link frame, waited for until its present completed.
    private func renderFrame(_ harness: Harness) async throws {
        await harness.actor.renderFrame()
        try await settle(harness)
    }

    private func settle(_ harness: Harness) async throws {
        let deadline = Date().addingTimeInterval(5)
        var inFlight = await harness.actor.run { $0.parityDriverForTesting?.inFlightCount ?? 0 }
        while inFlight > 0, Date() < deadline {
            try await Task.sleep(for: .milliseconds(1))
            inFlight = await harness.actor.run { $0.parityDriverForTesting?.inFlightCount ?? 0 }
        }
        XCTAssertEqual(inFlight, 0)
    }

    private static func edit(_ json: inout [String: Any], _ body: (inout [String: Any]) -> Void) {
        var objects = json["objects"] as? [[String: Any]] ?? []
        for index in objects.indices where objects[index]["id"] as? Int == 17 {
            body(&objects[index])
        }
        json["objects"] = objects
    }

    private func readBack(_ texture: MTLTexture) throws -> [UInt8] {
        let bytesPerRow = texture.width * 4
        let length = bytesPerRow * texture.height
        let device = texture.device
        let buffer = try XCTUnwrap(device.makeBuffer(length: length, options: .storageModeShared))
        let commandBuffer = try XCTUnwrap(device.makeCommandQueue()?.makeCommandBuffer())
        let blit = try XCTUnwrap(commandBuffer.makeBlitCommandEncoder())
        blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                  sourceSize: MTLSize(width: texture.width, height: texture.height, depth: 1), to: buffer,
                  destinationOffset: 0, destinationBytesPerRow: bytesPerRow, destinationBytesPerImage: length)
        blit.endEncoding()
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        XCTAssertNil(commandBuffer.error)
        return Array(UnsafeRawBufferPointer(start: buffer.contents(), count: length))
    }

    private func pixels(_ image: NSImage) throws -> [UInt8] {
        let cgImage = try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let data = try XCTUnwrap(cgImage.dataProvider?.data as Data?)
        return Array(data)
    }
}

private extension MTLTexture {
    var snapshotSource: WPEMetalTextureSnapshotter.SnapshotSource {
        WPEMetalTextureSnapshotter.SnapshotSource(texture: self)
    }
}

/// Keeps the texture of the last drawable handed out, so the test can read what the present wrote.
private final class RecordingLayer: CAMetalLayer {
    private(set) var lastTexture: MTLTexture?

    override func nextDrawable() -> (any CAMetalDrawable)? {
        let drawable = super.nextDrawable()
        lastTexture = drawable?.texture
        return drawable
    }
}

/// Records the pacing the render actor last asked for.
private final class PacingRecorder: WPESurfaceControl {
    private struct Pacing {
        var isPaused: Bool?
        var enableSetNeedsDisplay: Bool?
        var framesPerSecond: Int?
    }

    private let last = OSAllocatedUnfairLock(initialState: Pacing())

    var lastIsPaused: Bool? {
        last.withLock(\.isPaused)
    }

    var lastEnableSetNeedsDisplay: Bool? {
        last.withLock(\.enableSetNeedsDisplay)
    }

    var lastFramesPerSecond: Int? {
        last.withLock(\.framesPerSecond)
    }

    func applyPacing(_ update: WPERenderPacingUpdate) {
        last.withLock { state in
            state.isPaused = update.isPaused ?? state.isPaused
            state.enableSetNeedsDisplay = update.enableSetNeedsDisplay ?? state.enableSetNeedsDisplay
            state.framesPerSecond = update.preferredFramesPerSecond ?? state.framesPerSecond
        }
    }

    func setClickCaptureEnabled(_: Bool) {}
}

private final class ActivityRecorder: Sendable {
    private let activity = OSAllocatedUnfairLock<WPESceneRuntimeActivity?>(initialState: nil)

    var latest: WPESceneRuntimeActivity? {
        activity.withLock { $0 }
    }

    func record(_ activity: WPESceneRuntimeActivity) {
        self.activity.withLock { $0 = activity }
    }
}
#endif
