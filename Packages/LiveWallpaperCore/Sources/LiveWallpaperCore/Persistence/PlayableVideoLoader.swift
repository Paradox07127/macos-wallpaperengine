import AVFoundation
import CoreMedia
import Foundation
import VideoToolbox

public protocol PlayableVideoLoading: Sendable {
    func validatePlayableVideo(at url: URL) async throws
}

public struct PlayableVideoLoader: PlayableVideoLoading, Sendable {
    public init() {}

    public func validatePlayableVideo(at url: URL) async throws {
        try await Self.validatePlayableVideo(at: url)
    }

    public static func validatePlayableVideo(at url: URL) async throws {
        let didStartScope = url.startAccessingSecurityScopedResource()
        defer {
            if didStartScope {
                url.stopAccessingSecurityScopedResource()
            }
        }

        try await validatePlayableVideo(asset: AVURLAsset(url: url))
    }

    /// Packaged-video path: custom-scheme asset (no plain file URL); caller owns loader delegate.
    public static func validatePlayableVideo(asset: AVURLAsset) async throws {
        let isPlayable = try await asset.load(.isPlayable)

        guard isPlayable else {
            throw NSError(domain: "PlayableVideoLoader", code: 404, userInfo: [
                NSLocalizedDescriptionKey: "The selected video is not playable."
            ])
        }
    }

    public static func detectFormat(
        at url: URL,
        hardwareDecodes: @Sendable (CMVideoCodecType) -> Bool = { VTIsHardwareDecodeSupported($0) }
    ) async throws -> VideoFormatInfo {
        let didStartScope = url.startAccessingSecurityScopedResource()
        defer {
            if didStartScope {
                url.stopAccessingSecurityScopedResource()
            }
        }

        return try await detectFormat(asset: AVURLAsset(url: url), hardwareDecodes: hardwareDecodes)
    }

    /// See `validatePlayableVideo(asset:)` for why packaged videos need this.
    public static func detectFormat(
        asset: AVURLAsset,
        hardwareDecodes: @Sendable (CMVideoCodecType) -> Bool = { VTIsHardwareDecodeSupported($0) }
    ) async throws -> VideoFormatInfo {
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        guard let track = videoTracks.first else {
            return VideoFormatInfo()
        }

        let (descs, size, transform, frameRate) = try await track.load(
            .formatDescriptions, .naturalSize, .preferredTransform, .nominalFrameRate
        )

        let codecType = descs.first.map { CMFormatDescriptionGetMediaSubType($0) }
        let codec = codecType.map(\.fourCharString)
        let transfer = descs.first.flatMap { transferFunction(of: $0) }
        let isHDR = transfer.map { $0 == "PQ" || $0 == "HLG" } ?? false

        let displaySize = size.applying(transform)
        let displayResolution = CGSize(width: abs(displaySize.width), height: abs(displaySize.height))

        return VideoFormatInfo(
            codecFourCC: codec,
            isHDR: isHDR,
            resolution: displayResolution.width > 0 ? displayResolution : nil,
            frameRate: frameRate > 0 ? Double(frameRate) : nil,
            isHardwareDecodable: codecType.map(hardwareDecodes) ?? true
        )
    }

    /// Returns "PQ", "HLG", or nil for SDR / non-HDR transfer functions.
    private static func transferFunction(of description: CMFormatDescription) -> String? {
        let extensions = CMFormatDescriptionGetExtensions(description) as? [CFString: Any]
        guard let raw = extensions?[kCMFormatDescriptionExtension_TransferFunction] as? String else {
            return nil
        }
        if raw == kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String { return "PQ" }
        if raw == kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String { return "HLG" }
        return nil
    }
}

private extension FourCharCode {
    var fourCharString: String {
        let bytes: [UInt8] = [
            UInt8((self >> 24) & 0xff),
            UInt8((self >> 16) & 0xff),
            UInt8((self >> 8) & 0xff),
            UInt8(self & 0xff),
        ]
        return String(bytes: bytes, encoding: .ascii)?.trimmingCharacters(in: .whitespaces) ?? ""
    }
}
