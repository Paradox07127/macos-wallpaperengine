#if !LITE_BUILD
import AppKit
import LiveWallpaperCore
import Metal
import MetalPerformanceShaders
import os

/// Reads the renderer's offscreen `MTLTexture` back into an `NSImage` on a utility-QoS queue.
final class WPEMetalTextureSnapshotter: Sendable {
    static let shared = WPEMetalTextureSnapshotter()

    /// MTLTexture lacks the Sendable annotation; producers vend it after its GPU writes complete and readback only reads it.
    struct SnapshotSource: @unchecked Sendable {
        let texture: MTLTexture
        let colorTransfer: WPEPresentColorTransfer

        init(texture: MTLTexture, colorTransfer: WPEPresentColorTransfer = .authored) {
            self.texture = texture
            self.colorTransfer = colorTransfer
        }
    }

    private let queue: DispatchQueue

    init(label: String = "com.livewallpaper.wpe-metal.snapshot-readback") {
        self.queue = DispatchQueue(label: label, qos: .utility)
    }

    /// Posters render at pane size, so a 4K rgba16Float readback is waste; GPU-scale to this max dimension before `getBytes`.
    static let posterMaxDimension = 1440

    /// Full-resolution diagnostic readback and format validation.
    func snapshot(from texture: MTLTexture) -> NSImage? {
        Self.makeImage(from: texture, colorTransfer: .authored, maxDimension: nil)
    }

    /// Poster path (`SceneRenderer+LivePoster`): downsampled before readback.
    func snapshotAsync(from source: SnapshotSource) async -> NSImage? {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(
                    returning: Self.makeImage(
                        from: source.texture, colorTransfer: source.colorTransfer,
                        maxDimension: Self.posterMaxDimension
                    )
                )
            }
        }
    }

    private static func makeImage(
        from texture: MTLTexture, colorTransfer: WPEPresentColorTransfer, maxDimension: Int?
    ) -> NSImage? {
        guard texture.width > 0, texture.height > 0 else {
            return nil
        }

        var texture = texture
        if let maxDimension,
           max(texture.width, texture.height) > maxDimension,
           // The existing MPS path filters sRGB storage through a raw UNORM
           // view. Keep linear sRGB sources full-size rather than averaging
           // their encoded storage values before the linear readback.
           !(colorTransfer == .linear && isSRGBStorage(texture.pixelFormat)),
           let scaled = downsampleOnGPU(texture, maxDimension: maxDimension) {
            texture = scaled
        }
        // Output ring is `.private`; `getBytes` needs a CPU-visible staging copy.
        guard let readable = stagedForCPURead(texture) else {
            Logger.warning(
                "[snapshot] CPU staging blit failed (\(texture.width)x\(texture.height), storageMode=\(texture.storageMode.rawValue)) — no poster",
                category: .wpeRender
            )
            return nil
        }
        texture = readable

        if colorTransfer == .linear {
            return makeLinearImage(from: texture)
        }

        let bytes: [UInt8]
        switch texture.pixelFormat {
        case .rgba8Unorm, .rgba8Unorm_srgb:
            bytes = readRGBA8(texture)
        case .bgra8Unorm, .bgra8Unorm_srgb:
            var swizzled = readRGBA8(texture)
            for index in stride(from: 0, to: swizzled.count, by: 4) {
                swizzled.swapAt(index, index + 2)
            }
            bytes = swizzled
        case .rgba16Float:
            // Encoded HDR work texture: mirror terminal combine_hdr and the SDR attachment transfer.
            bytes = convertAuthoredHDRToSRGB8(texture)
        default:
            Logger.warning(
                "[snapshot] unsupported pixel format \(texture.pixelFormat.rawValue) (\(texture.width)x\(texture.height)) — no poster",
                category: .wpeRender
            )
            return nil
        }

        let bytesPerRow = texture.width * 4
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else {
            return nil
        }
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)

        guard let cgImage = CGImage(
            width: texture.width,
            height: texture.height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        ) else {
            return nil
        }

        return NSImage(
            cgImage: cgImage,
            size: CGSize(width: texture.width, height: texture.height)
        )
    }

    /// Raw snapshots retain source alpha. Unlike terminal present/capture,
    /// this API does not make the content opaque. Linear RGB stays linear and
    /// extended; a float texture alone never opts into the authored HDR transfer.
    private static func makeLinearImage(from texture: MTLTexture) -> NSImage? {
        let componentCount = texture.width * texture.height * 4
        var components: [Float]
        switch texture.pixelFormat {
        case .rgba16Float:
            var halves = [UInt16](repeating: 0, count: componentCount)
            texture.getBytes(
                &halves, bytesPerRow: texture.width * 8,
                from: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0
            )
            components = halves.map { Float(Float16(bitPattern: $0)) }
        case .rgba32Float:
            components = [Float](repeating: 0, count: componentCount)
            texture.getBytes(
                &components, bytesPerRow: texture.width * 16,
                from: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0
            )
        case .rgba8Unorm, .rgba8Unorm_srgb, .bgra8Unorm, .bgra8Unorm_srgb:
            var bytes = readRGBA8(texture)
            if texture.pixelFormat == .bgra8Unorm || texture.pixelFormat == .bgra8Unorm_srgb {
                for index in stride(from: 0, to: bytes.count, by: 4) {
                    bytes.swapAt(index, index + 2)
                }
            }
            components = bytes.map { Float($0) / 255 }
            if isSRGBStorage(texture.pixelFormat) {
                // getBytes reads storage, while Metal sampling decodes sRGB
                // RGB. Reproduce that format operation, without the authored
                // HDR multiplier or clamp. Alpha has no sRGB transfer.
                for pixel in stride(from: 0, to: components.count, by: 4) {
                    for channel in 0 ..< 3 {
                        let encoded = components[pixel + channel]
                        components[pixel + channel] = encoded <= 0.04045
                            ? encoded / 12.92 : pow((encoded + 0.055) / 1.055, 2.4)
                    }
                }
            }
        default:
            Logger.warning(
                "[snapshot] unsupported linear pixel format \(texture.pixelFormat.rawValue) — no poster",
                category: .wpeRender
            )
            return nil
        }
        guard let colorSpace = CGColorSpace(name: CGColorSpace.extendedLinearSRGB),
              let provider = components.withUnsafeBytes({ CGDataProvider(data: Data($0) as CFData) }) else {
            return nil
        }
        let bitmapInfo: CGBitmapInfo = [
            .floatComponents, .byteOrder32Little,
            CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        ]
        guard let image = CGImage(
            width: texture.width, height: texture.height,
            bitsPerComponent: 32, bitsPerPixel: 128, bytesPerRow: texture.width * 16,
            space: colorSpace, bitmapInfo: bitmapInfo, provider: provider,
            decode: nil, shouldInterpolate: true, intent: .defaultIntent
        ) else { return nil }
        return NSImage(cgImage: image, size: CGSize(width: texture.width, height: texture.height))
    }

    private static func isSRGBStorage(_ format: MTLPixelFormat) -> Bool {
        format == .rgba8Unorm_srgb || format == .bgra8Unorm_srgb
    }

    /// Bilinear-scales on GPU so the CPU readback and conversion touch a pane-sized frame instead of the full render target; returns nil on any failure so the caller falls back to the full-resolution readback.
    /// sRGB variants are scaled through non-sRGB views (raw encoded bytes): sRGB stores are not writable on every Mac GPU family, and the downstream switch reads raw bytes as sRGB-encoded either way.
    private static func downsampleOnGPU(_ texture: MTLTexture, maxDimension: Int) -> MTLTexture? {
        let device = texture.device
        guard MPSSupportsMTLDevice(device) else { return nil }

        let workingFormat: MTLPixelFormat
        switch texture.pixelFormat {
        case .rgba8Unorm_srgb: workingFormat = .rgba8Unorm
        case .bgra8Unorm_srgb: workingFormat = .bgra8Unorm
        default: workingFormat = texture.pixelFormat
        }
        let source: MTLTexture
        if workingFormat == texture.pixelFormat {
            source = texture
        } else if let view = texture.makeTextureView(pixelFormat: workingFormat) {
            source = view
        } else {
            // Apple documents `.pixelFormatView` as required for a differing-format view. Adding that usage flag on the output pool can cost lossless compression, so the spec-legal degradation is this nil (full-resolution readback).
            return nil
        }

        let scale = Double(maxDimension) / Double(max(texture.width, texture.height))
        let width = max(1, Int((Double(texture.width) * scale).rounded()))
        let height = max(1, Int((Double(texture.height) * scale).rounded()))

        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: workingFormat,
            width: width,
            height: height,
            mipmapped: false
        )
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = device.hasUnifiedMemory ? .shared : .managed
        guard let destination = device.makeTexture(descriptor: descriptor),
              let commandQueue = commandQueue(for: device),
              let commandBuffer = commandQueue.makeCommandBuffer() else {
            return nil
        }
        destination.label = "WPE Metal poster downsample"

        var transform = MPSScaleTransform(
            scaleX: Double(width) / Double(texture.width),
            scaleY: Double(height) / Double(texture.height),
            translateX: 0,
            translateY: 0
        )
        let kernel = MPSImageBilinearScale(device: device)
        withUnsafePointer(to: &transform) { pointer in
            kernel.scaleTransform = pointer
            kernel.encode(
                commandBuffer: commandBuffer,
                sourceTexture: source,
                destinationTexture: destination
            )
        }
        if destination.storageMode == .managed, let blit = commandBuffer.makeBlitCommandEncoder() {
            blit.synchronize(resource: destination)
            blit.endEncoding()
        }
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        guard commandBuffer.status == .completed else { return nil }
        return destination
    }

    private static let downsampleQueues =
        OSAllocatedUnfairLock<[ObjectIdentifier: MTLCommandQueue]>(initialState: [:])

    #if DEBUG
    static let downsampleQueueCreationsForTesting = OSAllocatedUnfairLock<Int>(initialState: 0)
    #endif

    static func commandQueue(for device: MTLDevice) -> MTLCommandQueue? {
        downsampleQueues.withLock { cache in
            let key = ObjectIdentifier(device)
            if let cached = cache[key] { return cached }
            // Count and cache only a real queue: assigning nil to the subscript
            // would erase the key, so a failed creation must not pretend to be
            // a cache entry (and must not inflate the creation seam).
            guard let queue = device.makeCommandQueue() else { return nil }
            #if DEBUG
            downsampleQueueCreationsForTesting.withLock { $0 += 1 }
            #endif
            queue.label = "com.livewallpaper.wpe-metal.poster-downsample"
            cache[key] = queue
            return queue
        }
    }

    /// CPU-visible copy of a `.private` texture for `getBytes` / debug decode.
    static func stagedForCPURead(_ texture: MTLTexture) -> MTLTexture? {
        if texture.storageMode == .shared { return texture }
        let device = texture.device
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: texture.pixelFormat,
            width: texture.width,
            height: texture.height,
            mipmapped: false
        )
        descriptor.usage = [.shaderRead] // debug PNG decode samples this copy
        descriptor.storageMode = device.hasUnifiedMemory ? .shared : .managed
        guard let staging = device.makeTexture(descriptor: descriptor),
              let commandQueue = commandQueue(for: device),
              let commandBuffer = commandQueue.makeCommandBuffer(),
              let blit = commandBuffer.makeBlitCommandEncoder() else {
            return nil
        }
        staging.label = "WPE Metal CPU readback staging"
        blit.copy(from: texture, to: staging)
        if staging.storageMode == .managed {
            blit.synchronize(resource: staging)
        }
        blit.endEncoding()
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        guard commandBuffer.status == .completed else { return nil }
        return staging
    }

    private static func readRGBA8(_ texture: MTLTexture) -> [UInt8] {
        let bytesPerRow = texture.width * 4
        var bytes = [UInt8](repeating: 0, count: bytesPerRow * texture.height)
        texture.getBytes(
            &bytes,
            bytesPerRow: bytesPerRow,
            from: MTLRegionMake2D(0, 0, texture.width, texture.height),
            mipmapLevel: 0
        )
        return bytes
    }

    /// Internal (not private): the renderer's DEBUG PNG dump path reuses it — the
    /// sampling fallback there renders float targets black.
    static func convertAuthoredHDRToSRGB8(_ texture: MTLTexture) -> [UInt8] {
        let pixelCount = texture.width * texture.height
        var halves = [UInt16](repeating: 0, count: pixelCount * 4)
        texture.getBytes(
            &halves,
            bytesPerRow: texture.width * 8,
            from: MTLRegionMake2D(0, 0, texture.width, texture.height),
            mipmapLevel: 0
        )
        var out = [UInt8](repeating: 0, count: pixelCount * 4)
        for pixel in 0..<pixelCount {
            let base = pixel * 4
            for channel in 0..<3 {
                let number = Float(Float16(bitPattern: halves[base + channel]))
                let positive = number.isFinite ? max(number, 0) : 0
                let decoded = positive <= 0.04045 ? positive / 12.92 : pow((positive + 0.055) / 1.055, 2.4)
                let linear = clampedUnit(min(decoded, 1) * 3)
                out[base + channel] = UInt8(sRGBEncode(linear) * 255 + 0.5)
            }
            let alpha = clampedUnit(Float(Float16(bitPattern: halves[base + 3])))
            out[base + 3] = UInt8(alpha * 255 + 0.5)
        }
        return out
    }

    /// NaN-safe clamp: a NaN texel would trap the UInt8 conversion.
    private static func clampedUnit(_ value: Float) -> Float {
        value.isFinite ? min(max(value, 0), 1) : 0
    }

    private static func sRGBEncode(_ linear: Float) -> Float {
        linear <= 0.0031308 ? linear * 12.92 : 1.055 * pow(linear, 1 / 2.4) - 0.055
    }
}

#endif
