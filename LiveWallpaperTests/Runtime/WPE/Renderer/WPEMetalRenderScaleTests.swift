import CoreGraphics
@testable import LiveWallpaper
import Metal
import Testing

@Suite("WPE Metal render scale decoupling", .serialized)
struct WPEMetalRenderScaleTests {
    // MARK: - Render-scale changes must not strand pixel-keyed resources

    @Test("Changing the render scale releases every pixel-keyed resource")
    func scaleChangeReleasesSizeKeyedResources() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let presenter = try WPEMetalPresenter(device: device)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm, width: 64, height: 64, mipmapped: false
        )
        descriptor.usage = [.shaderRead, .renderTarget]
        descriptor.storageMode = .private
        let texture = try #require(device.makeTexture(descriptor: descriptor))

        presenter.outputTexturePool = [texture]
        presenter.linearPresentationTexture = texture
        presenter.recentOutputTextureIDs = [ObjectIdentifier(texture)]
        presenter.releaseRenderScaleDependentResources()
        #expect(presenter.outputTexturePool.isEmpty)
        #expect(presenter.recentOutputTextureIDs.isEmpty)
        #expect(presenter.linearPresentationTexture == nil)
    }
}
