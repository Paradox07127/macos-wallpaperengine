#if !LITE_BUILD
import LiveWallpaperCore
import LiveWallpaperProWPE
import Metal

struct WPEMetalTextureCapabilities: Equatable, Sendable {
    let supportsBCTextureCompression: Bool

    init(device: MTLDevice) {
        supportsBCTextureCompression = device.supportsBCTextureCompression
    }

    init(supportsBCTextureCompression: Bool) {
        self.supportsBCTextureCompression = supportsBCTextureCompression
    }
}

enum WPEMetalTextureLoaderError: Error, Equatable, LocalizedError, Sendable {
    case unsupportedFormat(WPETexFormat)
    case unsupportedCompressedFormat(WPETexFormat)
    case malformedPayload(String)
    case textureAllocationFailed

    var errorDescription: String? {
        switch self {
        case .unsupportedFormat(let format):
            return String(
                localized: "error.texture.format.unsupported_format",
                defaultValue: "WPE Metal texture format is unsupported: \(format.debugLabel)",
                bundle: .appLanguage, comment: "Error shown when a Wallpaper Engine texture format cannot be mapped to Metal."
            )
        case .unsupportedCompressedFormat(let format):
            return String(
                localized: "error.texture.format.unsupported_compressed_format",
                defaultValue: "This Metal device cannot sample \(format.debugLabel) textures.",
                bundle: .appLanguage, comment: "Error shown when the current Metal device cannot sample a compressed texture format."
            )
        case .malformedPayload(let reason):
            return String(
                localized: "error.texture.format.malformed_payload",
                defaultValue: "WPE Metal texture payload is malformed: \(reason)",
                bundle: .appLanguage, comment: "Error shown when a Wallpaper Engine texture payload is malformed."
            )
        case .textureAllocationFailed:
            return String(
                localized: "error.texture.format.texture_allocation_failed",
                defaultValue: "Metal texture allocation failed.",
                bundle: .appLanguage, comment: "Error shown when Metal texture allocation fails."
            )
        }
    }
}

enum WPEMetalTextureFormatMapper {
    static func pixelFormat(
        for format: WPETexFormat,
        capabilities: WPEMetalTextureCapabilities
    ) throws -> MTLPixelFormat {
        switch format {
        case .rgba8888:
            return .rgba8Unorm
        case .r8:
            return .r8Unorm
        case .rg88:
            return .rg8Unorm
        case .dxt1:
            guard capabilities.supportsBCTextureCompression else {
                throw WPEMetalTextureLoaderError.unsupportedCompressedFormat(format)
            }
            return .bc1_rgba
        case .dxt3:
            guard capabilities.supportsBCTextureCompression else {
                throw WPEMetalTextureLoaderError.unsupportedCompressedFormat(format)
            }
            return .bc2_rgba
        case .dxt5:
            guard capabilities.supportsBCTextureCompression else {
                throw WPEMetalTextureLoaderError.unsupportedCompressedFormat(format)
            }
            return .bc3_rgba
        case .bc7:
            guard capabilities.supportsBCTextureCompression else {
                throw WPEMetalTextureLoaderError.unsupportedCompressedFormat(format)
            }
            return .bc7_rgbaUnorm
        case .rgba1010102:
            return .rgb10a2Unorm
        case .rg16Float:
            return .rg16Float
        case .r16Float:
            return .r16Float
        case .rgba16Float, .rgba16Float15:
            return .rgba16Float
        case .r32Float:
            return .r32Float
        case .rgba16Unorm, .rgba16Unorm18:
            return .rgba16Unorm
        case .rgba16Snorm, .rgba16Snorm20:
            return .rgba16Snorm
        }
    }
}
#endif
