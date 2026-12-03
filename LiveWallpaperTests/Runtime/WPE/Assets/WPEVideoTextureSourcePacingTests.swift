import AVFoundation
import CoreMedia
import CoreVideo
import CryptoKit
import Foundation
import Metal
import os
import Testing
@testable import LiveWallpaper

@MainActor
@Suite("WPEVideoTextureSource pacing", .serialized)
struct WPEVideoTextureSourcePacingTests {
    @Test("AVPlayer-backed source publishes a frame within a bounded wall-clock window")
    func publishesFrameWithinBoundedDelay() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let videoURL = try await SyntheticVideoFixture.writeMP4(
            durationSeconds: 1.0,
            frameRate: 24
        )
        defer { try? FileManager.default.removeItem(at: videoURL) }

        let source = try WPEVideoTextureSource(device: device, videoURL: videoURL)
        defer { source.invalidate() }
        source.applyPerformanceProfile(.quality)

        let texture = try await pollForTexture(from: source, timeout: 2.0)
        try #require(texture != nil, "AVPlayer-backed source must produce a frame within 2s")
        let format = try #require(texture?.pixelFormat)
        #expect(format == .bgra8Unorm_srgb || format == .bgra8Unorm,
                "Frames are BGRA8; the sRGB variant is preferred to match the pipeline's output attachment")
    }

    @Test("invalidate() keeps the player alive until the chunks it was served are released", .timeLimit(.minutes(1)))
    func invalidateDefersPlayerReleaseUntilServedChunksDrain() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let videoURL = try await SyntheticVideoFixture.writeMP4(durationSeconds: 1.0, frameRate: 24)
        defer { try? FileManager.default.removeItem(at: videoURL) }

        weak var player: AVQueuePlayer?
        var heldChunk: Data?
        do {
            let source = try WPEVideoTextureSource(device: device, videoURL: videoURL)
            let loader = try #require(source.inMemoryAssetLoaderForTesting)
            player = source.playerForTesting
            _ = loader.serve(range: 0 ..< 256, isCancelled: { false }, respond: { heldChunk = $0 })
            source.invalidate()
        }
        try await Task.sleep(for: .milliseconds(200))
        #expect(player != nil, "The player was released while a served chunk was still held")
        #expect(heldChunk?.count == 256)

        heldChunk = nil
        let deadline = Date().addingTimeInterval(5)
        while player != nil, Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(player == nil, "The player outlived the release of every served chunk")
    }

    @Test("A script play received while policy-suspended waits for policy resume")
    func scriptPlayCannotBypassPolicySuspend() async throws {
        try await withScriptVideo { source in
            source.applyPerformanceProfile(.suspended)
            source.scriptPlay()
            try await requireFrozenPlayhead(source)
            #expect(source.currentPlayheadSeconds < 0.05)
            source.applyPerformanceProfile(.quality)
            try await requirePlayheadAdvance(source, after: 0)
        }
    }

    @Test("Script stop while suspended rewinds and stays stopped after resume")
    func scriptStopSurvivesPolicyResume() async throws {
        try await withScriptVideo { source in
            source.scriptPlay()
            try await requirePlayheadAdvance(source, after: 0)
            source.applyPerformanceProfile(.suspended)
            source.scriptStop()
            try await Task.sleep(for: .milliseconds(150))
            source.applyPerformanceProfile(.quality)
            try await requireFrozenPlayhead(source)
            #expect(source.currentPlayheadSeconds < 0.1)
        }
    }

    @Test("Warm paused seek and stop retain the previously supplied texture")
    func pausedTransportRetainsPresentation() async throws {
        try await withScriptVideo { source in
            source.scriptPlay()
            try await requirePlayheadAdvance(source, after: 0)
            let presented = try #require(source.texture(at: 0))
            source.scriptPause()
            source.scriptSetCurrentTime(1.5)
            try await pump(source, for: .milliseconds(200))
            #expect(source.texture(at: 0) === presented)
            source.scriptSetCurrentTime(0.25)
            try await pump(source, for: .milliseconds(200))
            #expect(source.texture(at: 0) === presented)
            source.scriptStop()
            try await pump(source, for: .milliseconds(200))
            #expect(source.texture(at: 0) === presented)
            #expect(source.scriptPlaybackSnapshot?.isPlaying == false)
        }
    }

    #if !LITE_BUILD
    @Test(
        "Paused seek acknowledgment survives a play-pause without an owner update",
        .enabled(if: TestScratch.externalFixtureURL(pathKey: "WPE_PAUSED_SEEK_VIDEO") != nil)
    )
    func pausedSeekAcknowledgmentWithoutPlaybackAdvance() async throws {
        let fixture = try #require(TestScratch.externalFixtureURL(pathKey: "WPE_PAUSED_SEEK_VIDEO"))
        let fixtureHash = try SHA256.hash(data: Data(contentsOf: fixture)).map { String(format: "%02x", $0) }.joined()
        try #require(fixtureHash == "9532741c157d1464378042b67436a7fbc33078a874658517ce0315730865a73c")
        let source = try WPEVideoTextureSource(
            device: #require(MTLCreateSystemDefaultDevice()), videoURL: fixture, onInvalidate: { _ in }
        )
        defer { source.invalidate() }
        source.scriptPlay()
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while ContinuousClock.now < deadline {
            _ = source.texture(at: 0)
            _ = source.driveStagedFrameWorkForTesting()
            if source.currentPlayheadSeconds > 0.35,
               source.scriptPlaybackSnapshot?.hasPresentedFrame == true {
                break
            }
            try await Task.sleep(for: .milliseconds(16))
        }
        source.scriptPause()
        try #require(source.currentPlayheadSeconds > 0.25)
        try #require(source.scriptPlaybackSnapshot?.hasPresentedFrame == true)
        let retained = try #require(source.texture(at: 0))
        source.scriptSetCurrentTime(0.25)
        #expect(source.scriptPlaybackSnapshot?.currentTime == 0.25)
        try await pump(source, for: .milliseconds(200))
        source.scriptSetCurrentTime(0.5)
        try await pump(source, for: .milliseconds(200))
        #expect(source.scriptPlaybackSnapshot?.currentTime == 0.25)
        source.scriptPlay()
        source.scriptPause()
        source.scriptSetCurrentTime(0.75)
        try await pump(source, for: .milliseconds(200))
        #expect(source.scriptPlaybackSnapshot?.currentTime == 0.25)
        #expect(source.scriptPlaybackSnapshot?.isPlaying == false)
        #expect(source.texture(at: 0) === retained)
        source.scriptStop()
        try await pump(source, for: .milliseconds(200))
        #expect(source.scriptPlaybackSnapshot?.currentTime == 0.25)
        #expect(source.texture(at: 0) === retained)
    }
    #endif

    #if !LITE_BUILD
    @Test(
        "Actual playback re-arms paused seek acknowledgement without a wrap",
        .enabled(if: TestScratch.externalFixtureURL(pathKey: "WPE_PAUSED_SEEK_LONG_VIDEO") != nil)
    )
    func pausedSeekAcknowledgmentAfterUnwrappedPlayback() async throws {
        let fixture = try #require(TestScratch.externalFixtureURL(pathKey: "WPE_PAUSED_SEEK_LONG_VIDEO"))
        let fixtureHash = try SHA256.hash(data: Data(contentsOf: fixture)).map { String(format: "%02x", $0) }.joined()
        try #require(fixtureHash == "e94b0d83397784e4674454af45930190f41f20884db0801189adf0744e22e911")
        let source = try WPEVideoTextureSource(
            device: #require(MTLCreateSystemDefaultDevice()), videoURL: fixture, onInvalidate: { _ in }
        )
        defer { source.invalidate() }
        source.scriptPlay()
        let warmDeadline = ContinuousClock.now.advanced(by: .seconds(2))
        while ContinuousClock.now < warmDeadline {
            _ = source.texture(at: 0)
            _ = source.driveStagedFrameWorkForTesting()
            if source.currentPlayheadSeconds > 0.35,
               source.scriptPlaybackSnapshot?.hasPresentedFrame == true {
                break
            }
            try await Task.sleep(for: .milliseconds(16))
        }
        try #require(source.scriptPlaybackSnapshot?.duration == 20)
        try #require(source.scriptPlaybackSnapshot?.hasPresentedFrame == true)
        source.scriptPause()
        try #require(source.currentPlayheadSeconds > 0.25)
        source.scriptSetCurrentTime(0.25)
        try await pump(source, for: .milliseconds(200))
        source.scriptSetCurrentTime(0.5)
        try await pump(source, for: .milliseconds(200))
        #expect(source.scriptPlaybackSnapshot?.currentTime == 0.25)
        source.scriptPlay()
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while ContinuousClock.now < deadline, source.currentPlayheadSeconds <= 0.52 {
            try await Task.sleep(for: .milliseconds(8))
        }
        try #require(source.currentPlayheadSeconds > 0.52)
        try #require(source.currentPlayheadSeconds < 20)
        let firstOwnerUpdate = try #require(source.scriptPlaybackSnapshot)
        #expect(firstOwnerUpdate.acknowledgedPausedSeekTime == nil)
        #expect(firstOwnerUpdate.currentTime > 0.5)
        _ = source.texture(at: 0)
        _ = source.driveStagedFrameWorkForTesting()
        source.scriptPause()
        source.scriptSetCurrentTime(0.75)
        #expect(source.scriptPlaybackSnapshot?.currentTime == 0.75)
        try await pump(source, for: .milliseconds(200))
        #expect(source.scriptPlaybackSnapshot?.currentTime == 0.75)
    }
    #endif

    #if !LITE_BUILD

    @Test("A nonlooping resume first observed after its wrap reports the endpoint, not a stale paused seek")
    func pausedSeekAcknowledgmentReleasedByWrap() async throws {
        try await withScriptVideo(durationSeconds: 2) { source in
            source.scriptPlay()
            try await requirePlayheadAdvance(source, after: 0)
            _ = source.driveStagedFrameWorkForTesting()
            try #require(source.scriptPlaybackSnapshot?.hasPresentedFrame == true)
            source.scriptPause()
            source.scriptSetCurrentTime(0.25)
            try await pump(source, for: .milliseconds(200))
            source.scriptSetCurrentTime(1.99)
            try await pump(source, for: .milliseconds(200))
            try #require(source.scriptPlaybackSnapshot?.acknowledgedPausedSeekTime == 0.25)
            source.scriptSetLoop(false)
            source.scriptPlay()
            var previous = source.currentPlayheadSeconds
            var wrapped = false
            let deadline = ContinuousClock.now.advanced(by: .seconds(4))
            while ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(8))
                let now = source.currentPlayheadSeconds
                if now < previous - 0.5 {
                    wrapped = true
                    break
                }
                previous = now
            }
            try #require(wrapped)
            let ended = try #require(source.scriptPlaybackSnapshot)
            #expect(ended.acknowledgedPausedSeekTime == nil)
            #expect(ended.currentTime == ended.duration)
            #expect(!ended.isPlaying)
        }
    }

    @Test(
        "Stop without a pending acknowledgement reports actual decoder completion",
        .enabled(if: TestScratch.externalFixtureURL(pathKey: "WPE_PAUSED_SEEK_VIDEO") != nil)
    )
    func stopWithoutAcknowledgmentObservation() async throws {
        let fixture = try #require(TestScratch.externalFixtureURL(pathKey: "WPE_PAUSED_SEEK_VIDEO"))
        let source = try WPEVideoTextureSource(
            device: #require(MTLCreateSystemDefaultDevice()), videoURL: fixture, onInvalidate: { _ in }
        )
        defer { source.invalidate() }
        source.scriptPlay()
        try await requirePlayheadAdvance(source, after: 0)
        _ = source.driveStagedFrameWorkForTesting()
        try #require(source.scriptPlaybackSnapshot?.hasPresentedFrame == true)
        source.scriptPause()
        let before = try #require(source.scriptPlaybackSnapshot)
        source.scriptStop()
        let immediate = try #require(source.scriptPlaybackSnapshot)
        #expect(immediate.acknowledgedPausedSeekTime == nil)
        #expect(immediate.currentTime == immediate.decoderCurrentTime)
        try await pump(source, for: .milliseconds(200))
        let settled = try #require(source.scriptPlaybackSnapshot)
        #expect(abs(settled.currentTime) < 0.05)
        if let output = TestScratch.externalFixtureURL(pathKey: "WPE_PAUSED_SEEK_OUTPUT") {
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
            let record: [String: Any] = [
                "beforeSourceTime": before.currentTime,
                "immediateSourceTime": immediate.currentTime,
                "immediateDecoderTime": immediate.decoderCurrentTime ?? -1,
                "settledSourceTime": settled.currentTime,
                "observationScope": "native player source timing after scriptStop",
            ]
            try JSONSerialization.data(withJSONObject: record, options: [.prettyPrinted, .sortedKeys])
                .write(to: output.appendingPathComponent("mac-stop-without-seek.json"), options: .atomic)
        }
    }
    #endif

    private func withScriptVideo(
        durationSeconds: TimeInterval = 4,
        maxKeyFrameInterval: Int? = nil,
        _ operation: (WPEVideoTextureSource) async throws -> Void
    ) async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let url = try await SyntheticVideoFixture.writeMP4(
            durationSeconds: durationSeconds, frameRate: 24, maxKeyFrameInterval: maxKeyFrameInterval
        )
        defer { try? FileManager.default.removeItem(at: url) }
        let source = try WPEVideoTextureSource(device: device, videoURL: url)
        defer { source.invalidate() }
        try await operation(source)
    }

    private func pump(_ source: WPEVideoTextureSource, for duration: Duration) async throws {
        let deadline = ContinuousClock.now.advanced(by: duration)
        while ContinuousClock.now < deadline {
            _ = source.texture(at: 0)
            try await Task.sleep(for: .milliseconds(16))
        }
    }

    private func requireFrozenPlayhead(_ source: WPEVideoTextureSource) async throws {
        let before = source.currentPlayheadSeconds
        try await pump(source, for: .milliseconds(300))
        #expect(abs(source.currentPlayheadSeconds - before) < 0.05)
    }

    private func requirePlayheadAdvance(_ source: WPEVideoTextureSource, after position: Double) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while ContinuousClock.now < deadline, source.currentPlayheadSeconds < position + 0.15 {
            _ = source.texture(at: 0)
            try await Task.sleep(for: .milliseconds(16))
        }
        #expect(source.currentPlayheadSeconds >= position + 0.15)
    }

    // MARK: - Helpers

    private func pollForTexture(
        from source: WPEVideoTextureSource,
        timeout seconds: TimeInterval
    ) async throws -> MTLTexture? {
        let deadline = Date().addingTimeInterval(seconds)
        var texture: MTLTexture?
        while Date() < deadline {
            texture = source.texture(at: 0)
            if texture != nil { return texture }
            try await Task.sleep(for: .milliseconds(30))
        }
        return texture
    }
}

// MARK: - Synthetic MP4 fixture

private enum SyntheticVideoFixture {
    static func writeMP4(
        durationSeconds: TimeInterval,
        frameRate: Int32,
        maxKeyFrameInterval: Int? = nil
    ) async throws -> URL {
        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("wpe-pacing-\(UUID().uuidString).mp4")
        if FileManager.default.fileExists(atPath: outputURL.path) {
            try FileManager.default.removeItem(at: outputURL)
        }
        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
        var encoded = false
        defer {
            if !encoded {
                if writer.status == .writing {
                    writer.cancelWriting()
                }
                try? FileManager.default.removeItem(at: outputURL)
            }
        }
        let width = 64
        let height = 64
        var videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height
        ]
        if let maxKeyFrameInterval {
            videoSettings[AVVideoCompressionPropertiesKey] = [AVVideoMaxKeyFrameIntervalKey: maxKeyFrameInterval]
        }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        input.expectsMediaDataInRealTime = false
        let pixelAttributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: pixelAttributes
        )
        guard writer.canAdd(input) else {
            throw FixtureError.writerSetupFailed("cannot add video input")
        }
        writer.add(input)
        guard writer.startWriting() else {
            throw FixtureError.writerSetupFailed(writer.error?.localizedDescription ?? "startWriting failed")
        }
        writer.startSession(atSourceTime: .zero)

        let totalFrames = max(2, Int(Double(frameRate) * durationSeconds))
        for index in 0..<totalFrames {
            while !input.isReadyForMoreMediaData {
                await Task.yield()
            }
            let pixelBuffer = try makePixelBuffer(
                width: width,
                height: height,
                fillByte: UInt8(40 + (index * 3) % 200)
            )
            let pts = CMTime(value: Int64(index), timescale: frameRate)
            if !adaptor.append(pixelBuffer, withPresentationTime: pts) {
                throw FixtureError.writerSetupFailed(
                    writer.error?.localizedDescription ?? "adaptor.append failed"
                )
            }
        }
        input.markAsFinished()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            writer.finishWriting { continuation.resume() }
        }
        if writer.status != .completed {
            throw FixtureError.writerSetupFailed(
                writer.error?.localizedDescription ?? "writer ended with status \(writer.status.rawValue)"
            )
        }
        encoded = true
        return outputURL
    }

    private static func makePixelBuffer(
        width: Int,
        height: Int,
        fillByte: UInt8
    ) throws -> CVPixelBuffer {
        var pixelBuffer: CVPixelBuffer?
        let attributes: CFDictionary = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true
        ] as CFDictionary
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            attributes,
            &pixelBuffer
        )
        guard status == kCVReturnSuccess, let buffer = pixelBuffer else {
            throw FixtureError.writerSetupFailed("CVPixelBufferCreate returned \(status)")
        }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let base = CVPixelBufferGetBaseAddress(buffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        memset(base, Int32(fillByte), bytesPerRow * height)
        return buffer
    }

    private enum FixtureError: Error, CustomStringConvertible {
        case writerSetupFailed(String)
        var description: String {
            switch self {
            case .writerSetupFailed(let detail): return "AVAssetWriter setup failed: \(detail)"
            }
        }
    }
}

@MainActor
@Suite("WPEVideoTextureSource teardown", .serialized)
struct WPEVideoTextureSourceTeardownTests {
    @Test("Dropping the source without invalidate() still tears the player down")
    func deinitInvalidatesWithoutExplicitCall() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let videoURL = try await SyntheticVideoFixture.writeMP4(
            durationSeconds: 1.0,
            frameRate: 24
        )
        defer { try? FileManager.default.removeItem(at: videoURL) }

        // `onInvalidate` fires from invalidate() only, so it is a direct probe
        // for "was the player actually torn down", independent of memory noise.
        let torndown = OSAllocatedUnfairLock(initialState: false)
        do {
            let source = try WPEVideoTextureSource(
                device: device,
                videoURL: videoURL,
                onInvalidate: { _ in torndown.withLock { $0 = true } }
            )
            source.applyPerformanceProfile(.quality)
            try await Task.sleep(for: .milliseconds(200))
            // Deliberately NO invalidate() — the drop below must suffice.
        }
        try await Task.sleep(for: .milliseconds(200))
        #expect(torndown.withLock { $0 }, "deinit must invalidate the dropped source")
    }
}
