import AppKit
@preconcurrency import AVFoundation
import Foundation
import LiveWallpaperCore
import Testing
@testable import LiveWallpaper

@Suite("Video session lifecycle policy")
@MainActor
struct VideoSessionLifecycleTests {
    @Test("Video session cleanup retires current effects work before player teardown exactly once")
    func videoSessionCleanupRetiresEffectsBeforePlayerTeardown() {
        let player = WallpaperVideoPlayer(
            url: URL(fileURLWithPath: "/tmp/cleanup-effects-\(UUID().uuidString).mov"),
            frame: CGRect(x: 0, y: 0, width: 32, height: 32),
            loadImmediately: false
        )
        var retiredPlayers: [WallpaperVideoPlayer] = []
        var wasCleanedUpAtRetirement: Bool?
        let session = VideoWallpaperSession(
            player: player,
            retireEffectsWork: { retired in
                retiredPlayers.append(retired)
                wasCleanedUpAtRetirement = retired.isCleanedUp
            }
        )

        session.cleanup()
        session.cleanup()

        #expect(session.videoPlayer == nil)
        #expect(retiredPlayers.count == 1)
        #expect(retiredPlayers.first === player)
        #expect(wasCleanedUpAtRetirement == false)
        #expect(player.isCleanedUp)
    }

    @Test("Cancelling retry keeps the existing player installed")
    func cancelledRetryKeepsExistingPlayer() async {
        let player = WallpaperVideoPlayer(
            url: URL(fileURLWithPath: "/tmp/retry-not-loaded-\(UUID().uuidString).mov"),
            frame: CGRect(x: 0, y: 0, width: 32, height: 32),
            loadImmediately: false
        )
        let session = VideoWallpaperSession(player: player)
        defer { session.cleanup() }

        let retry = Task { @MainActor in
            await session.retry()
        }
        await Task.yield()
        retry.cancel()
        await retry.value

        #expect(session.videoPlayer === player)
        #expect(!player.isCleanedUp)
    }

    @Test("Retry commits the latest cheap player and session state")
    func retryCommitsLatestRuntimeState() async throws {
        let old = WallpaperVideoPlayer(
            url: URL(fileURLWithPath: "/tmp/retry-latest-state-\(UUID().uuidString).mov"),
            frame: CGRect(x: 0, y: 0, width: 32, height: 32),
            loadImmediately: false
        )
        old.setMuted(false)
        old.setVolume(0.2)
        old.setPlaybackSpeed(0.75)
        let preparation = ControlledRetryPreparation()
        var candidate: WallpaperVideoPlayer?
        var retiredPlayer: WallpaperVideoPlayer?
        let session = VideoWallpaperSession(
            player: old,
            retireEffectsWork: { retiredPlayer = $0 },
            retryPlayerFactory: { url, frame, fitMode, packageEntryName in
                let player = WallpaperVideoPlayer(
                    url: url,
                    frame: frame,
                    fitMode: fitMode,
                    packageEntryName: packageEntryName,
                    startsHidden: true,
                    loadImmediately: false
                )
                candidate = player
                return player
            },
            retryPreparation: { player in
                await preparation.prepare(player)
            }
        )
        defer { session.cleanup() }

        let retry = Task { @MainActor in
            await session.retry()
        }
        #expect(await Self.waitUntil { preparation.isWaiting })

        session.pause()
        session.applyPerformanceProfile(.suspended)
        old.setMuted(true)
        old.setVolume(0.8)
        old.setPlaybackSpeed(1.5)
        old.setVideoFitMode(.aspectFit)

        preparation.resume(with: .ready)
        await retry.value

        let installed = try #require(session.videoPlayer)
        #expect(installed === candidate)
        #expect(installed !== old)
        #expect(!session.userIntendsToPlay)
        #expect(session.summary.activity == .paused)
        #expect(installed.isMuted)
        #expect(installed.audioVolume == 0.8)
        #expect(installed.currentPlaybackSpeed == 1.5)
        #expect(installed.currentFitMode == .aspectFit)
        #expect(retiredPlayer === old)
    }

    @Test("Late Force SDR composition cannot bypass the composited pixel gate")
    func lateForceSDRCompositionWaitsForPixelGate() async {
        let player = WallpaperVideoPlayer(
            url: URL(fileURLWithPath: "/tmp/late-force-sdr-\(UUID().uuidString).mov"),
            frame: CGRect(x: 0, y: 0, width: 32, height: 32),
            loadImmediately: false
        )
        defer { player.cleanup() }

        player.setVideoColorSpace(.forceSDR)
        #expect(player.isForceSDRActive)
        #expect(player.currentVideoComposition == nil)
        #expect(await player.prepareForCurrentComposition(
            after: .ready,
            timeout: .milliseconds(30)
        ) == .timedOut)
    }

    @Test("Cleanup blocks a loader completion that resumes after cancellation")
    func cleanupBlocksDelayedPlaybackInstall() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("delayed-video-install-\(UUID().uuidString).mov")
        try Data([0x00]).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let loader = SuspendingWallpaperAssetLoader()
        let player = WallpaperVideoPlayer(
            url: url,
            frame: CGRect(x: 0, y: 0, width: 32, height: 32),
            assetLoaderOverride: { url in try await loader.load(url) }
        )

        let didSuspend = await Self.waitUntil { loader.isSuspended }
        #expect(didSuspend)

        player.cleanup()
        loader.resume(with: AVURLAsset(url: url))
        for _ in 0..<8 { await Task.yield() }

        #expect(player.isCleanedUp)
        #expect(player.player == nil)
        #expect(!player.hasInstalledPlaybackWindow)
        #expect(player.currentVideoComposition == nil)

        player.setVideoComposition(AVMutableVideoComposition(), owner: .effects)
        player.setFrameRateLimit(30)
        #expect(player.currentVideoComposition == nil)
        #expect(player.requestedFrameRateLimit == 0)
    }

    @Test("Retry preserves an effects owner even when a positive FPS request is retained")
    func retryCompositionCopyPreservesEffectsOwner() {
        let source = WallpaperVideoPlayer(
            url: URL(fileURLWithPath: "/tmp/video-effects-retry-source.mov"),
            frame: CGRect(x: 0, y: 0, width: 32, height: 32),
            loadImmediately: false
        )
        let replacement = WallpaperVideoPlayer(
            url: URL(fileURLWithPath: "/tmp/video-effects-retry-replacement.mov"),
            frame: CGRect(x: 0, y: 0, width: 32, height: 32),
            loadImmediately: false
        )
        defer {
            source.cleanup()
            replacement.cleanup()
        }
        source.setFrameRateLimit(30)
        source.setVideoComposition(AVMutableVideoComposition(), owner: .effects)

        VideoWallpaperSession.applyCompositionState(from: source, to: replacement)

        #expect(replacement.requestedFrameRateLimit == 30)
        #expect(replacement.videoCompositionOwner == .effects)
        #expect(replacement.currentVideoComposition != nil)
    }

    @Test("A stale prepare cancellation cannot cancel its replacement effects work")
    func stalePrepareCancellationDoesNotCancelReplacementWork() async {
        let player = WallpaperVideoPlayer(
            url: URL(fileURLWithPath: "/tmp/video-effects-cancel-identity.mov"),
            frame: CGRect(x: 0, y: 0, width: 32, height: 32),
            loadImmediately: false
        )
        defer { player.cleanup() }

        let builder = ControlledVideoCompositionBuilder(failsFirstCall: false)
        let asset = AVURLAsset(url: URL(fileURLWithPath: "/tmp/video-effects-cancel-asset.mov"))
        let service = VideoEffectsApplicationService(
            compositionBuilder: { asset, config, duration in
                try await builder.build(asset: asset, config: config, frameDuration: duration)
            },
            assetProvider: { _ in asset }
        )
        let screenID: CGDirectDisplayID = 8103
        var first = ScreenConfiguration(screenID: screenID, videoBookmarkData: Data())
        first.effectConfig.blurRadius = 1
        var replacement = first
        replacement.effectConfig.blurRadius = 2

        let stalePreparation = Task { @MainActor in
            await service.prepareEffects(
                to: player,
                screenID: screenID,
                config: first,
                screenRefreshRate: 60,
                noEffectsHandler: {}
            )
        }
        #expect(await Self.waitUntil { builder.pendingCalls.contains(1) })

        // The cancellation handler hops back to MainActor. Install replacement
        // work in this same turn before that stale handler is allowed to run.
        stalePreparation.cancel()
        service.applyEffects(
            to: player,
            screenID: screenID,
            config: replacement,
            screenRefreshRate: 60,
            noEffectsHandler: {}
        )
        #expect(await Self.waitUntil { builder.pendingCalls.contains(2) })
        #expect(service.hasInflightTask(for: screenID))
        #expect(await stalePreparation.value == false)
        #expect(service.hasInflightTask(for: screenID))

        builder.resume(call: 1)
        #expect(await Self.waitUntil { builder.completedCalls.contains(1) })
        #expect(service.hasInflightTask(for: screenID))

        builder.resume(call: 2)
        #expect(await Self.waitUntil { !service.hasInflightTask(for: screenID) })
        #expect(player.currentVideoComposition != nil)
    }

    @Test("Effects work and cancellation on one screen are isolated by player identity")
    func effectsWorkIsIsolatedPerPlayer() async {
        let livePlayer = WallpaperVideoPlayer(
            url: URL(fileURLWithPath: "/tmp/video-effects-live-player.mov"),
            frame: CGRect(x: 0, y: 0, width: 32, height: 32),
            loadImmediately: false
        )
        let candidatePlayer = WallpaperVideoPlayer(
            url: URL(fileURLWithPath: "/tmp/video-effects-candidate-player.mov"),
            frame: CGRect(x: 0, y: 0, width: 32, height: 32),
            loadImmediately: false
        )
        defer {
            livePlayer.cleanup()
            candidatePlayer.cleanup()
        }

        let builder = ControlledVideoCompositionBuilder(failsFirstCall: false)
        let asset = AVURLAsset(url: URL(fileURLWithPath: "/tmp/video-effects-isolation-asset.mov"))
        let service = VideoEffectsApplicationService(
            compositionBuilder: { asset, config, duration in
                try await builder.build(asset: asset, config: config, frameDuration: duration)
            },
            assetProvider: { _ in asset }
        )
        let screenID: CGDirectDisplayID = 8_106
        var liveConfiguration = ScreenConfiguration(screenID: screenID, videoBookmarkData: Data())
        liveConfiguration.effectConfig.blurRadius = 1
        var candidateConfiguration = liveConfiguration
        candidateConfiguration.effectConfig.blurRadius = 4

        service.applyEffects(
            to: livePlayer,
            screenID: screenID,
            config: liveConfiguration,
            screenRefreshRate: 60,
            noEffectsHandler: {}
        )
        #expect(await Self.waitUntil { builder.pendingCalls.contains(1) })

        service.applyEffects(
            to: candidatePlayer,
            screenID: screenID,
            config: candidateConfiguration,
            screenRefreshRate: 60,
            noEffectsHandler: {}
        )
        #expect(await Self.waitUntil { builder.pendingCalls.contains(2) })
        #expect(service.hasInflightTask(for: screenID, player: livePlayer))
        #expect(service.hasInflightTask(for: screenID, player: candidatePlayer))

        let liveRevision = service.workRevision(for: screenID, player: livePlayer)
        service.cancelInflight(for: screenID, player: candidatePlayer)
        #expect(service.hasInflightTask(for: screenID, player: livePlayer))
        #expect(!service.hasActiveWork(for: screenID, player: candidatePlayer))
        #expect(service.workRevision(for: screenID, player: livePlayer) == liveRevision)

        builder.resume(call: 1)
        builder.resume(call: 2)
        #expect(await Self.waitUntil {
            !service.hasInflightTask(for: screenID, player: livePlayer)
                && !service.hasInflightTask(for: screenID, player: candidatePlayer)
        })
        #expect(livePlayer.videoCompositionOwner == .effects)
        #expect(candidatePlayer.videoCompositionOwner == .none)
    }

    @Test("A lower ceiling emits bounded composition PTS instead of preserving 60fps source timing")
    func frameRateCompositionActuallyCapsOutput() async throws {
        let url = try await ManualPauseVideoFixture.writeMP4(durationSeconds: 4, frameRate: 60)
        let player = WallpaperVideoPlayer(url: url, frame: CGRect(x: 0, y: 0, width: 128, height: 128), startsHidden: true)
        defer { player.cleanup(); try? FileManager.default.removeItem(at: url) }
        try await Self.waitForCondition("player item") { player.player?.currentItem != nil }
        #expect(await player.prepareFrameRateLimit(30, timeout: .seconds(5)) == .ready)
        #expect(player.frameRatePlan == .composed)
        let composition = try #require(player.currentVideoComposition)
        #expect(composition.sourceTrackIDForFrameTiming == kCMPersistentTrackID_Invalid)
        let asset = AVURLAsset(url: url)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderVideoCompositionOutput(videoTracks: [track], videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        output.videoComposition = composition
        reader.add(output)
        try #require(reader.startReading())
        var times: [Double] = []
        while let sample = output.copyNextSampleBuffer() {
            times.append(CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sample)))
        }
        #expect(reader.status == .completed)
        #expect(times.filter { $0 >= 1 && $0 < 3 }.count == 60)
        #expect(zip(times.dropFirst(), times).allSatisfy { $0 - $1 >= 1.0 / 30 - 0.00001 })
    }

    @Test("Force SDR supersedes a pending FPS plan; leaving it resolves the saved request")
    func forceSDRRetainsCompositionAuthorityAcrossFrameRatePlan() async throws {
        let url = try await ManualPauseVideoFixture.writeMP4(frameRate: 24)
        let player = WallpaperVideoPlayer(url: url, frame: CGRect(x: 0, y: 0, width: 128, height: 128), startsHidden: true)
        defer { player.cleanup(); try? FileManager.default.removeItem(at: url) }
        try await Self.waitForCondition("player item") { player.player?.currentItem != nil }
        player.setFrameRateLimit(60)
        player.setVideoColorSpace(.forceSDR)
        try await Task.sleep(for: .milliseconds(100))
        #expect(player.videoCompositionOwner == .forceSDR)
        #expect(player.currentVideoComposition != nil)
        #expect(!player.requiresFrameRatePreparationForRetry)
        player.setVideoColorSpace(.auto)
        #expect(await player.prepareFrameRateLimit(60, timeout: .seconds(5)) == .ready)
        #expect(player.frameRatePlan == .native)
        #expect(player.currentVideoComposition == nil)
    }

    // MARK: - Manual-pause deep hibernation (parity with SceneWallpaperSession)

    @Test("A manual pause deep-hibernates after its dwell and play rebuilds the player")
    func manualPauseHibernatesAfterDwellAndPlayRestores() async throws {
        let url = try await ManualPauseVideoFixture.writeMP4()
        let player = WallpaperVideoPlayer(
            url: url,
            frame: CGRect(x: 0, y: 0, width: 128, height: 128),
            hibernationDelay: .milliseconds(80)
        )
        let session = VideoWallpaperSession(
            player: player,
            userPauseHibernationDelay: .milliseconds(120)
        )
        defer {
            session.cleanup()
            try? FileManager.default.removeItem(at: url)
        }
        try await Self.waitForCondition("player enqueues its first item") {
            player.player?.currentItem != nil
        }
        #expect(player.hasInMemoryAssetLoaderForTesting)

        try await Self.waitForCondition("the layer has a picture") { player.isReadyForDisplay }
        let effects = VideoEffectsApplicationService()
        var configuration = ScreenConfiguration(screenID: 42, videoBookmarkData: Data())
        configuration.effectConfig.brightness = 1
        #expect(await effects.prepareEffects(
            to: player,
            screenID: 42,
            config: configuration,
            screenRefreshRate: 60,
            noEffectsHandler: {}
        ))
        #expect(player.videoCompositionOwner == .effects)
        try #require(player.player != nil && player.player?.currentItem != nil)
        weak let retiredPlayer = player.player
        weak let retiredItem = player.player?.currentItem
        try await Task.sleep(for: .milliseconds(100))

        session.pause()
        #expect(!player.isSuspended)
        #expect(!player.isHibernated)

        try await Self.waitForCondition("manual pause hibernates the player") {
            player.isHibernated
        }
        #expect(player.player == nil)
        #expect(!player.hasInMemoryAssetLoaderForTesting)
        #expect(player.boundVideoOutputCountForTesting == 0)
        #expect(player.isShowingHibernationStillFrameForTesting)
        #expect(player.hasInstalledPlaybackWindow)
        let retirementStart = ContinuousClock.now
        try await Self.waitForCondition("retired decoder owners are released", timeout: .seconds(5)) {
            retiredPlayer == nil && retiredItem == nil
        }
        #expect(retiredPlayer == nil && retiredItem == nil)
        print("hibernation old decoder owners released after \(ContinuousClock.now - retirementStart)")

        session.play()

        #expect(!player.isHibernated)
        try await Self.waitForCondition("play rebuilds the player") {
            player.player?.currentItem != nil
        }
        #expect(player.hasInMemoryAssetLoaderForTesting)
        try await Self.waitForCondition("the still frame is retired after the wake") {
            !player.isShowingHibernationStillFrameForTesting
        }
        #expect(player.videoCompositionOwner == .effects)
        #expect(player.player?.currentItem?.videoComposition != nil)
        let image = try #require(await player.currentFrameImage())
        let cgImage = try #require(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let pixel = NSBitmapImageRep(cgImage: cgImage).colorAt(x: cgImage.width / 2, y: cgImage.height / 2)
        let color = try #require(pixel?.usingColorSpace(.deviceRGB))
        print("hibernate wake effect pixel: \(color.redComponent), \(color.greenComponent), \(color.blueComponent)")
        #expect(color.redComponent > 0.95 && color.greenComponent > 0.95 && color.blueComponent > 0.95)
        session.cleanup()
        #expect(player.currentVideoComposition == nil)
        #expect(player.videoCompositionOwner == .none)
    }

    @Test("A pause pressed during a video transition hold survives the release")
    func videoTransitionHoldReleaseKeepsUserPause() {
        let player = WallpaperVideoPlayer(
            url: URL(fileURLWithPath: "/tmp/transition-hold-pause-\(UUID().uuidString).mov"),
            frame: CGRect(x: 0, y: 0, width: 32, height: 32),
            loadImmediately: false
        )
        let session = VideoWallpaperSession(player: player)
        defer { session.cleanup() }
        session.applyPerformanceProfile(.quality)
        #expect(player.shouldAutoplayWhenReady)

        session.setTransitionHold(true)
        #expect(!player.shouldAutoplayWhenReady)
        session.pause()
        session.setTransitionHold(false)

        #expect(!player.shouldAutoplayWhenReady)
        #expect(!session.userIntendsToPlay)
        #expect(session.summary.activity == .paused)
    }

    private static func waitForCondition(
        _ description: String,
        timeout: Duration = .seconds(10),
        _ condition: @MainActor () -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        Issue.record("Timed out waiting for: \(description)")
        throw ManualPauseVideoFixture.FixtureError.setupFailed(description)
    }

    private static func waitUntil(_ predicate: @MainActor () -> Bool) async -> Bool {
        for _ in 0..<200 {
            if predicate() { return true }
            await Task.yield()
        }
        return predicate()
    }
}

/// A tiny real MP4. The deep-hibernation path needs a live `AVQueuePlayer` and a
/// still-frame capture, so a nonexistent URL cannot exercise it.
private enum ManualPauseVideoFixture {
    static func writeMP4(durationSeconds: TimeInterval = 1.5, frameRate: Int32 = 30, variableFrameTiming: Bool = false) async throws -> URL {
        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("manual-pause-hibernate-\(UUID().uuidString).mp4")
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
        let width = 128
        let height = 128
        let input = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: width,
                AVVideoHeightKey: height
            ]
        )
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height
            ]
        )
        guard writer.canAdd(input) else { throw FixtureError.setupFailed("cannot add input") }
        writer.add(input)
        guard writer.startWriting() else {
            throw FixtureError.setupFailed(writer.error?.localizedDescription ?? "startWriting failed")
        }
        writer.startSession(atSourceTime: .zero)

        let totalFrames = max(2, Int(Double(frameRate) * durationSeconds))
        for index in 0 ..< totalFrames {
            while !input.isReadyForMoreMediaData { await Task.yield() }
            var pixelBuffer: CVPixelBuffer?
            let status = CVPixelBufferCreate(
                kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, nil, &pixelBuffer
            )
            guard status == kCVReturnSuccess, let buffer = pixelBuffer else {
                throw FixtureError.setupFailed("CVPixelBufferCreate returned \(status)")
            }
            CVPixelBufferLockBaseAddress(buffer, [])
            memset(
                CVPixelBufferGetBaseAddress(buffer),
                Int32(40 + (index * 7) % 180),
                CVPixelBufferGetBytesPerRow(buffer) * height
            )
            CVPixelBufferUnlockBaseAddress(buffer, [])
            guard adaptor.append(
                buffer,
                withPresentationTime: variableFrameTiming
                    ? CMTime(value: Int64((index / 2) * 40 + (index % 2) * 10), timescale: 600)
                    : CMTime(value: Int64(index), timescale: frameRate)
            ) else {
                throw FixtureError.setupFailed(writer.error?.localizedDescription ?? "append failed")
            }
        }
        input.markAsFinished()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            writer.finishWriting { continuation.resume() }
        }
        guard writer.status == .completed else {
            throw FixtureError.setupFailed(
                writer.error?.localizedDescription ?? "status \(writer.status.rawValue)"
            )
        }
        encoded = true
        return outputURL
    }

    enum FixtureError: Error {
        case setupFailed(String)
    }
}

@MainActor
private final class ControlledRetryPreparation {
    private var continuation: CheckedContinuation<
        WallpaperPreparationResult,
        Never
    >?
    private(set) var isWaiting = false

    func prepare(
        _ player: WallpaperVideoPlayer
    ) async -> WallpaperPreparationResult {
        _ = player
        isWaiting = true
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
        }
    }

    func resume(with result: WallpaperPreparationResult) {
        isWaiting = false
        let continuation = continuation
        self.continuation = nil
        continuation?.resume(returning: result)
    }
}

@MainActor
private final class SuspendingWallpaperAssetLoader {
    private var continuation: CheckedContinuation<AVURLAsset, any Error>?
    private(set) var isSuspended = false

    func load(_: URL) async throws -> AVURLAsset {
        isSuspended = true
        return try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
        }
    }

    func resume(with asset: AVURLAsset) {
        isSuspended = false
        let continuation = continuation
        self.continuation = nil
        continuation?.resume(returning: asset)
    }
}

@MainActor
private final class ControlledVideoCompositionBuilder {
    private enum ProbeError: Error {
        case staleFailure
    }

    private var callCount = 0
    private let failsFirstCall: Bool
    private var continuations: [Int: CheckedContinuation<Void, Never>] = [:]
    private(set) var pendingCalls: Set<Int> = []
    private(set) var completedCalls: Set<Int> = []

    init(failsFirstCall: Bool = true) {
        self.failsFirstCall = failsFirstCall
    }

    func build(
        asset _: AVAsset,
        config _: VideoEffectConfig,
        frameDuration _: CMTime
    ) async throws -> AVVideoComposition {
        callCount += 1
        let call = callCount
        pendingCalls.insert(call)
        await withCheckedContinuation { continuation in
            continuations[call] = continuation
        }
        pendingCalls.remove(call)
        completedCalls.insert(call)
        if failsFirstCall, call == 1 {
            throw ProbeError.staleFailure
        }
        return AVMutableVideoComposition()
    }

    func resume(call: Int) {
        let continuation = continuations.removeValue(forKey: call)
        continuation?.resume()
    }
}
