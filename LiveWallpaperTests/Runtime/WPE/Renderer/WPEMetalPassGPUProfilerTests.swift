#if DEBUG && !LITE_BUILD
import Foundation
@testable import LiveWallpaper
import LiveWallpaperProWPE
import Metal
import Testing

@Suite(.serialized)
struct WPEMetalPassGPUProfilerTests {
    private static let flagKey = "WPEPassGPUProfileEnabled"

    private struct Fixture {
        let device: MTLDevice
        let queue: MTLCommandQueue
        let pipeline: MTLRenderPipelineState
        let texture: MTLTexture
        let profiler: WPEMetalPassGPUProfiler

        /// nil when the device has no stage-boundary sampling.
        init?() throws {
            guard let device = MTLCreateSystemDefaultDevice(),
                  device.supportsCounterSampling(.atStageBoundary) else {
                return nil
            }
            UserDefaults.appScoped().set(true, forKey: WPEMetalPassGPUProfilerTests.flagKey)
            defer { UserDefaults.appScoped().removeObject(forKey: WPEMetalPassGPUProfilerTests.flagKey) }
            profiler = try #require(WPEMetalPassGPUProfiler.makeIfEnabled(device: device))

            let library = try device.makeLibrary(
                source: """
                #include <metal_stdlib>
                using namespace metal;
                vertex float4 test_vertex(uint vid [[vertex_id]]) {
                    float2 p[4] = {float2(-1,-1), float2(1,-1), float2(-1,1), float2(1,1)};
                    return float4(p[vid], 0, 1);
                }
                fragment float4 test_fragment() { return float4(0.25, 0.5, 0.75, 1); }
                """,
                options: nil
            )
            let pipelineDescriptor = MTLRenderPipelineDescriptor()
            pipelineDescriptor.vertexFunction = library.makeFunction(name: "test_vertex")
            pipelineDescriptor.fragmentFunction = library.makeFunction(name: "test_fragment")
            pipelineDescriptor.colorAttachments[0].pixelFormat = .rgba8Unorm
            pipeline = try device.makeRenderPipelineState(descriptor: pipelineDescriptor)

            let textureDescriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rgba8Unorm, width: 1024, height: 1024, mipmapped: false
            )
            textureDescriptor.usage = [.renderTarget, .shaderRead]
            textureDescriptor.storageMode = .private
            texture = try #require(device.makeTexture(descriptor: textureDescriptor))
            queue = try #require(device.makeCommandQueue())
            self.device = device
        }

        func passDescriptor() -> MTLRenderPassDescriptor {
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = texture
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].storeAction = .store
            return pass
        }

        func encodeSampledPass(_ label: String, on commandBuffer: MTLCommandBuffer) throws {
            let pass = passDescriptor()
            profiler.attach(pass, to: commandBuffer, label: label)
            let encoder = try #require(commandBuffer.makeRenderCommandEncoder(descriptor: pass))
            encoder.setRenderPipelineState(pipeline)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            encoder.endEncoding()
        }

        /// Completion handlers can still be running when `waitUntilCompleted` returns.
        func waitForPendingSessions() {
            for _ in 0 ..< 40 where profiler.pendingSessionCount > 0 {
                usleep(50000)
            }
        }
    }

    @Test("Stage-boundary sampling yields a ranked per-pass CSV")
    func stageBoundarySamplingProducesRankedCSV() throws {
        guard let fixture = try Fixture() else { return }
        let profiler = fixture.profiler

        let sceneID = "profiler-test-\(UUID().uuidString.prefix(8))"
        profiler.noteScene(String(sceneID))
        let commandBuffer = try #require(fixture.queue.makeCommandBuffer())
        for label in ["alpha", "beta"] {
            try fixture.encodeSampledPass(label, on: commandBuffer)
        }
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        #expect(commandBuffer.status == .completed)

        var csv: String?
        for attempt in 0 ..< 40 {
            profiler.noteScene("flush-\(sceneID)-\(attempt)")
            if let contents = try? FileManager.default.contentsOfDirectory(
                at: profiler.reportDirectory, includingPropertiesForKeys: nil
            ), let file = contents.first(where: { $0.lastPathComponent.contains(sceneID) }) {
                csv = try? String(contentsOf: file, encoding: .utf8)
                try? FileManager.default.removeItem(at: file)
                break
            }
            usleep(50000)
        }
        let report = try #require(csv, "profiler never wrote a CSV for \(sceneID)")
        #expect(report.contains("alpha,1,"))
        #expect(report.contains("beta,1,"))
        for line in report.split(separator: "\n").dropFirst(2) {
            let fields = line.split(separator: ",")
            let avgMs = try #require(Double(fields[2]))
            #expect(avgMs > 0)
        }
    }

    @Test("A command buffer dropped before commit neither keeps its session nor shadows a later buffer")
    func droppedCommandBufferReleasesItsSession() throws {
        guard let fixture = try Fixture() else { return }
        try autoreleasepool {
            for _ in 0 ..< 8 {
                let dropped = try #require(fixture.queue.makeCommandBuffer())
                fixture.profiler.attach(fixture.passDescriptor(), to: dropped, label: "dropped")
            }
        }
        let live = try #require(fixture.queue.makeCommandBuffer())
        try fixture.encodeSampledPass("live", on: live)
        live.commit()
        live.waitUntilCompleted()
        fixture.waitForPendingSessions()

        #expect(fixture.profiler.pendingSessionCount == 0, "sessions of dropped command buffers stay pending")
        #expect(fixture.profiler.recordedPassCounts["live"] == 1, "the committed buffer's pass was not measured")
    }

    @Test("A completion encoded for a retired scene is not counted in the next scene")
    func completionFromRetiredSceneIsDropped() throws {
        guard let fixture = try Fixture() else { return }
        let profiler = fixture.profiler
        let event = try #require(fixture.device.makeSharedEvent())
        let scene = UUID().uuidString.prefix(8)
        profiler.noteScene("retiring-\(scene)")
        let stale = try #require(fixture.queue.makeCommandBuffer())
        // Holds the GPU until the scene has changed, so the completion is guaranteed to arrive late.
        stale.encodeWaitForEvent(event, value: 1)
        try fixture.encodeSampledPass("stale", on: stale)
        stale.commit()
        profiler.noteScene("adopted-\(scene)")
        event.signaledValue = 1
        stale.waitUntilCompleted()

        let fresh = try #require(fixture.queue.makeCommandBuffer())
        try fixture.encodeSampledPass("fresh", on: fresh)
        fresh.commit()
        fresh.waitUntilCompleted()
        fixture.waitForPendingSessions()

        #expect(profiler.recordedPassCounts["stale"] == nil, "a retired scene's pass landed in the adopted scene's stats")
        #expect(profiler.recordedPassCounts["fresh"] == 1, "the adopted scene's own pass was not measured")
    }

    @Test("A parity graph frame samples its render passes under their pass names")
    func parityGraphFrameRecordsItsRenderPasses() throws {
        guard let fixture = try Fixture() else { return }
        let target = WPEResourceID("target")
        let view = WPETextureView(target, mips: 0 ..< 1)
        let graph = try WPERenderGraphCompiler.compile(
            resources: [WPELogicalResource(id: target, width: fixture.texture.width, height: fixture.texture.height,
                                           mipCount: 1, sampleCount: 1, lifetime: .persistent)],
            operations: [
                WPERenderOperation(pass: "layer/clear", .setTargets(color: [view], depth: nil)),
                WPERenderOperation(pass: "layer/clear", .clearColor(view, WPEClearColor(red: 0.2, green: 0.4, blue: 0.6, alpha: 1))),
            ]
        )
        let factory = WPEParityPipelineFactory(device: fixture.device)
        let executor = try WPEParityGraphExecutor(
            graph: graph, device: fixture.device, drawEncoder: WPEParityDrawEncoder(factory: factory),
            arena: #require(WPEParityFrameArena(device: fixture.device, capacity: 64 * 1024)),
            pixelFormats: ["rgba8unorm": .rgba8Unorm], passProfiler: fixture.profiler
        )
        let submission = try executor.encodeFrame(on: fixture.queue, textures: [target: fixture.texture],
                                                  visit: { _, _, _, _ in })
        guard case let .committed(commandBuffer) = submission else {
            Issue.record("frame was skipped")
            return
        }
        commandBuffer.waitUntilCompleted()
        fixture.waitForPendingSessions()

        #expect(fixture.profiler.recordedPassCounts == ["layer/clear": 1])
    }
}
#endif
