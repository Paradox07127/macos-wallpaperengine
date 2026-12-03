import CoreGraphics
import Metal
import MetalFX
import Testing
@testable import LiveWallpaper

@Suite("WPE MetalFX spatial upscaler")
struct WPEMetalFXUpscalerTests {
    @Test("The product presenter encodes an eligible upscale and declines center")
    func encodeIfEligibleCoversProductionPath() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        guard MTLFXSpatialScalerDescriptor.supportsDevice(device) else { return }
        _ = try #require(device.makeDefaultLibrary())
        let queue = try #require(device.makeCommandQueue())

        let probeDescriptor = MTLFXSpatialScalerDescriptor()
        probeDescriptor.inputWidth = 2880
        probeDescriptor.inputHeight = 1620
        probeDescriptor.outputWidth = 3840
        probeDescriptor.outputHeight = 2160
        probeDescriptor.colorTextureFormat = .rgba8Unorm_srgb
        probeDescriptor.outputTextureFormat = .rgba8Unorm_srgb
        probeDescriptor.colorProcessingMode = .perceptual
        let probe = try #require(probeDescriptor.makeSpatialScaler(device: device))

        func makeTexture(_ width: Int, _ height: Int, usage: MTLTextureUsage) throws -> MTLTexture {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rgba8Unorm_srgb, width: width, height: height, mipmapped: false
            )
            descriptor.storageMode = .private
            descriptor.usage = usage
            return try #require(device.makeTexture(descriptor: descriptor))
        }
        // Pin production's own usage set (`makeOutputTexture`): textures built from the
        // scaler's requirement would hide a per-frame `usageMismatch` fallback.
        #expect(
            MTLTextureUsage([.renderTarget, .shaderRead]).isSuperset(of: probe.colorTextureUsage),
            "scene-output usage no longer satisfies the scaler's input requirement"
        )
        let source = try makeTexture(2880, 1620, usage: probe.colorTextureUsage)
        // `.renderTarget` for the product terminal presentation pass.
        let output = try makeTexture(3840, 2160, usage: probe.outputTextureUsage.union(.renderTarget))

        let upscaler = WPEMetalFXSpatialUpscaler(device: device)
        let presenter = try WPEMetalPresenter(device: device)
        presenter.metalFXUpscaler = upscaler
        let commandBuffer = try #require(queue.makeCommandBuffer())

        #expect(try presenter.encodeUpscaledPresent(
            source: source, target: output, fitMode: .stretch, colorTransfer: .authored, into: commandBuffer
        ))

        // `center` keeps source pixels 1:1; the return value IS the contract - on false
        // the caller runs the classic present pass.
        #expect(try presenter.encodeUpscaledPresent(
            source: source, target: output, fitMode: .center, colorTransfer: .authored, into: commandBuffer
        ) == false)

        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        #expect(commandBuffer.status == .completed, "\(String(describing: commandBuffer.error))")
    }
}
