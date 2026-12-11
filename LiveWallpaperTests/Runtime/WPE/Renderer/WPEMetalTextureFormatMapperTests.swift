import Metal
import Testing
@testable import LiveWallpaper

@Suite("WPE Metal texture format mapper")
struct WPEMetalTextureFormatMapperTests {
    @Test("Maps to non-sRGB variants")
    func mapsToUnormVariants() throws {
        let capabilities = WPEMetalTextureCapabilities(supportsBCTextureCompression: true)

        #expect(try WPEMetalTextureFormatMapper.pixelFormat(for: .rgba8888, capabilities: capabilities) == .rgba8Unorm)
        #expect(try WPEMetalTextureFormatMapper.pixelFormat(for: .dxt1, capabilities: capabilities) == .bc1_rgba)
        #expect(try WPEMetalTextureFormatMapper.pixelFormat(for: .bc7, capabilities: capabilities) == .bc7_rgbaUnorm)
    }

    @Test("Fails closed for BC formats when device support is absent")
    func rejectsBCWhenUnsupported() {
        let capabilities = WPEMetalTextureCapabilities(supportsBCTextureCompression: false)

        #expect(throws: WPEMetalTextureLoaderError.unsupportedCompressedFormat(.bc7)) {
            _ = try WPEMetalTextureFormatMapper.pixelFormat(for: .bc7, capabilities: capabilities)
        }
    }
}
