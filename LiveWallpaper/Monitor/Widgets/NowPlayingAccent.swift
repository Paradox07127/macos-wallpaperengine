#if !MAS_BUILD
import CoreGraphics
import CryptoKit
import ImageIO
import SwiftUI

// MARK: - Accent extraction (pure)

/// Dominant-color result in display sRGB.
struct NowPlayingAccentColor: Equatable, Sendable {
    var red: Double
    var green: Double
    var blue: Double

    var color: Color { Color(.sRGB, red: red, green: green, blue: blue) }
}

enum NowPlayingAccent {
    /// Downsample → saturation-weighted hue histogram → readability floor.
    /// Returns nil for effectively monochrome artwork (caller falls back).
    nonisolated static func dominantColor(in data: Data) -> NowPlayingAccentColor? {
        guard let pixels = downsampledRGBA(data, side: 32) else { return nil }

        let bucketCount = 12
        var weight = [Double](repeating: 0, count: bucketCount)
        var sumR = [Double](repeating: 0, count: bucketCount)
        var sumG = [Double](repeating: 0, count: bucketCount)
        var sumB = [Double](repeating: 0, count: bucketCount)
        var pixelCount = 0.0

        for i in stride(from: 0, to: pixels.count, by: 4) {
            let r = Double(pixels[i]) / 255
            let g = Double(pixels[i + 1]) / 255
            let b = Double(pixels[i + 2]) / 255
            pixelCount += 1
            let v = max(r, g, b)
            let delta = v - min(r, g, b)
            guard v > 0.08, delta > 0.001 else { continue }  // black / pure gray carry no hue
            let s = delta / v
            let bucket = Int(hue(r: r, g: g, b: b, v: v, delta: delta) / 360 * Double(bucketCount)) % bucketCount
            // Saturation-weighted so vivid regions beat large washed-out ones.
            let w = s * s * (0.25 + 0.75 * v)
            weight[bucket] += w
            sumR[bucket] += r * w
            sumG[bucket] += g * w
            sumB[bucket] += b * w
        }

        guard pixelCount > 0,
              let best = weight.indices.max(by: { weight[$0] < weight[$1] }),
              weight[best] > pixelCount * 0.015   // grayscale art: no bucket accumulates weight
        else { return nil }

        var r = sumR[best] / weight[best]
        var g = sumG[best] / weight[best]
        var b = sumB[best] / weight[best]

        // Readability floor against arbitrary wallpapers: lift dark picks.
        let brightness = max(r, g, b)
        if brightness < 0.55, brightness > 0 {
            let lift = 0.55 / brightness
            r = min(r * lift, 1)
            g = min(g * lift, 1)
            b = min(b * lift, 1)
        }
        return NowPlayingAccentColor(red: r, green: g, blue: b)
    }

    private nonisolated static func hue(r: Double, g: Double, b: Double, v: Double, delta: Double) -> Double {
        var h: Double
        if v == r { h = (g - b) / delta }
        else if v == g { h = 2 + (b - r) / delta }
        else { h = 4 + (r - g) / delta }
        h *= 60
        if h < 0 { h += 360 }
        return h.isFinite ? min(h, 359.999) : 0
    }

    private nonisolated static func downsampledRGBA(_ data: Data, side: Int) -> [UInt8]? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: side
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }

        let w = min(image.width, side), h = min(image.height, side)
        guard w > 0, h > 0 else { return nil }
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let drawn = pixels.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(
                data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return drawn ? pixels : nil
    }
}

@MainActor
extension NowPlayingAccent {
    static let store = NowPlayingArtworkCache(capacity: 16, cachesMisses: true, derive: dominantColor(in:))
}

@MainActor
final class NowPlayingArtworkCache<Value: Sendable> {
    private let capacity: Int
    private let cachesMisses: Bool
    private let derive: @Sendable (Data) -> Value?
    private var cache: [String: (digest: SHA256.Digest, value: Value?)] = [:]
    private var order: [String] = []
    private var inFlight: [String: (digest: SHA256.Digest, task: Task<Value?, Never>)] = [:]

    init(capacity: Int, cachesMisses: Bool, derive: @escaping @Sendable (Data) -> Value?) {
        self.capacity = capacity
        self.cachesMisses = cachesMisses
        self.derive = derive
    }

    func cached(for key: String, digest: SHA256.Digest) -> Value? {
        guard let hit = cache[key], hit.digest == digest else { return nil }
        return hit.value
    }

    func value(for key: String, artwork: MonitorNowPlayingArtwork) async -> Value? {
        let digest = artwork.digest
        if let hit = cache[key], hit.digest == digest {
            return hit.value
        }
        if let pending = inFlight[key], pending.digest == digest {
            return await pending.task.value
        }
        let task = Task.detached(priority: .utility) { [derive] in derive(artwork.data) }
        inFlight[key] = (digest, task)
        let value = await task.value
        if inFlight[key]?.digest == digest {
            inFlight[key] = nil
            if value != nil || cachesMisses {
                store(value, for: key, digest: digest)
            }
        }
        return value
    }

    private func store(_ value: Value?, for key: String, digest: SHA256.Digest) {
        if cache[key] == nil {
            order.append(key)
        }
        cache[key] = (digest, value)
        while order.count > capacity {
            cache.removeValue(forKey: order.removeFirst())
        }
    }
}
#endif
