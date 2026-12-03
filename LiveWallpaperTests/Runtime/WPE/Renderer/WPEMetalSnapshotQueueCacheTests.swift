import AppKit
import Metal
import Testing
import os
@testable import LiveWallpaper

// Needs a real MTLDevice, so this suite must stay out of the headless
// fast-app-contract shard (allowlist in scripts/fast_app_contract_tests.sh).

@Suite("WPEMetalTextureSnapshotter downsample queue cache")
struct WPEMetalSnapshotQueueCacheTests {
    @Test("an sRGB poster built with the renderer's own descriptor still downsamples on GPU")
    func srgbPosterWithRendererDescriptorDownsamples() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm_srgb,
            width: 2048,
            height: 64,
            mipmapped: false
        )
        // Verbatim from WPEMetalPresenter.makeOutputTexture.
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .private
        let texture = try #require(device.makeTexture(descriptor: descriptor))

        let snapshotter = WPEMetalTextureSnapshotter(label: "test.queue-cache.srgb")
        let poster = try #require(await snapshotter.snapshotAsync(
            from: WPEMetalTextureSnapshotter.SnapshotSource(texture: texture)
        ))
        #expect(
            Int(poster.size.width) == WPEMetalTextureSnapshotter.posterMaxDimension,
            "sRGB poster came back at \(poster.size.width)px — the GPU downsample was skipped"
        )
    }
}
