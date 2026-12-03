#if !MAS_BUILD
import AVFoundation
import CoreVideo
import Foundation
import Metal
import VideoToolbox

/// One frame in flight: the GPU finishes before the encoder receives its pooled buffer.
@available(macOS 26.0, *)
@MainActor
final class SystemWallpaperMovieWriter {
    enum Failure: Error { case bufferUnavailable, encoderFailed }

    let size: CGSize
    private let writer: AVAssetWriter
    private let receiver: AVAssetWriterInput.PixelBufferReceiver
    private let pool: SystemWallpaperFramePool

    /// The lock-screen extension decodes these files itself, so both directions must be in hardware.
    nonisolated static let hardwareEncodesAndDecodesHEVC10: Bool = {
        guard VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC) else { return false }
        var properties: CFDictionary?
        // The probe size only selects the encoder; each writer sets its own output size.
        guard VTCopySupportedPropertyDictionaryForEncoder(
            width: 1920, height: 1080, codecType: kCMVideoCodecType_HEVC,
            encoderSpecification: [kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true] as CFDictionary,
            encoderIDOut: nil, supportedPropertiesOut: &properties
        ) == noErr else { return false }
        let profiles = (properties as? [String: Any])?[kVTCompressionPropertyKey_ProfileLevel as String] as? [String: Any]
        let values = profiles?[kVTPropertySupportedValueListKey as String] as? [String] ?? []
        return values.contains(kVTProfileLevel_HEVC_Main10_AutoLevel as String)
    }()

    init(url: URL, size: CGSize, framesPerSecond: Int, device: any MTLDevice,
         writesHEVC10: Bool = hardwareEncodesAndDecodesHEVC10) throws {
        self.size = size
        writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let bitsPerSecond = Int(size.width * size.height * 6)
        var compression: [String: Any] = [
            AVVideoExpectedSourceFrameRateKey: framesPerSecond,
            AVVideoMaxKeyFrameIntervalKey: framesPerSecond,
            AVVideoAllowFrameReorderingKey: false,
        ]
        if writesHEVC10 {
            // The encoder converts the BGRA source to 10-bit 4:2:0 for this profile.
            compression[AVVideoProfileLevelKey] = kVTProfileLevel_HEVC_Main10_AutoLevel as String
            compression[AVVideoQualityKey] = 0.75
            // [bytes, seconds]: quality picks the rate, capped at the H.264 average bitrate.
            compression[kVTCompressionPropertyKey_DataRateLimits as String] = [bitsPerSecond / 8, 1]
        } else {
            compression[AVVideoAverageBitRateKey] = bitsPerSecond
        }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: writesHEVC10 ? AVVideoCodecType.hevc : AVVideoCodecType.h264,
            AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height),
            AVVideoCompressionPropertiesKey: compression,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_IEC_sRGB,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
        ])
        input.expectsMediaDataInRealTime = true
        receiver = writer.inputPixelBufferReceiver(for: input, pixelBufferAttributes: nil)
        pool = try SystemWallpaperFramePool(size: size, device: device)
        guard writer.startWriting() else { throw writer.error ?? Failure.encoderFailed }
        writer.startSession(atSourceTime: .zero)
    }

    /// The cache wrapper stays alive until `render` has completed all GPU writes.
    func append(at time: CMTime, render: @MainActor (any MTLTexture) async throws -> Void) async throws {
        try Task.checkCancellation()
        let frame = try await pool.nextFrame()
        try await render(frame.texture)
        try Task.checkCancellation()
        // Ownership transfers only after GPU completion; this buffer is never mutated again.
        nonisolated(unsafe) let completedBuffer = frame.buffer
        try await withTaskCancellationHandler(operation: {
            try await receiver.append(CVReadOnlyPixelBuffer(unsafeBuffer: completedBuffer), with: time)
        }, onCancel: { Task { @MainActor [weak self] in self?.cancel() } })
        withExtendedLifetime(frame.cachedTexture) {}
    }

    func finish(at time: CMTime) async throws {
        try Task.checkCancellation()
        writer.endSession(atSourceTime: time)
        receiver.finish()
        await withTaskCancellationHandler(operation: { await writer.finishWriting() },
                                          onCancel: { Task { @MainActor [weak self] in self?.cancel() } })
        try Task.checkCancellation()
        guard writer.status == .completed else { throw writer.error ?? Failure.encoderFailed }
    }

    func cancel() {
        writer.cancelWriting()
    }
}
#endif
