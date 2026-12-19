#if !MAS_BUILD
import AVFoundation
import CoreVideo
import Foundation
@testable import LiveWallpaper
import Metal
import Testing

@MainActor
@Suite("System wallpaper movie writer codec", .serialized, .timeLimit(.minutes(1)))
struct SystemWallpaperMovieWriterCodecTests {
    private static let width = 256
    private static let height = 32
    private static let frameCount = 12

    #if arch(arm64)
    @Test("Apple silicon reports hardware HEVC Main10 encode and decode")
    func appleSiliconProbe() {
        guard #available(macOS 26.0, *) else { return }
        #expect(SystemWallpaperMovieWriter.hardwareEncodesAndDecodesHEVC10(size: CGSize(width: 1920, height: 1080)))
    }

    @Test("A frame larger than the hardware HEVC encoder accepts is not written as HEVC")
    func oversizedFrameProbe() {
        guard #available(macOS 26.0, *) else { return }
        #expect(!SystemWallpaperMovieWriter.hardwareEncodesAndDecodesHEVC10(size: CGSize(width: 16384, height: 16384)),
                "the probe answered for a fixed size instead of the frame being written")
    }
    #endif

    @Test("An HEVC recording whose encoder fails is recorded again as H.264")
    func failedHEVCRetriesAsH264() async throws {
        guard #available(macOS 26.0, *) else { return }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("retry.mov")
        let device = try #require(MTLCreateSystemDefaultDevice())
        var attempts: [Bool] = []

        try await SystemWallpaperMovieWriter.record(
            url: url, size: CGSize(width: Self.width, height: Self.height), framesPerSecond: 15,
            device: device, writesHEVC10: true
        ) { writer in
            attempts.append(writer.writesHEVC10)
            for frame in 0 ..< Self.frameCount {
                let time = writer.writesHEVC10 ? CMTime.zero : CMTime(value: Int64(frame), timescale: 15)
                try await writer.append(at: time) { _ in }
            }
            try await writer.finish(at: CMTime(value: Int64(Self.frameCount), timescale: 15))
        }

        #expect(attempts == [true, false], "the failed HEVC recording was not retried once as H.264")
        let description = try await readBack(url)
        #expect(CMFormatDescriptionGetMediaSubType(description.format) == kCMVideoCodecType_H264)
        #expect(description.decodedFrames == Self.frameCount)
    }

    @Test("A recording that fails outside the encoder is not retried")
    func renderFailureIsNotRetried() async throws {
        guard #available(macOS 26.0, *) else { return }
        struct RenderFailed: Error {}
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let device = try #require(MTLCreateSystemDefaultDevice())
        var attempts = 0

        await #expect(throws: RenderFailed.self) {
            try await SystemWallpaperMovieWriter.record(
                url: directory.appendingPathComponent("render.mov"), size: CGSize(width: Self.width, height: Self.height),
                framesPerSecond: 15, device: device, writesHEVC10: true
            ) { _ in
                attempts += 1
                throw RenderFailed()
            }
        }
        #expect(attempts == 1)
    }

    @Test("Supported hardware writes tagged 10-bit HEVC that decodes to BGRA")
    func hevc10() async throws {
        guard #available(macOS 26.0, *) else { return }
        let description = try await recordGradient(writesHEVC10: true)
        #expect(CMFormatDescriptionGetMediaSubType(description.format) == kCMVideoCodecType_HEVC)
        #expect(extensionValue(description.format, kCMFormatDescriptionExtension_BitsPerComponent) as? Int == 10)
        expectRec709sRGB(description.format)
        #expect(description.decodedFrames == Self.frameCount)
    }

    @Test("Unsupported hardware keeps tagged 8-bit H.264")
    func h264Fallback() async throws {
        guard #available(macOS 26.0, *) else { return }
        let description = try await recordGradient(writesHEVC10: false)
        #expect(CMFormatDescriptionGetMediaSubType(description.format) == kCMVideoCodecType_H264)
        #expect(extensionValue(description.format, kCMFormatDescriptionExtension_BitsPerComponent) == nil)
        expectRec709sRGB(description.format)
        #expect(description.decodedFrames == Self.frameCount)
    }

    @available(macOS 26.0, *)
    private func recordGradient(writesHEVC10: Bool) async throws -> (format: CMFormatDescription, decodedFrames: Int) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("gradient.mov")
        let device = try #require(MTLCreateSystemDefaultDevice())
        let writer = try SystemWallpaperMovieWriter(
            url: url, size: CGSize(width: Self.width, height: Self.height), framesPerSecond: 15, device: device,
            writesHEVC10: writesHEVC10
        )
        for frame in 0 ..< Self.frameCount {
            var pixels = [UInt8](repeating: 255, count: Self.width * Self.height * 4)
            for y in 0 ..< Self.height {
                for x in 0 ..< Self.width {
                    let offset = (y * Self.width + x) * 4
                    let level = UInt8(truncatingIfNeeded: x / 4 + frame)
                    pixels[offset] = level
                    pixels[offset + 1] = level
                    pixels[offset + 2] = level
                }
            }
            try await writer.append(at: CMTime(value: Int64(frame), timescale: 15)) { texture in
                texture.replace(region: MTLRegionMake2D(0, 0, Self.width, Self.height), mipmapLevel: 0,
                                withBytes: pixels, bytesPerRow: Self.width * 4)
            }
        }
        try await writer.finish(at: CMTime(value: Int64(Self.frameCount), timescale: 15))
        return try await readBack(url)
    }

    private func readBack(_ url: URL) async throws -> (format: CMFormatDescription, decodedFrames: Int) {
        let asset = AVURLAsset(url: url)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let format = try #require(try await track.load(.formatDescriptions).first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ])
        reader.add(output)
        #expect(reader.startReading())
        var decoded = 0
        while let sample = output.copyNextSampleBuffer() {
            if let buffer = CMSampleBufferGetImageBuffer(sample) {
                #expect(CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA)
                decoded += 1
            }
        }
        #expect(reader.status == .completed)
        return (format, decoded)
    }

    private func extensionValue(_ format: CMFormatDescription, _ key: CFString) -> Any? {
        CMFormatDescriptionGetExtension(format, extensionKey: key)
    }

    private func expectRec709sRGB(_ format: CMFormatDescription) {
        #expect(extensionValue(format, kCMFormatDescriptionExtension_ColorPrimaries) as? String
            == kCMFormatDescriptionColorPrimaries_ITU_R_709_2 as String)
        #expect(extensionValue(format, kCMFormatDescriptionExtension_TransferFunction) as? String
            == kCMFormatDescriptionTransferFunction_sRGB as String)
        #expect(extensionValue(format, kCMFormatDescriptionExtension_YCbCrMatrix) as? String
            == kCMFormatDescriptionYCbCrMatrix_ITU_R_709_2 as String)
    }
}
#endif
