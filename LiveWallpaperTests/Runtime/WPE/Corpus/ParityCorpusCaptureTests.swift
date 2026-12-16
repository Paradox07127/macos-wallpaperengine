#if !LITE_BUILD && DEBUG
import AppKit
import CryptoKit
import Foundation
import ImageIO
@testable import LiveWallpaper
import LiveWallpaperCore
import LiveWallpaperProWPE
import Metal
import XCTest

/// Renders local workshop scenes on the parity renderer through `WPEParitySceneDriver` with frozen inputs and writes,
/// per scene, the last presented frame as `<id>.png` and its draws as the `wpe.trace.v1` trace `<id>.json` that the
/// wpe-oracle skill compares with a Windows RenderDoc capture; `captureGPU` adds that frame as `<id>.gputrace`.
final class ParityCorpusCaptureTests: XCTestCase {
    private struct Config: Decodable {
        /// Echoed as the trace's `capture.jobId`, so a runner can tell its own output from a stale one.
        let jobID: String?
        let captureGPU: Bool
        let corpusRoot: String
        let engineAssetsRoot: String?
        let scenes: [String]?
        let resolution: [Int]
        let frames: Int
        let frameStepSeconds: Double
        /// time/daytime/pointerX/pointerY/epoch; a missing field takes 0, 0.5, 0.5, 0.5, the load's wall clock.
        let replayFrame: [String: Double]
        let propertyOverridesByScene: [String: [String: WallpaperEngineProjectPropertyValue]]
        let seed: UInt32
        /// WPE's shadow quality 0–4; nil = the product default.
        let shadowQuality: Int32?
        /// Capture controls are local to this test, never mutations of the running app's defaults/bundle.
        let renderScale: Double
        let compilerPaths: CompilerPaths?

        struct CompilerPaths: Decodable {
            let helper: String
            let dxcompiler: String
            let metalIRConverter: String
        }

        private enum CodingKeys: String, CodingKey {
            case jobID = "jobId"
            case captureGPU, corpusRoot, engineAssetsRoot, scenes, resolution, frames, frameStepSeconds, replayFrame
            case propertyOverridesByScene, seed, shadowQuality, renderScale, compilerPaths
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            jobID = try container.decodeIfPresent(String.self, forKey: .jobID)
            captureGPU = try container.decodeIfPresent(Bool.self, forKey: .captureGPU) ?? false
            corpusRoot = try container.decode(String.self, forKey: .corpusRoot)
            engineAssetsRoot = try container.decodeIfPresent(String.self, forKey: .engineAssetsRoot)
            scenes = try container.decodeIfPresent([String].self, forKey: .scenes)
            resolution = try container.decodeIfPresent([Int].self, forKey: .resolution) ?? [1920, 1080]
            frames = try container.decodeIfPresent(Int.self, forKey: .frames) ?? 1
            frameStepSeconds = try container.decodeIfPresent(Double.self, forKey: .frameStepSeconds) ?? (1.0 / 60.0)
            replayFrame = try container.decodeIfPresent([String: Double].self, forKey: .replayFrame) ?? [:]
            propertyOverridesByScene = try container.decodeIfPresent(
                [String: [String: WallpaperEngineProjectPropertyValue]].self, forKey: .propertyOverridesByScene
            ) ?? [:]
            seed = try container.decodeIfPresent(UInt32.self, forKey: .seed) ?? 1
            shadowQuality = try container.decodeIfPresent(Int32.self, forKey: .shadowQuality)
            renderScale = try container.decodeIfPresent(Double.self, forKey: .renderScale) ?? 1
            compilerPaths = try container.decodeIfPresent(CompilerPaths.self, forKey: .compilerPaths)
        }
    }

    /// The frozen per-frame inputs. `pointer` is backbuffer UV with a top-left origin, as the driver takes it.
    private struct Replay {
        let time: Double
        let date: Date
        let pointer: SIMD2<Double>
        /// Unix seconds that script `Date.now()` reads at scene time 0; nil = the wall clock at load.
        let epoch: Double?
        let fields: [String: Double]

        init(_ fields: [String: Double]) {
            time = fields["time"] ?? 0
            let daytime = fields["daytime"] ?? 0.5
            // g_Daytime reads the local wall clock, so a fixed local midnight plus the fraction pins it.
            date = Calendar.current.startOfDay(for: Date(timeIntervalSinceReferenceDate: 0))
                .addingTimeInterval(daytime * 86400)
            pointer = SIMD2(fields["pointerX"] ?? 0.5, fields["pointerY"] ?? 0.5)
            epoch = fields["epoch"]
            self.fields = ["time": time, "daytime": daytime, "pointerX": pointer.x, "pointerY": pointer.y]
                .merging(epoch.map { ["epoch": $0] } ?? [:]) { $1 }
        }
    }

    func testCaptureCorpus() async throws {
        guard let configURL = TestScratch.externalFixtureURL(pathKey: "WPE_PARITY_CAPTURE_CONFIG") else {
            throw XCTSkip("Set LIVEWALLPAPER_EXTERNAL_FIXTURES=1 and WPE_PARITY_CAPTURE_CONFIG=<config.json>")
        }
        let outDir = try XCTUnwrap(TestScratch.externalFixtureURL(pathKey: "WPE_PARITY_CAPTURE_OUTPUT"),
                                   "Set WPE_PARITY_CAPTURE_OUTPUT=<output directory>")
        let config = try JSONDecoder().decode(Config.self, from: Data(contentsOf: configURL))
        let size = config.resolution
        let replay = Replay(config.replayFrame)
        // Each frame's scene step is its timestamp difference; WPEParityClock clamps a step to maximumStep.
        guard size.count == 2, size.allSatisfy({ $0 > 0 && $0 <= 16384 }), config.frames > 0,
              config.frameStepSeconds > 0, config.frameStepSeconds <= Double(WPEParityClock.maximumStep),
              replay.time.isFinite, replay.time >= 0,
              config.renderScale.isFinite, (0.25 ... 1).contains(config.renderScale) else {
            return XCTFail("Invalid resolution/frames/frameStepSeconds/replayFrame.time in \(configURL.path)")
        }
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        let compilerWork = FileManager.default.temporaryDirectory.appending(path: "parity-capture-compiler-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: compilerWork) }
        let compiler: WPEParityHelperShaderCompiler = if let paths = config.compilerPaths {
            try WPEParityHelperShaderCompiler(helper: URL(fileURLWithPath: paths.helper),
                                              dxcompiler: URL(fileURLWithPath: paths.dxcompiler),
                                              metalIRConverter: URL(fileURLWithPath: paths.metalIRConverter),
                                              workDirectory: compilerWork)
        } else {
            try WPEParityShaderToolchain.makeCompiler().get()
        }
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let cacheRoot = FileManager.default.temporaryDirectory.appending(path: "parity-capture-cache-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: cacheRoot) }
        let diskCache = WPEParityShaderDiskCache(cachesURL: cacheRoot)
        let engineAssetsRoot = config.engineAssetsRoot.map { URL(fileURLWithPath: $0) }
            ?? TestScratch.externalFixtureURL(pathKey: "WPE_COVERAGE_ENGINE_ASSETS_ROOT")
        print("[parity-capture] corpusRoot=\(config.corpusRoot) scenes=\(config.scenes ?? ["<all>"]) "
            + "engineAssetsRoot=\(engineAssetsRoot?.path ?? "<nil>") compilerIdentity=\(compiler.compilerIdentity)")

        let folders = ((try? FileManager.default.contentsOfDirectory(
            at: URL(fileURLWithPath: config.corpusRoot), includingPropertiesForKeys: [.isDirectoryKey]
        )) ?? [])
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        let filter = config.scenes.map(Set.init)
        var captured = 0, skipped = 0, failed = 0
        for folder in folders {
            let id = folder.lastPathComponent
            if let filter, !filter.contains(id) {
                continue
            }
            guard let project = try? WallpaperEngineProject.read(from: folder), project.type == .scene else {
                skipped += 1
                continue
            }
            let package = folder.appending(path: project.packageFileName(in: folder))
            let hasPackage = FileManager.default.fileExists(atPath: package.path)
            let packageSHA256: Any = try hasPackage ? Self.sha256(of: package) as Any : NSNull()
            var record: [String: Any] = [
                "workshopID": id, "renderer": "parity", "resolution": size, "seed": config.seed,
                "frames": config.frames, "frameStepSeconds": config.frameStepSeconds, "replayFrame": replay.fields,
                "compilerIdentity": compiler.compilerIdentity, "scenePackageSHA256": packageSHA256,
                "requestedRenderScale": config.renderScale, "textureCompression": false,
                "compilerOrigin": config.compilerPaths == nil ? "app-bundle" : "explicit-capture-inputs",
            ]
            var trace: [String: Any] = [
                "schema": "wpe.trace.v1",
                "producer": ["side": "mac-metal", "tool": "ParityCorpusCaptureTests", "renderer": "parity"],
                "scene": ["workshopId": id, "entryFile": project.entryFile, "scenePackageSha256": packageSHA256],
                "passes": [Any](),
            ]
            do {
                let descriptor = SceneDescriptor(
                    workshopID: id, cacheRelativePath: "parity-capture/\(id)",
                    entryFile: project.entryFile.isEmpty ? "scene.json" : project.entryFile, capabilityTier: .degraded,
                    propertyOverrides: config.propertyOverridesByScene[id] ?? [:]
                )
                let provider: any WPESceneAssetProvider = if hasPackage {
                    try WPEPackageSceneAssetProvider(packageURL: package)
                } else {
                    WPEDirectorySceneAssetProvider(rootURL: folder)
                }
                let result = try await capture(
                    descriptor: descriptor, provider: provider, projectRoot: folder, engineAssetsRoot: engineAssetsRoot,
                    compiler: compiler, diskCache: diskCache, device: device, size: CGSize(width: size[0], height: size[1]),
                    frames: config.frames, step: config.frameStepSeconds, replay: replay, seed: config.seed,
                    shadowQuality: config.shadowQuality, renderScale: config.renderScale,
                    png: outDir.appending(path: "\(id).png"),
                    gputrace: config.captureGPU ? outDir.appending(path: "\(id).gputrace") : nil,
                    record: &record, trace: &trace
                )
                record.merge(result) { $1 }
                captured += 1
                print("[parity-capture] [\(id)] passes=\((trace["passes"] as? [Any])?.count ?? 0) → \(id).json, \(id).png "
                    + "channelRange=\(result["channelRange"] ?? "")")
            } catch {
                record["error"] = String(describing: error)
                failed += 1
                print("[parity-capture] [\(id)] failed: \(String(describing: error).prefix(300))")
            }
            var capture = trace["capture"] as? [String: Any] ?? [:]
            capture["jobId"] = config.jobID ?? NSNull()
            capture["parity"] = record
            trace["capture"] = capture
            try JSONSerialization.data(withJSONObject: trace, options: [.prettyPrinted, .sortedKeys])
                .write(to: outDir.appending(path: "\(id).json"), options: .atomic)
        }
        print("=== parity-capture: captured=\(captured) skipped=\(skipped) failed=\(failed) → \(outDir.path) ===")
        XCTAssertGreaterThan(captured, 0, "no scene was captured; check corpusRoot / engineAssetsRoot")
        XCTAssertEqual(failed, 0, "one or more requested scenes failed")
        if let filter {
            XCTAssertTrue(captured == filter.count && skipped == 0, "requested scene coverage is incomplete")
        }
    }

    /// The driver's seed reaches the particle scene: one colorrandom sprite covers the centre with an mt19937 colour.
    func testDriverParticleSeedSelectsTheParticleStream() async throws {
        let first = try await syntheticParticleFrame(seed: 7)
        let repeated = try await syntheticParticleFrame(seed: 7)
        let other = try await syntheticParticleFrame(seed: 8)
        XCTAssertEqual(first, repeated, "the same seed rendered different frames")
        XCTAssertNotEqual(first, other, "a different seed rendered the same frame")
    }

    /// Loads `descriptor` as `AmbientWallpaperSessionBuilder` prepares a parity scene, presents the schedule's frames
    /// and writes the last drawable to `png` and its draws to `trace`. Draw and program skips land in `record` even when
    /// a frame fails. `gputrace` nil = no native capture of the last frame.
    private func capture(descriptor: SceneDescriptor, provider: any WPESceneAssetProvider, projectRoot: URL,
                         engineAssetsRoot: URL?, compiler: WPEParityHelperShaderCompiler,
                         diskCache: WPEParityShaderDiskCache, device: MTLDevice,
                         size: CGSize, frames: Int, step: Double, replay: Replay, seed: UInt32,
                         shadowQuality: Int32?, renderScale: Double, png: URL, gputrace: URL?,
                         record: inout [String: Any], trace: inout [String: Any]) async throws -> [String: Any] {
        let layer = WPEParitySceneDriverTests.RecordingLayer()
        layer.device = device
        layer.pixelFormat = WPEDisplayHDROutput.drawablePixelFormat(hdrOutputEnabled: false)
        layer.drawableSize = size
        layer.framebufferOnly = false
        var settings = try WPEParityProductSettings.make(descriptor: descriptor)
        if let shadowQuality {
            settings.shadowQuality = shadowQuality
        }
        let inputs = WPEParitySceneInputs(
            descriptor: descriptor,
            entryResolver: SceneResourceResolver(provider: provider),
            projectRoot: projectRoot,
            assets: WPEParitySceneAssets.make(
                provider: provider, projectRoot: projectRoot, dependencyMounts: [], engineAssetsRootURL: engineAssetsRoot,
                userValues: WallpaperEngineProjectPropertySchema.effectiveSceneValues(descriptor: descriptor,
                                                                                      cacheRootURL: projectRoot)
            ),
            settings: settings,
            compiler: compiler, device: device, presentLayer: WPEPresentLayer(layer: layer),
            mailbox: WPEPointerMailbox(), surfaceControl: IdleSurfaceControl(), drawableSize: size,
            pixelFormat: layer.pixelFormat
        )
        let driver = try WPEParitySceneDriver(device: device)
        defer { driver.cleanup() }
        var scriptHost = inputs.scriptHost(userPropertiesJSON: inputs.scriptUserProperties())
        scriptHost.dateEpochMillis = (replay.epoch ?? Date().timeIntervalSince1970) * 1000
        scriptHost.randomSeed = seed
        record["shadowQuality"] = settings.shadowQuality
        record["programSettings"] = String(describing: settings)
        try await driver.load(document: inputs.makeDocument(), assets: inputs.assets, settings: inputs.settings,
                              drawableSize: size, pixelFormat: inputs.pixelFormat, compiler: compiler,
                              diskCache: diskCache, requireCompleteShaders: true,
                              renderScaleOverride: renderScale, textureCompression: nil,
                              workshopID: descriptor.workshopID, scriptHost: scriptHost, particleSeed: seed)
        record["skippedDraws"] = driver.diagnostics?.skippedDraws ?? [:]
        record["skippedPrograms"] = driver.shaderErrorSummary.entries.map { ["shader": $0.shader, "reason": $0.reason] }
        record["shaderFallbacks"] = driver.shaderFallbacks.map { ["shader": $0.shader, "reason": $0.reason] }
        record["loadDiagnostics"] = driver.loadDiagnostics.map { String(describing: $0) as Any } ?? NSNull()
        let renderer = try XCTUnwrap(driver.renderer)
        // The driver steps the first frame by zero, which the clock raises to `minimumStep`; warm-up frames then carry
        // the clock to replay.time in `step`s.
        let start = Double(WPEParityClock.minimumStep)
        let last = max(replay.time - start, 0)
        let warmup = Int((last / step).rounded(.up))
        let timestamps = (0 ..< warmup).map { Double($0) * step } + (0 ..< frames).map { last + Double($0) * step }
        var times: [Double] = []
        for (index, timestamp) in timestamps.enumerated() {
            // Videos otherwise play from the AVPlayer wall clock, which the synthetic steps outrun.
            if index >= warmup {
                await renderer.seekVideosForCapture(to: replay.time + Double(index - warmup) * step)
            }
            let capturesGPU = gputrace != nil && index == timestamps.count - 1
            if capturesGPU, let gputrace {
                let manager = MTLCaptureManager.shared()
                guard manager.supportsDestination(.gpuTraceDocument) else {
                    throw CaptureError.gpuTraceUnavailable
                }
                let descriptor = MTLCaptureDescriptor()
                descriptor.captureObject = device
                descriptor.destination = .gpuTraceDocument
                descriptor.outputURL = gputrace
                try manager.startCapture(with: descriptor)
            }
            defer {
                if capturesGPU {
                    MTLCaptureManager.shared().stopCapture()
                }
            }
            let commandBuffer = try XCTUnwrap(driver.renderAndPresentFrame(
                layer: layer, timestamp: timestamp, pointer: replay.pointer, date: replay.date
            ), "frame \(index) was not presented")
            await commandBuffer.completed()
            if let error = commandBuffer.error {
                throw error
            }
            if index >= warmup {
                times.append(renderer.instance.clock.time)
            }
        }
        record["backbufferSize"] = [renderer.backbuffer.width, renderer.backbuffer.height]
        record["actualRenderScale"] = driver.executor.upscalePlan.renderPixelScale
        record["upscaleVerdict"] = driver.executor.upscalePlan.verdict.rawValue
        record["usedMetalFX"] = driver.executor.lastPresentPass?.usedMetalFX ?? false
        let (image, pixels) = try Self.image(of: XCTUnwrap(layer.lastTexture))
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(png as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination), png.path)
        var range: [String: [UInt8]] = [:]
        for (channel, name) in ["red", "green", "blue"].enumerated() {
            let values = stride(from: channel, to: pixels.count, by: 4).map { pixels[$0] }
            range[name] = [values.min() ?? 0, values.max() ?? 0]
        }
        let export = try ParityTraceExport(renderer: renderer)
        trace["passes"] = export.passes
        trace["resources"] = ["shaders": export.shaders, "textures": export.textures]
        trace["final"] = ["resource": "drawable", "png": png.path, "width": image.width, "height": image.height,
                          "sha256": SHA256.hash(data: pixels).map { String(format: "%02x", $0) }.joined()] as [String: Any]
        let determinism: [String: Any] = try [
            "time": XCTUnwrap(times.last), "daytime": XCTUnwrap(replay.fields["daytime"]),
            "pointer": [replay.pointer.x, replay.pointer.y], "seed": seed, "audioMode": "not-supplied",
        ]
        trace["capture"] = [
            "resolution": ["width": Int(size.width), "height": Int(size.height)],
            "frameOrdinal": timestamps.count - 1, "determinism": determinism,
        ] as [String: Any]
        if let gputrace {
            record["gputrace"] = gputrace.path
        }
        return ["warmupFrames": warmup, "times": times, "png": png.path, "channelRange": range,
                "drawablePixelFormat": layer.pixelFormat.rawValue]
    }

    private func syntheticParticleFrame(seed: UInt32) async throws -> [UInt8] {
        let home = try URL(fileURLWithPath: String(cString: XCTUnwrap(getpwuid(getuid())).pointee.pw_dir))
        let engine = ProcessInfo.processInfo.environment["WPE_ASSETS_DIR"].map { URL(fileURLWithPath: $0) }
            ?? home.appending(path: "Library/Application Support/Steam/steamapps/common/wallpaper_engine/assets")
        guard FileManager.default.fileExists(atPath: engine.appending(path: "shaders/genericparticle.vert").path) else {
            throw XCTSkip("Needs WPE's assets (or WPE_ASSETS_DIR) for genericparticle")
        }
        let compiler: WPEParityHelperShaderCompiler
        do {
            compiler = try WPEParityShaderToolchain.makeCompiler().get()
        } catch {
            throw XCTSkip("\(error)")
        }
        let particle: [String: Any] = [
            "maxcount": 1, "material": "materials/plain.json", "renderer": [["name": "sprite"]],
            "emitter": [["name": "sphererandom", "rate": 0, "instantaneous": 1, "distancemax": 0]],
            "initializer": [["name": "lifetimerandom", "min": 10, "max": 10],
                            ["name": "sizerandom", "min": 32, "max": 32],
                            ["name": "colorrandom", "min": "0 0 0", "max": "1 1 1"]],
        ]
        let material: [String: Any] = ["passes": [["shader": "genericparticle", "blending": "normal",
                                                   "textures": ["white"]]]]
        // A 1x1 RGBA8888 TEXV0004 container holding one white texel.
        var white = Data("TEXV0004\0".utf8)
        for value: UInt32 in [0, 0, 1, 1, 1, 1, 1, 1, 1, 4] {
            withUnsafeBytes(of: value.littleEndian) { white.append(contentsOf: $0) }
        }
        white.append(contentsOf: [255, 255, 255, 255])
        let files = try [
            "particles/root.json": JSONSerialization.data(withJSONObject: particle),
            "materials/plain.json": JSONSerialization.data(withJSONObject: material),
            "materials/white.tex": white,
        ]
        let root = FileManager.default.temporaryDirectory.appending(path: "parity-seed-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let assets = WPEParityProgramAssets(sources: [.lookup(root) { files[$0] }, .engine(.directory(engine))])
        let document = try WPESceneDocumentParser.parse(data: JSONSerialization.data(withJSONObject: [
            "camera": ["center": "0 0 -1", "eye": "0 0 0", "up": "0 1 0"],
            "general": ["orthogonalprojection": ["width": 64, "height": 64], "clearcolor": "0 0 0"],
            "objects": [["id": 1, "particle": "particles/root.json", "origin": "32 32 0"]],
        ]), userValues: [:])
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let size = CGSize(width: 64, height: 64)
        let layer = WPEParitySceneDriverTests.RecordingLayer()
        layer.device = device
        layer.pixelFormat = .rgba8Unorm_srgb
        layer.drawableSize = size
        layer.framebufferOnly = false
        let driver = try WPEParitySceneDriver(device: device)
        defer { driver.cleanup() }
        try await driver.load(document: document, assets: assets, settings: WPEParityProgramSettings(bloom: false),
                              drawableSize: size, pixelFormat: layer.pixelFormat, compiler: compiler,
                              diskCache: WPEParityShaderDiskCache(cachesURL: root), particleSeed: seed)
        XCTAssertEqual(driver.shaderErrorSummary.count, 0, "\(driver.shaderErrorSummary.entries)")
        let commandBuffer = try XCTUnwrap(driver.renderAndPresentFrame(layer: layer, timestamp: 0,
                                                                       pointer: SIMD2(0.5, 0.5)))
        await commandBuffer.completed()
        XCTAssertNil(commandBuffer.error)
        return try Self.image(of: XCTUnwrap(layer.lastTexture)).pixels
    }

    /// The texture through the product snapshot readback: an sRGB CGImage and its RGBA8 bytes.
    private static func image(of texture: MTLTexture) throws -> (image: CGImage, pixels: [UInt8]) {
        let image = try XCTUnwrap(WPEMetalTextureSnapshotter.shared.snapshot(from: texture)?
            .cgImage(forProposedRect: nil, context: nil, hints: nil))
        let data = try XCTUnwrap(image.dataProvider?.data as Data?)
        return (image, Array(data))
    }

    private static func sha256(of file: URL) throws -> String {
        try SHA256.hash(data: Data(contentsOf: file, options: .mappedIfSafe)).map { String(format: "%02x", $0) }.joined()
    }
}

private enum CaptureError: Error {
    /// The test host started without MTL_CAPTURE_ENABLED=1 (TEST_RUNNER_MTL_CAPTURE_ENABLED=1 for xcodebuild).
    case gpuTraceUnavailable
}

/// The renderer's last frame as `wpe.trace.v1` passes, one per encoded draw, in the dialect of the Windows RenderDoc
/// export (`parse_capture.py`): the parity pipeline binds D3D11 state and DXC reflection of the same HLSL, so each
/// cbuffer is packed as `WPEParityDrawEncoder` packs it and decoded like `decode_variable_value`.
private struct ParityTraceExport {
    private(set) var passes: [[String: Any]] = []
    private(set) var shaders: [String: Any] = [:]
    private(set) var textures: [String: Any] = [:]
    private var textureIDs: [ObjectIdentifier: String] = [:]

    init(renderer: WPEParityFrameRenderer) throws {
        let graphs = renderer.graphs
        // encodeSelectedFrame drew variant `frameIndex % executors.count`, then advanced frameIndex.
        let frame = graphs.layout.frames[(renderer.instance.frameIndex - 1) % graphs.executors.count]
        for (ordinal, entry) in renderer.lastFrameDraws.enumerated() {
            try passes.append(pass(ordinal: ordinal, operation: entry.operation, draw: entry.draw, frame: frame,
                                   fallbacks: Set(graphs.layout.draws[entry.operation]?.fallbackTextures ?? [])))
        }
    }

    private mutating func pass(ordinal: Int, operation: Int, draw: WPEParityDraw, frame: WPEParityFrame,
                               fallbacks: Set<String>) throws -> [String: Any] {
        let description = try XCTUnwrap(frame.draws[operation], "encoded operation \(operation) has no frame draw")
        let (shaderName, layer, blendMode): (String, String?, String) = switch description {
        case let .scene(scene): (scene.shader, scene.objectID, scene.blend.rawValue)
        case let .post(post): (post.shader, nil, "\(post.blend)")
        }
        var stages = [("vs", "vertex", WPEHLSLStage.vertex, draw.pipeline.vertex)]
        if let geometry = draw.pipeline.geometry {
            stages.append(("gs", "geometry", .geometry, geometry.geometry))
        }
        stages.append(("fs", "fragment", .fragment, draw.pipeline.fragment))

        var shaderRefs: [String: String] = [:]
        var constantBuffers: [[String: Any]] = []
        var boundTextures: [[String: Any]] = []
        var samplers: [[String: Any]] = []
        for (key, stageName, hlslStage, stage) in stages {
            shaderRefs[key] = shaderID(key, stageName: stageName, shaderName: shaderName, reflection: stage.reflection)
            for (index, layout) in stage.cbuffers.enumerated()
                where stage.bindingPlan.cbufferOffset(register: layout.reflection.register,
                                                      space: layout.reflection.space) != nil {
                var bytes = [UInt8](repeating: 0, count: layout.boundLength)
                try bytes.withUnsafeMutableBytes {
                    try WPEParityDrawEncoder.pack(cbuffer: index, of: stage, constants: draw.constants[hlslStage],
                                                  uniforms: draw.uniforms, at: $0.baseAddress!)
                }
                constantBuffers.append(["name": layout.reflection.name, "stage": stageName,
                                        "slot": layout.reflection.register,
                                        "variables": layout.reflection.variables.map { Self.variable($0, bytes) }])
            }
            for resource in stage.reflection.resources {
                switch resource.kind {
                case .texture:
                    let texture = try XCTUnwrap(draw.textures[resource.name], "\(resource.name) was encoded unbound")
                    boundTextures.append([
                        "slot": resource.register, "name": resource.name, "stage": stageName,
                        "resource": textureID(texture), "format": "\(texture.pixelFormat.rawValue)",
                        "width": texture.width, "height": texture.height, "fallback": fallbacks.contains(resource.name),
                    ])
                case .buffer where resource.name != "g_LClusterData":
                    _ = try XCTUnwrap(draw.buffers[resource.name], "\(resource.name) was encoded unbound")
                case .sampler:
                    let state = try XCTUnwrap(draw.samplers[resource.name], "\(resource.name) was encoded unbound")
                    samplers.append(["slot": resource.register, "name": resource.name, "stage": stageName,
                                     "descriptor": Self.descriptor(state)])
                case .buffer:
                    break
                }
            }
        }

        let targets = frame.operations[..<operation].reversed().lazy.compactMap { operation -> ([WPETextureView], WPETextureView?)? in
            if case let .setTargets(color, depth) = operation.kind { (color, depth) } else { nil }
        }.first
        let colors = (targets?.0 ?? []).enumerated().map { slot, view in
            ["slot": slot, "resource": "rt-\(view.resource.rawValue)", "target": view.resource.rawValue] as [String: Any]
        }
        let depth: Any = targets?.1.map { ["resource": "rt-\($0.resource.rawValue)", "target": $0.resource.rawValue] }
            ?? NSNull()
        let viewport: [Double] = if let first = draw.viewports.first {
            [first.originX, first.originY, first.width, first.height, first.znear, first.zfar]
        } else if let color = targets?.0.first, let resource = frame.resources.first(where: { $0.id == color.resource }) {
            [0, 0, Double(resource.width), Double(resource.height), 0, 1]
        } else {
            []
        }
        let topology = switch draw.primitiveType {
        case .point: "D3D_PRIMITIVE_TOPOLOGY_POINTLIST"
        case .line: "D3D_PRIMITIVE_TOPOLOGY_LINELIST"
        case .lineStrip: "D3D_PRIMITIVE_TOPOLOGY_LINESTRIP"
        case .triangle: "D3D_PRIMITIVE_TOPOLOGY_TRIANGLELIST"
        case .triangleStrip: "D3D_PRIMITIVE_TOPOLOGY_TRIANGLESTRIP"
        @unknown default: "MTLPrimitiveType(\(draw.primitiveType.rawValue))"
        }
        let blend = WPEParityFrameDrawPlanner.blend(description)
        let target = blend.renderTarget0
        return [
            "ordinal": ordinal, "operation": operation, "passId": frame.operations[operation].pass.rawValue,
            "shaderName": shaderName, "layerId": layer.map { $0 as Any } ?? NSNull(), "shaders": shaderRefs,
            "draw": ["topology": topology, "indexed": draw.indexBuffer != nil, "vertexCount": draw.vertexCount,
                     "indexCount": draw.indexBuffer.map { _ in draw.indexCount as Any } ?? NSNull(),
                     "instanceCount": draw.instanceCount, "viewport": viewport],
            "constantBuffers": constantBuffers,
            "textures": boundTextures,
            "state": [
                "blend": [
                    "mode": blendMode,
                    "descriptor": [
                        "AlphaToCoverageEnable": blend.alphaToCoverageEnable,
                        "IndependentBlendEnable": blend.independentBlendEnable,
                        "RenderTarget": ["D3D11_RENDER_TARGET_BLEND_DESC": [[
                            "BlendEnable": target.blendEnable,
                            "SrcBlend": Self.d3d("D3D11_BLEND_", target.srcBlend),
                            "DestBlend": Self.d3d("D3D11_BLEND_", target.destBlend),
                            "BlendOp": Self.d3d("D3D11_BLEND_OP_", target.blendOp),
                            "SrcBlendAlpha": Self.d3d("D3D11_BLEND_", target.srcBlendAlpha),
                            "DestBlendAlpha": Self.d3d("D3D11_BLEND_", target.destBlendAlpha),
                            "BlendOpAlpha": Self.d3d("D3D11_BLEND_OP_", target.blendOpAlpha),
                            "RenderTargetWriteMask": Int(target.renderTargetWriteMask.rawValue),
                        ]]],
                    ],
                ],
                "samplers": samplers,
            ],
            "targets": ["color": colors, "depth": depth],
        ]
    }

    /// Keyed by the reflected interface of `shaderName`'s stage: combos that leave the interface unchanged share an id.
    private mutating func shaderID(_ key: String, stageName: String, shaderName: String,
                                   reflection: WPEStageReflection) -> String {
        let cbuffers = reflection.cbuffers.map { "\($0.name)@\($0.register):\($0.variables.map(\.name))" }
        let resources = reflection.resources.map { "\($0.kind.rawValue):\($0.name)@\($0.register)" }
        let fingerprint = "\(shaderName) \(key) \(reflection.entry) \(cbuffers) \(resources)"
        let id = "shader-\(key)-" + SHA256.hash(data: Data(fingerprint.utf8)).prefix(8)
            .map { String(format: "%02x", $0) }.joined()
        if shaders[id] == nil {
            let bindings = { (kind: WPEStageReflection.Resource.Kind) in
                reflection.resources.filter { $0.kind == kind }.map { ["name": $0.name, "slot": $0.register] as [String: Any] }
            }
            shaders[id] = [
                "stage": stageName, "entryPoint": reflection.entry, "sourceLanguage": "HLSL", "shaderName": shaderName,
                "reflection": [
                    "uniforms": reflection.cbuffers.flatMap(\.variables).map { ["name": $0.name] },
                    "constantBlocks": reflection.cbuffers.map {
                        ["name": $0.name, "slot": $0.register, "size": $0.size] as [String: Any]
                    },
                    "textures": bindings(.texture), "samplers": bindings(.sampler),
                ],
            ]
        }
        return id
    }

    /// `tex-<n>` in order of first binding in the frame; the comparator matches textures by slot, not by id.
    private mutating func textureID(_ texture: MTLTexture) -> String {
        if let id = textureIDs[ObjectIdentifier(texture)] {
            return id
        }
        let id = "tex-\(textureIDs.count)"
        textureIDs[ObjectIdentifier(texture)] = id
        textures[id] = ["format": "\(texture.pixelFormat.rawValue)", "width": texture.width, "height": texture.height,
                        "mips": texture.mipmapLevelCount, "label": texture.label.map { $0 as Any } ?? NSNull()]
        return id
    }

    private static func variable(_ variable: WPEStageReflection.CBuffer.Variable, _ bytes: [UInt8]) -> [String: Any] {
        let raw = bytes[min(variable.offset, bytes.count) ..< min(variable.offset + variable.size, bytes.count)]
        var out: [String: Any] = [
            "name": variable.name, "type": "\(variable.class.rawValue)<\(variable.baseType.rawValue)>",
            "startOffset": variable.offset, "size": variable.size, "usedByShader": variable.used,
            "rows": variable.rows, "cols": variable.columns,
            "elements": variable.elements > 0 ? variable.elements as Any : NSNull(),
            "rawBytesSha256": SHA256.hash(data: raw).map { String(format: "%02x", $0) }.joined(),
        ]
        guard variable.used else {
            out["valueStatus"] = "unused-reflection-slot"
            return out
        }
        let words = stride(from: raw.startIndex, to: raw.endIndex - 3, by: 4).map { index in
            raw[index ..< index + 4].reversed().reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        }
        let values: [Any] = switch variable.baseType {
        case .float: words.map { Self.number(Float(bitPattern: $0)) }
        case .int: words.map { Int32(bitPattern: $0) }
        case .uint: words
        case .bool: words.map { $0 != 0 }
        }
        guard !values.isEmpty else { return out }
        out["value"] = values.count == 1 ? values[0] : values
        if variable.baseType == .float, variable.rows == 4, variable.columns == 4, words.count >= 16 {
            let matrices = stride(from: 0, to: words.count - 15, by: 16).map { start in
                words[start ..< start + 16].map { Float(bitPattern: $0) }
            }
            let rowMajor = variable.class == .matrix_rows
            out["matrixMajor"] = rowMajor ? "row" : "column"
            let rows = matrices.map { matrix in
                rowMajor ? matrix : (0 ..< 4).flatMap { row in (0 ..< 4).map { matrix[$0 * 4 + row] } }
            }
            out["matrix4x4"] = matrices[0].map(Self.number)
            out["matrix4x4RowMajor"] = rows[0].map(Self.number)
            if matrices.count > 1 {
                out["matrix4x4Array"] = matrices.map { $0.map(Self.number) }
                out["matrix4x4RowMajorArray"] = rows.map { $0.map(Self.number) }
            }
        }
        return out
    }

    /// JSONSerialization rejects NaN and infinity, which a cbuffer can hold; those are written as their description.
    private static func number(_ value: Float) -> Any {
        value.isFinite ? Double(value) : "\(value)"
    }

    private static func descriptor(_ state: WPEParitySamplerState) -> [String: Any] {
        [
            "Filter": d3d("D3D11_FILTER_", state.filter),
            "AddressU": d3d("D3D11_TEXTURE_ADDRESS_", state.addressU),
            "AddressV": d3d("D3D11_TEXTURE_ADDRESS_", state.addressV),
            "AddressW": d3d("D3D11_TEXTURE_ADDRESS_", state.addressW),
            "ComparisonFunc": d3d("D3D11_COMPARISON_", state.comparisonFunc),
            "MipLODBias": number(state.mipLODBias), "MaxAnisotropy": state.maxAnisotropy,
            "MinLOD": number(state.minLOD), "MaxLOD": number(state.maxLOD),
            "BorderColor": ["float": [state.borderColor.x, state.borderColor.y, state.borderColor.z,
                                      state.borderColor.w].map(number)],
        ]
    }

    /// `srcAlpha` → `<prefix>SRC_ALPHA`: the D3D11 enumerator name the RenderDoc export writes for the same value.
    private static func d3d(_ prefix: String, _ value: some Any) -> String {
        prefix + String(describing: value).reduce(into: "") { name, character in
            if character.isUppercase {
                name += "_"
            }
            name += character.uppercased()
        }
    }
}

private final class IdleSurfaceControl: WPESurfaceControl {
    func applyPacing(_: WPERenderPacingUpdate) {}

    func setClickCaptureEnabled(_: Bool) {}
}
#endif
