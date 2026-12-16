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
        let slot = WPEUserImageSlot(key: "rj1", aspect: nil, pads: false)
        let icon = Self.icon(red: 255, green: 0, blue: 0)

        #expect(store.setIcon(icon, forKey: "rj1"))
        let bound = try #require(store.texture(for: slot))
        #expect(bound.pixelFormat == .rgba8Unorm)
        #expect(store.texture(for: WPEUserImageSlot(key: "rj2", aspect: nil, pads: false)) == nil)

        #expect(!store.setIcon(icon, forKey: "rj1"), "same bytes must not rebuild the texture")
        #expect(store.texture(for: slot) === bound)
        #expect(changes.withLock { $0 } == 1)

        #expect(store.setIcon(nil, forKey: "rj1"))
        #expect(store.texture(for: slot) == nil)
        #expect(changes.withLock { $0 } == 2)
        #expect(!store.setIcon(nil, forKey: "rj1"))
    }

    @Test("A slot aspect that no texture can have is not used")
    func unusableSlotAspects() {
        #expect(WPEUserImageSlot.aspect(of: SIMD2<Float>(1e18, 1)) == nil)
        #expect(WPEUserImageSlot.aspect(of: SIMD2<Float>(1, 1e18)) == nil)
        #expect(WPEUserImageSlot.aspect(of: SIMD2<Float>(.infinity, 1)) == nil)
        #expect(WPEUserImageSlot.aspect(of: SIMD2<Float>(0, 1)) == nil)
        #expect(WPEUserImageSlot.aspect(of: SIMD2<Float>(16, 8)) == 2)
    }

    @Test("An icon whose padding would pass the Metal size limit binds unpadded")
    func oversizedPaddingBindsTheIconAsItIs() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let store = WPEUserShortcutIconStore(device: device)
        store.setIcon(Self.icon(red: 0, green: 255, blue: 255), forKey: "rj1")
        let texture = try #require(store.texture(for: WPEUserImageSlot(key: "rj1", aspect: 0.0001, pads: true)))
        #expect(texture.width == 4 && texture.height == 4)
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
        let texture = try #require(store.texture(for: WPEUserImageSlot(key: "rj1", aspect: nil, pads: false)))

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
