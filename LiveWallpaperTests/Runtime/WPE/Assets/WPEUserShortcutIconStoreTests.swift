#if !LITE_BUILD
import CoreGraphics
import Foundation
@testable import LiveWallpaper
import LiveWallpaperProWPE
import Metal
import os
import Testing

@Suite("WPE usershortcut icon slots", .serialized)
@MainActor
struct WPEUserShortcutIconStoreTests {
    // MARK: - Store

    @Test("setIcon binds an rgba8Unorm texture, nil restores the authored one, identical bytes change nothing")
    func setIconSubstitutesAndDeduplicates() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let store = WPEUserShortcutIconStore(device: device)
        let changes = OSAllocatedUnfairLock(initialState: 0)
        store.onChange = { changes.withLock { $0 += 1 } }
        let authored = try Self.solidTexture(device, red: 0, green: 0, blue: 255)
        let declarations = [0: "rj1"]
        let icon = Self.icon(red: 255, green: 0, blue: 0)

        #expect(store.setIcon(icon, forKey: "rj1"))
        let bound = try #require(store.substituting(authored, slot: 0, declarations: declarations))
        #expect(bound !== authored)
        #expect(bound.pixelFormat == .rgba8Unorm)
        #expect(store.substituting(authored, slot: 1, declarations: declarations) === authored)

        #expect(!store.setIcon(icon, forKey: "rj1"), "same bytes must not rebuild the texture")
        #expect(store.substituting(authored, slot: 0, declarations: declarations) === bound)
        #expect(changes.withLock { $0 } == 1)

        #expect(store.setIcon(nil, forKey: "rj1"))
        #expect(store.substituting(authored, slot: 0, declarations: declarations) === authored)
        #expect(changes.withLock { $0 } == 2)
        #expect(!store.setIcon(nil, forKey: "rj1"))
    }

    #if DEBUG
    @Test("A transparent icon samples on the GPU as straight RGBA")
    func transparentIconPreservesStraightAlpha() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let queue = try #require(device.makeCommandQueue())
        // Premultiplied source pixels: straight RGB is (192,128,64) at alpha 128.
        let pixel: [UInt8] = [96, 64, 32, 128]
        let source = try Self.premultipliedImage(rgba: (0 ..< 8 * 8).flatMap { _ in pixel }, edge: 8)
        let image = try #require(UserShortcutIconRenderer.rasterize(source))
        let store = WPEUserShortcutIconStore(device: device)
        store.setIcon(image, forKey: "rj1")
        let texture = try #require(store.substituting(nil, slot: 0, declarations: [0: "rj1"]))

        let center = image.width / 2
        let probe = try WPEOraclePixelProbe.sample(
            texture: texture, coordinates: [[center, center]], commandQueue: queue
        )
        let samples = try #require(probe["samples"] as? [[String: Any]])
        let sample = try #require(samples.first?["storageRGBA"] as? [Double])
        let expected = [192.0, 128, 64, 128].map { $0 / 255 }
        #expect(zip(sample, expected).allSatisfy { abs($0 - $1) <= 2.0 / 255 },
                "icon must not publish premultiplied RGB as a straight image: \(sample)")
    }
    #endif

    // MARK: - Fixtures

    static func icon(red: UInt8, green: UInt8, blue: UInt8) -> WPEUserShortcutIconImage {
        WPEUserShortcutIconImage(rgba: (0 ..< 4 * 4).flatMap { _ in [red, green, blue, 255] }, width: 4, height: 4)
    }

    private static func solidTexture(_ device: MTLDevice, red: UInt8, green: UInt8, blue: UInt8) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm_srgb, width: 4, height: 4, mipmapped: false
        )
        descriptor.usage = .shaderRead
        let texture = try #require(device.makeTexture(descriptor: descriptor))
        let bytes: [UInt8] = (0 ..< 4 * 4).flatMap { _ in [red, green, blue, 255] }
        texture.replace(region: MTLRegionMake2D(0, 0, 4, 4), mipmapLevel: 0, withBytes: bytes, bytesPerRow: 4 * 4)
        return texture
    }

    private static func premultipliedImage(rgba: [UInt8], edge: Int) throws -> CGImage {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let provider = try #require(CGDataProvider(data: Data(rgba) as CFData))
        return try #require(CGImage(
            width: edge, height: edge, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: edge * 4, space: space,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        ))
    }

}
#endif
