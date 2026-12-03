import AVFoundation
import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import Testing

@Suite("Video hardware decode notice")
@MainActor
struct VideoHardwareDecodeTests {
    @Test func h264DecodesInHardware() async throws {
        let url = try await Self.writeH264Video()
        defer { try? FileManager.default.removeItem(at: url) }

        let format = try await PlayableVideoLoader.detectFormat(at: url)

        #expect(format.codecFourCC == "avc1")
        #expect(format.isHardwareDecodable)
        #expect(!DetailFacts.video(format: format, fileSize: nil).contains { $0.isWarning })
        #expect(await LibraryImporter.softwareDecodeNotice(for: [url]) == nil)
    }

    @Test func codecWithoutHardwareDecoderGetsNotice() async throws {
        let url = try await Self.writeH264Video()
        defer { try? FileManager.default.removeItem(at: url) }

        let format = try await PlayableVideoLoader.detectFormat(at: url, hardwareDecodes: { _ in false })
        let notice = await LibraryImporter.softwareDecodeNotice(for: [url], hardwareDecodes: { _ in false })

        #expect(!format.isHardwareDecodable)
        #expect(DetailFacts.video(format: format, fileSize: nil).contains { $0.isWarning })
        #expect(notice?.contains(url.lastPathComponent) == true)
    }

    @Test func fileWithoutVideoTrackGetsNoNotice() async throws {
        let url = try Self.writeAudioOnlyMP4()
        defer { try? FileManager.default.removeItem(at: url) }

        let format = try await PlayableVideoLoader.detectFormat(at: url, hardwareDecodes: { _ in false })
        let notice = await LibraryImporter.softwareDecodeNotice(for: [url], hardwareDecodes: { _ in false })

        #expect(format.isHardwareDecodable)
        #expect(!DetailFacts.video(format: format, fileSize: nil).contains { $0.isWarning })
        #expect(notice == nil)
    }

    private static func writeAudioOnlyMP4() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("audio-only-\(UUID().uuidString).mp4")
        let file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 44100,
            AVNumberOfChannelsKey: 1,
        ])
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 44100))
        buffer.frameLength = 44100
        try file.write(from: buffer)
        return url
    }

    private static func writeH264Video() async throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("h264-\(UUID().uuidString).mp4")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: 64,
            AVVideoHeightKey: 64,
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 64,
            kCVPixelBufferHeightKey as String: 64,
        ])
        writer.add(input)
        #expect(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for index in 0 ..< 4 {
            while !input.isReadyForMoreMediaData {
                await Task.yield()
            }
            var pixelBuffer: CVPixelBuffer?
            CVPixelBufferCreate(kCFAllocatorDefault, 64, 64, kCVPixelFormatType_32BGRA, nil, &pixelBuffer)
            let buffer = try #require(pixelBuffer)
            #expect(adaptor.append(buffer, withPresentationTime: CMTime(value: Int64(index), timescale: 24)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        #expect(writer.status == .completed)
        return url
    }
}
