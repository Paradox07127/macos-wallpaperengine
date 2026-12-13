import AppKit
import ImageIO
import os.log
import Synchronization

let wpxLog = Logger(subsystem: "com.loomscreen.audit", category: "video")

extension VideoRenderer {
    func fixtureArm(_ callback: @escaping @Sendable (String) -> Void) async {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                requestGeneration &+= 1
                sourceURL = URL(fileURLWithPath: "/fixture.mov")
                failureHandler = callback
                failureReported = false
                didSignalFirstFrame = true
                decodeRetryCount = Self.maxDecodeRetries
                observeDecodeFailures(generation: requestGeneration)
                continuation.resume()
            }
        }
    }

    func fixtureArmRetry(retriesSpent: Int, baselineIsDisplayedFrame: Bool, url: URL) async {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                check(displayedSurfaceID != nil, "fixture needs a displayed frame")
                decodeRetryWork?.cancel()
                decodeRetryWork = nil
                requestGeneration &+= 1
                sourceURL = url
                failureReported = false
                decodeRetryCount = retriesSpent
                retryInFlight = true
                retryBaselineFrame = baselineIsDisplayedFrame ? displayedSurfaceID : nil
                observeDecodeFailures(generation: requestGeneration)
                continuation.resume()
            }
        }
    }

    func fixtureFirstFrameTimeout(retriesAtArm: Int, retriesSpent: Int, retryQueued: Bool,
                                  _ callback: @escaping @Sendable (String) -> Void) async {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                requestGeneration &+= 1
                sourceURL = URL(fileURLWithPath: "/fixture.mov")
                failureHandler = callback
                failureReported = false
                didSignalFirstFrame = false
                decodeRetryCount = retriesSpent
                decodeRetryWork = retryQueued ? DispatchWorkItem {} : nil
                firstFrameTimeoutFired(generation: requestGeneration, retriesAtArm: retriesAtArm)
                decodeRetryWork = nil
                continuation.resume()
            }
        }
    }

    func fixtureRun(_ work: DispatchWorkItem) async {
        queue.async(execute: work)
        await fixtureDrain()
    }

    /// Returns whether the pump continues and whether the terminal latch is now set.
    func fixturePumpStatus(_ status: AVQueuedSampleBufferRenderingStatus, requiresFlush: Bool) async -> (Bool, Bool) {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                let continues = pumpMayContinue(status: status, requiresFlush: requiresFlush)
                continuation.resume(returning: (continues, failureReported))
            }
        }
    }

    func fixtureNotify() {
        NotificationCenter.default.post(name: AVSampleBufferVideoRenderer.didFailToDecodeNotification, object: renderer)
    }

    func fixtureDrain() async {
        await withCheckedContinuation { continuation in queue.async { continuation.resume() } }
    }

    func fixtureHasSource() async -> Bool {
        await withCheckedContinuation { continuation in queue.async { [self] in continuation.resume(returning: sourceURL != nil) } }
    }

    func fixtureSetClock(_ seconds: Double) async {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                if let timebase {
                    CMTimebaseSetRate(timebase, rate: 0)
                    CMTimebaseSetTime(timebase, time: CMTime(seconds: seconds, preferredTimescale: 600))
                }
                continuation.resume()
            }
        }
    }

    func fixtureClockSeconds() async -> Double {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                continuation.resume(returning: timebase.map { CMTimeGetSeconds(CMTimebaseGetTime($0)) } ?? .nan)
            }
        }
    }

    /// Parks the clock with a far-off decoder release armed, then resumes; returns whether the release is still armed.
    func fixtureResumeKeepsDeepPauseArmed() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                let timer = DispatchSource.makeTimerSource(queue: queue)
                timer.schedule(deadline: .now() + 3600)
                timer.setEventHandler {}
                timer.resume()
                deepPauseTimer = timer
                currentRate = 0
                rampRateOnQueue(to: 1, duration: 0.05)
                continuation.resume(returning: deepPauseTimer != nil)
            }
        }
    }

    /// Fires the decoder release while playback is wanted; returns whether the pipeline was dropped.
    func fixtureDeepPauseWhilePlaying() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                cancelRamp()
                reader = try? AVAssetReader(asset: AVMutableComposition())
                check(reader != nil, "fixture could not build a reader to release")
                isDeepPaused = false
                desiredRate = 1
                currentRate = 1
                enterDeepPause()
                continuation.resume(returning: isDeepPaused)
            }
        }
    }

    func fixtureStaleNotificationThenSwitch(_ callback: @escaping @Sendable (String) -> Void) async {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                fixtureNotify()
                requestGeneration &+= 1
                failureHandler = callback
                failureReported = false
                observeDecodeFailures(generation: requestGeneration)
                continuation.resume()
            }
        }
    }
}

final class FailureLog: @unchecked Sendable { // NSLock protects the cross-queue fixture log.
    private let lock = NSLock()
    private var entries: [String] = []
    func record(_ code: String) {
        lock.withLock { entries.append(code) }
    }

    var count: Int {
        lock.withLock { entries.count }
    }

    var codes: [String] {
        lock.withLock { entries }
    }
}

final class RetrySchedule: Sendable {
    private let entries = Mutex<[(delay: TimeInterval, work: DispatchWorkItem)]>([])
    func record(_ delay: TimeInterval, _ work: DispatchWorkItem) {
        entries.withLock { $0.append((delay, work)) }
    }

    var delays: [TimeInterval] {
        entries.withLock { $0.map(\.delay) }
    }

    var last: DispatchWorkItem? {
        entries.withLock { $0.last?.work }
    }
}

private func check(_ condition: Bool, _ message: String) {
    guard condition else { print("FAIL: \(message)"); exit(1) }
}

private func writeFixtureMovie(to url: URL) async {
    let writer: AVAssetWriter
    do {
        writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    } catch {
        check(false, "fixture movie writer unavailable: \(error)")
        return
    }
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 64,
    ])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
    writer.add(input)
    check(writer.startWriting(), "fixture movie writer did not start")
    writer.startSession(atSourceTime: .zero)
    for frame in 0 ..< 30 {
        while !input.isReadyForMoreMediaData {
            try? await Task.sleep(for: .milliseconds(5))
        }
        check(adaptor.append(colorPixelBuffer(red: !frame.isMultiple(of: 2)), withPresentationTime: CMTime(value: Int64(frame), timescale: 30)),
              "fixture movie frame was not appended")
    }
    input.markAsFinished()
    await writer.finishWriting()
    check(writer.status == .completed, "fixture movie did not finish writing")
}

private func writeFixturePoster(to url: URL, width: Int, height: Int) {
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    context?.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.6, alpha: 1))
    context?.fill(CGRect(x: 0, y: 0, width: width, height: height))
    guard let image = context?.makeImage(),
          let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else {
        check(false, "could not build the fixture poster"); return
    }
    CGImageDestinationAddImage(destination, image, nil)
    check(CGImageDestinationFinalize(destination), "fixture poster was not written")
}

private func colorFrame(red: Bool) -> CVReadOnlyPixelBuffer {
    CVReadOnlyPixelBuffer(unsafeBuffer: colorPixelBuffer(red: red))
}

private func colorPixelBuffer(red: Bool) -> CVPixelBuffer {
    var buffer: CVPixelBuffer?
    let attributes: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [:]]
    check(CVPixelBufferCreate(nil, 64, 64, kCVPixelFormatType_32BGRA, attributes as CFDictionary, &buffer) == kCVReturnSuccess,
          "could not create a raw scene frame")
    let pixel = buffer!
    CVPixelBufferLockBaseAddress(pixel, [])
    let bytes = CVPixelBufferGetBaseAddress(pixel)!.assumingMemoryBound(to: UInt8.self)
    for y in 0 ..< 64 {
        for x in 0 ..< 64 {
            let offset = y * CVPixelBufferGetBytesPerRow(pixel) + x * 4
            bytes[offset] = red ? 0 : 255
            bytes[offset + 1] = 0
            bytes[offset + 2] = red ? 255 : 0
            bytes[offset + 3] = 255
        }
    }
    CVPixelBufferUnlockBaseAddress(pixel, [])
    return pixel
}

private func snapshotMatches(_ surface: IOSurface, red: Bool) -> Bool {
    IOSurfaceLock(surface, .readOnly, nil)
    defer { IOSurfaceUnlock(surface, .readOnly, nil) }
    let bytes = IOSurfaceGetBaseAddress(surface).assumingMemoryBound(to: UInt8.self)
    return red ? bytes[2] > 200 && bytes[0] < 30 : bytes[0] > 200 && bytes[2] < 30
}

@MainActor private func displaysFrame(_ video: VideoRenderer, red: Bool) async -> Bool {
    // Renderer readiness precedes the compositor publishing its displayed pixel buffer.
    for _ in 0 ..< 100 {
        if let surface = video.snapshot(), snapshotMatches(surface, red: red) {
            return true
        }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return false
}

@main struct Probe {
    @MainActor static func main() async {
        let resetSchedule = RetrySchedule()
        let video = VideoRenderer { _, delay, work in resetSchedule.record(delay, work) }
        let log = FailureLog()
        await video.fixtureArm { log.record($0) }
        video.fixtureNotify()
        await video.fixtureDrain()
        check(log.count == 1, "post-ready async decode failure did not report")
        video.fixtureNotify()
        await video.fixtureDrain()
        check(log.count == 1, "duplicate failure reported twice")
        await video.fixtureArm { log.record($0) }
        await video.fixtureStaleNotificationThenSwitch { log.record($0) }
        await video.fixtureDrain()
        check(log.count == 1, "old notification reached replacement playback")
        video.fixtureNotify()
        await video.fixtureDrain()
        check(log.count == 2, "new generation failure not reported")
        video.stopSync()
        let hasSource = await video.fixtureHasSource()
        check(!hasSource, "stop retains resumable source")
        video.fixtureNotify()
        await video.fixtureDrain()
        check(log.count == 2, "stopped playback received failure")
        await video.fixtureSetClock(123)
        video.start(url: URL(fileURLWithPath: "/loomscreen-fixture-nonexistent.mov"))
        await video.fixtureDrain()
        let restartedSource = await video.fixtureHasSource()
        let restartedClock = await video.fixtureClockSeconds()
        check(restartedSource, "explicit start did not restore the supplied source")
        check(abs(restartedClock) < 0.001, "stop then start retained the previous timeline")
        video.stopSync()
        let reclaimLog = FailureLog()
        await video.fixtureArm { reclaimLog.record($0) }
        let (reclaimContinues, reclaimLatched) = await video.fixturePumpStatus(.failed, requiresFlush: true)
        check(!reclaimContinues, "pump kept feeding a reclaimed decoder")
        check(!reclaimLatched && reclaimLog.count == 0, "decoder reclaim latched a terminal failure and blocks flush recovery")
        let (failedContinues, failedLatched) = await video.fixturePumpStatus(.failed, requiresFlush: false)
        check(!failedContinues && failedLatched && reclaimLog.count == 1, "terminal decode failure was not reported")
        video.stopSync()
        let sceneThenVideo = VideoRenderer()
        sceneThenVideo.enqueueRenderedFrame(colorFrame(red: true), first: true, isCurrent: { true }, onFirstFrame: nil)
        sceneThenVideo.rampRate(to: 1, duration: 0.05)
        try? await Task.sleep(for: .seconds(1))
        let sceneClock = await sceneThenVideo.fixtureClockSeconds()
        check(sceneClock > 0.1, "scene playback never advanced the clock")
        sceneThenVideo.stop()
        sceneThenVideo.start(url: URL(fileURLWithPath: "/loomscreen-fixture-nonexistent.mov"))
        await sceneThenVideo.fixtureDrain()
        let videoClock = await sceneThenVideo.fixtureClockSeconds()
        check(abs(videoClock) < 0.001, "a video after a scene inherited the scene's \(videoClock)s timeline")
        sceneThenVideo.stopSync()
        let resumed = VideoRenderer()
        let staleReleaseArmed = await resumed.fixtureResumeKeepsDeepPauseArmed()
        check(!staleReleaseArmed, "resuming within the still window left the decoder release armed")
        let releasedWhilePlaying = await resumed.fixtureDeepPauseWhilePlaying()
        check(!releasedWhilePlaying, "a decoder release fired during playback and froze the frame")
        resumed.stopSync()

        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("loomscreen-renderer-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let movieURL = scratch.appendingPathComponent("retry.mov")
        await writeFixtureMovie(to: movieURL)
        let schedule = RetrySchedule()
        let retrying = VideoRenderer { _, delay, work in schedule.record(delay, work) }
        let retryLog = FailureLog()
        retrying.start(url: movieURL, initialRate: 0, onFailure: { retryLog.record($0) })
        await retrying.fixtureDrain()
        let backoff: [TimeInterval] = [0.5, 1, 2, 4, 8]
        for attempt in backoff.indices {
            retrying.fixtureNotify()
            retrying.fixtureNotify()
            await retrying.fixtureDrain()
            check(schedule.delays == Array(backoff.prefix(attempt + 1)), "decode retry \(attempt) scheduled \(schedule.delays)")
            check(retryLog.count == 0, "a decode failure with retries left was reported as \(retryLog.codes)")
            guard let work = schedule.last else { check(false, "no decode retry was scheduled"); return }
            await retrying.fixtureRun(work)
        }
        retrying.fixtureNotify()
        await retrying.fixtureDrain()
        check(schedule.delays == backoff, "a sixth decode retry was scheduled")
        check(retryLog.codes == ["video.decoderFailed"], "exhausted decode retries reported \(retryLog.codes)")
        retrying.stopSync()

        let timeoutLog = FailureLog()
        let stalled = VideoRenderer { _, _, _ in }
        await stalled.fixtureFirstFrameTimeout(retriesAtArm: 3, retriesSpent: 3, retryQueued: true) { timeoutLog.record($0) }
        check(timeoutLog.count == 0, "first-frame timeout fired while a decode retry was queued: \(timeoutLog.codes)")
        await stalled.fixtureFirstFrameTimeout(retriesAtArm: 3, retriesSpent: 4, retryQueued: false) { timeoutLog.record($0) }
        check(timeoutLog.count == 0, "first-frame timeout fired before a decode retry had its own wait: \(timeoutLog.codes)")
        await stalled.fixtureFirstFrameTimeout(retriesAtArm: 4, retriesSpent: 4, retryQueued: false) { timeoutLog.record($0) }
        check(timeoutLog.codes == ["video.firstFrameTimeout"], "a stall after the last decode retry reported \(timeoutLog.codes)")
        stalled.stopSync()

        let cancelSchedule = RetrySchedule()
        let cancelling = VideoRenderer { _, delay, work in cancelSchedule.record(delay, work) }
        cancelling.start(url: movieURL, initialRate: 0)
        await cancelling.fixtureDrain()
        cancelling.fixtureNotify()
        await cancelling.fixtureDrain()
        guard let beforeTeardown = cancelSchedule.last else { check(false, "no decode retry before teardown"); return }
        cancelling.stopSync()
        check(beforeTeardown.isCancelled, "teardown left a decode retry pending")
        cancelling.start(url: movieURL, initialRate: 0)
        await cancelling.fixtureDrain()
        cancelling.fixtureNotify()
        await cancelling.fixtureDrain()
        guard let beforeSwitch = cancelSchedule.last, beforeSwitch !== beforeTeardown else {
            check(false, "no decode retry before the content switch"); return
        }
        check(cancelSchedule.delays == [0.5, 0.5], "a new start inherited spent decode retries: \(cancelSchedule.delays)")
        cancelling.start(url: movieURL, initialRate: 0)
        await cancelling.fixtureDrain()
        check(beforeSwitch.isCancelled, "switching content left the previous decode retry pending")
        cancelling.stopSync()

        let posterURL = scratch.appendingPathComponent("poster.png")
        writeFixturePoster(to: posterURL, width: 6000, height: 3375)
        let fitted = StillFrameFactory.decodeImage(at: posterURL, maxPixelSize: 1920)
        check(fitted.map { max($0.width, $0.height) <= 1920 } == true, "poster decoded above the target surface size")
        let capped = SnapshotFactory.makeIOSurface(imageURL: posterURL)
        check(capped.map { max($0.width, $0.height) <= 4096 } == true, "poster snapshot decoded above the 4096 cap")
        let cappedForHugeTarget = StillFrameFactory.decodeImage(at: posterURL, maxPixelSize: 8000)
        check(cappedForHugeTarget.map { max($0.width, $0.height) <= 4096 } == true, "poster decoded above the 4096 cap")

        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 64, height: 64), styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView?.wantsLayer = true
        window.contentView?.layer = video.layer
        window.orderFrontRegardless()
        defer { video.stopSync(); window.orderOut(nil) }
        let rawReady = FailureLog()
        video.enqueueRenderedFrame(colorFrame(red: true), first: true, isCurrent: { true }, onFirstFrame: { rawReady.record("ready") })
        for _ in 0 ..< 100 where rawReady.count == 0 {
            try? await Task.sleep(for: .milliseconds(20))
        }
        check(rawReady.count == 1, "raw scene frame never became ready")
        let displayedRed = await displaysFrame(video, red: true)
        check(displayedRed, "snapshot does not match the displayed scene frame")
        video.enqueueRenderedFrame(colorFrame(red: false), first: false, isCurrent: { false }, onFirstFrame: {})
        await video.fixtureDrain()
        guard let unchanged = video.snapshot() else { check(false, "stale frame discarded the displayed snapshot"); return }
        check(snapshotMatches(unchanged, red: true), "a stale scene task replaced the displayed frame")
        await video.fixtureArmRetry(retriesSpent: 3, baselineIsDisplayedFrame: true, url: movieURL)
        video.fixtureNotify()
        await video.fixtureDrain()
        check(resetSchedule.delays == [4], "a retry that showed no new frame changed the backoff: \(resetSchedule.delays)")
        await video.fixtureArmRetry(retriesSpent: 3, baselineIsDisplayedFrame: false, url: movieURL)
        video.fixtureNotify()
        await video.fixtureDrain()
        check(resetSchedule.delays == [4, 0.5], "a retry that showed a new frame kept its spent attempts: \(resetSchedule.delays)")
        guard let restart = resetSchedule.last else { check(false, "no pending decode retry"); return }
        await video.fixtureSetClock(0)
        await video.fixtureRun(restart)
        let displayedBlue = await displaysFrame(video, red: false)
        check(displayedBlue, "decode retry did not replace the stale scene frame with a frame from the movie")
        print("PASS: controlled VideoRenderer lifecycle, decode retry and poster size assertions")
    }
}
