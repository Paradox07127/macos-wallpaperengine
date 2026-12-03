import Metal
import Testing
@testable import LiveWallpaper

@Suite("WPE Metal texture format mapper")
struct WPEMetalTextureFormatMapperTests {
    @Test("Linear color space maps to non-sRGB variants")
    func linearColorSpaceUsesUnormVariants() throws {
        let capabilities = WPEMetalTextureCapabilities(supportsBCTextureCompression: true)

        #expect(try WPEMetalTextureFormatMapper.mapping(for: .rgba8888, capabilities: capabilities, colorSpace: .linear).pixelFormat == .rgba8Unorm)
        #expect(try WPEMetalTextureFormatMapper.mapping(for: .dxt1, capabilities: capabilities, colorSpace: .linear).pixelFormat == .bc1_rgba)
        #expect(try WPEMetalTextureFormatMapper.mapping(for: .bc7, capabilities: capabilities, colorSpace: .linear).pixelFormat == .bc7_rgbaUnorm)
    }

    @Test("Fails closed for BC formats when device support is absent")
    func rejectsBCWhenUnsupported() {
        let capabilities = WPEMetalTextureCapabilities(supportsBCTextureCompression: false)

        #expect(throws: WPEMetalTextureLoaderError.unsupportedCompressedFormat(.bc7)) {
            _ = try WPEMetalTextureFormatMapper.mapping(for: .bc7, capabilities: capabilities)
        }
    }
}
