@preconcurrency import AVFoundation
import CoreImage
import CoreMedia
import CoreVideo
import Foundation
@preconcurrency import IOSurface
import os.log
import QuartzCore

/// Feeds one surface's AVSampleBufferDisplayLayer from an AVAssetReader, with
/// a CMTimebase as the playback clock so rate changes (and the ease-to-still
/// ramp) come for free (contract §5, §8).
///
/// `@unchecked Sendable` is carried by `queue`: every stored property below is
/// read and written only from it, and the public entry points hop onto it
/// rather than mutating from the caller's thread. The one object touched from
/// two queues is `displayLayer` — CALayer mutation is done inside a
/// CATransaction, and AVFoundation documents `sampleBufferRenderer` as safe to
/// enqueue from a background thread (AVSampleBufferDisplayLayer.h:245).
final class VideoRenderer: @unchecked Sendable {
    private let displayLayer: AVSampleBufferDisplayLayer
    /// Taken once on the main actor and used from `queue` thereafter: the
    /// layer type is NS_SWIFT_UI_ACTOR, but the renderer it vends is not, and
    /// AVFoundation documents it as safe to enqueue into from a background
    /// thread (AVSampleBufferDisplayLayer.h:245).
    private let renderer: AVSampleBufferVideoRenderer
    private let queue = DispatchQueue(label: "com.loomscreen.wallpaper.render")
    private var timebase: CMTimebase?
    private var reader: AVAssetReader?
    private var output: AVAssetReaderTrackOutput?
    private var asset: AVURLAsset?
    private var ptsOffset: CMTime = .zero
    private var maxSampleEnd: CMTime = .zero
    private var firstFrameHandler: (@Sendable () -> Void)?
    private var failureHandler: (@Sendable (String) -> Void)?
    private var failureReported = false
    private var requestGeneration: UInt64 = 0
    private var didSignalFirstFrame = false
    /// A live scene frame was shown; scene playback never sets `sourceURL` or `didSignalFirstFrame`.
    private var presentedRenderedFrame = false
    private var currentRate: Double = 0
    /// What the policy last asked for. The first frame must land on this, not
    /// on a hardcoded 1: an update can arrive before the first frame (lock
    /// screen easing in with "still on desktop"), and forcing 1 there plays a
    /// wallpaper the policy just stopped.
    private var desiredRate: Double = 1
    private var rampTimer: DispatchSourceTimer?
    private var deepPauseTimer: (any DispatchSourceTimer)?
    /// Kept so a deep-paused renderer can rebuild its pipeline on resume.
    private var sourceURL: URL?
    private var isDeepPaused = false
    /// In-asset position captured when the pipeline was dropped. The timebase
    /// runs on the shifted (looped) timeline, so this is `time - ptsOffset` —
    /// resuming must not feed the absolute clock back in as a file position.
    private var deepPauseResumePosition: CMTime = .zero
    private var decoderLossObserver: (any NSObjectProtocol)?
    private var decodeFailureObserver: (any NSObjectProtocol)?
    private var decodeRetryCount = 0
    private var decodeRetryWork: DispatchWorkItem?
    private var retryInFlight = false
    private var retryBaselineFrame: IOSurfaceID?
    private let scheduleRetry: @Sendable (DispatchQueue, TimeInterval, DispatchWorkItem) -> Void
    private static let maxDecodeRetries = 5

    var layer: CALayer { displayLayer }

    /// Uses the displayed buffer, including live scene frames; no second video decoder or stale clock poster.
    func snapshot() -> IOSurface? {
        queue.sync {
            guard let buffer = renderer.displayedPixelBuffer() else { return nil }
            let image = CIImage(cvPixelBuffer: buffer)
            guard let rendered = CIContext().createCGImage(image, from: image.extent) else { return nil }
            return SnapshotFactory.makeIOSurface(image: rendered)
        }
    }

    init(scheduleRetry: @escaping @Sendable (DispatchQueue, TimeInterval, DispatchWorkItem) -> Void = { queue, delay, work in
        queue.asyncAfter(deadline: .now() + delay, execute: work)
    }) {
        self.scheduleRetry = scheduleRetry
        let prepared = Self.makeLayer()
        displayLayer = prepared.layer
        renderer = prepared.renderer
        timebase = prepared.timebase
        // The system reclaims video decoder resources from background processes
        // — "the value of this property changes to YES along with the video
        // renderer's status changing to AVQueuedSampleBufferRenderingStatusFailed
        // … clients must first reset the video renderer by calling flush"
        // (AVSampleBufferVideoRenderer.h:86-87). Nothing else clears it, so
        // without this the wallpaper stays on its last frame for the rest of
        // the process's life while still reporting itself healthy.
        decoderLossObserver = NotificationCenter.default.addObserver(
            forName: AVSampleBufferVideoRenderer.requiresFlushToResumeDecodingDidChangeNotification,
            object: renderer,
            queue: nil
        ) { [weak self] _ in self?.handleDecoderLoss() }
    }

    deinit {
        if let decoderLossObserver {
            NotificationCenter.default.removeObserver(decoderLossObserver)
        }
        if let decodeFailureObserver {
            NotificationCenter.default.removeObserver(decodeFailureObserver)
        }
    }

    private func observeDecodeFailures(generation: UInt64) {
        if let decodeFailureObserver {
            NotificationCenter.default.removeObserver(decodeFailureObserver)
        }
        decodeFailureObserver = NotificationCenter.default.addObserver(
            forName: AVSampleBufferVideoRenderer.didFailToDecodeNotification,
            object: renderer,
            queue: nil
        ) { [weak self] _ in
            self?.queue.async { [weak self] in
                guard let self, requestGeneration == generation,
                      sourceURL != nil, !isDeepPaused,
                      !renderer.requiresFlushToResumeDecoding else { return }
                handleDecodeFailure()
            }
        }
    }

    private func handleDecodeFailure() {
        guard !failureReported, decodeRetryWork == nil else { return }
        if retryInFlight, let displayed = displayedSurfaceID, displayed != retryBaselineFrame {
            decodeRetryCount = 0
        }
        retryInFlight = false
        retryBaselineFrame = nil
        guard decodeRetryCount < Self.maxDecodeRetries else {
            reportFailure("video.decoderFailed")
            return
        }
        let delay = 0.5 * pow(2, Double(decodeRetryCount))
        decodeRetryCount += 1
        renderer.stopRequestingMediaData()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            decodeRetryWork = nil
            guard !isDeepPaused, sourceURL != nil else { return }
            retryInFlight = true
            retryBaselineFrame = displayedSurfaceID
            renderer.flush()
            rebuildPipelineAtClock()
            wpxLog.info("decode failed — retry \(self.decodeRetryCount, privacy: .public) rebuilt the pipeline")
        }
        decodeRetryWork = work
        scheduleRetry(queue, delay, work)
    }

    private var displayedSurfaceID: IOSurfaceID? {
        renderer.displayedPixelBuffer()
            .flatMap { CVPixelBufferGetIOSurface($0)?.takeUnretainedValue() }
            .map { IOSurfaceGetID($0) }
    }

    private func cancelDecodeRetry() {
        decodeRetryWork?.cancel()
        decodeRetryWork = nil
        decodeRetryCount = 0
        retryInFlight = false
        retryBaselineFrame = nil
    }

    private func handleDecoderLoss() {
        queue.async { [weak self] in
            guard let self, sourceURL != nil, !failureReported,
                  renderer.requiresFlushToResumeDecoding else { return }
            renderer.flush()
            // A flush resets decoder state, so the next buffer has to be a sync
            // sample (AVSampleBufferVideoRenderer.h:140). Reopening the reader
            // at the clock's in-asset position gives one: AVAssetReader backs a
            // non-zero `timeRange.start` up to the preceding sync sample
            // (measured 2026-08-29). A deep-paused renderer has no pipeline to
            // rebuild — its resume already opens a fresh reader.
            guard !isDeepPaused else { return }
            rebuildPipelineAtClock()
            wpxLog.info("decoder reclaimed — flushed and rebuilt the pipeline")
        }
    }

    private func rebuildPipelineAtClock() {
        guard let sourceURL else { return }
        renderer.stopRequestingMediaData()
        reader?.cancelReading()
        reader = nil
        output = nil
        let inAsset = CMTimeSubtract(timebase.map { CMTimebaseGetTime($0) } ?? .zero, ptsOffset)
        openReader(url: sourceURL, from: CMTimeCompare(inAsset, .zero) > 0 ? inAsset : .zero)
    }

    /// The three objects leave the main actor exactly once, into the single
    /// instance that owns them; nothing on main keeps a reference afterwards.
    private struct Prepared: @unchecked Sendable {
        let layer: AVSampleBufferDisplayLayer
        let renderer: AVSampleBufferVideoRenderer
        let timebase: CMTimebase?
    }

    /// All layer setup happens here, on the main actor, because
    /// AVSampleBufferDisplayLayer is declared NS_SWIFT_UI_ACTOR. Everything
    /// after this point goes through `renderer`, which is not isolated.
    private static func makeLayer() -> Prepared {
        let work: @MainActor () -> Prepared = {
            let layer = AVSampleBufferDisplayLayer()
            layer.videoGravity = .resizeAspectFill
            layer.isOpaque = true
            // Apple's own wallpaper layers set this; without it the layer paints
            // opaque black before its first frame composites (contract §5).
            let sel = NSSelectorFromString("_setDisallowsVideoLayerDisplayCompositing:")
            if layer.responds(to: sel) {
                layer.perform(sel, with: NSNumber(value: true))
            }
            var tb: CMTimebase?
            CMTimebaseCreateWithSourceClock(allocator: kCFAllocatorDefault,
                                            sourceClock: CMClockGetHostTimeClock(),
                                            timebaseOut: &tb)
            if let tb {
                CMTimebaseSetRate(tb, rate: 0)
                CMTimebaseSetTime(tb, time: .zero)
                layer.controlTimebase = tb
            }
            return Prepared(layer: layer, renderer: layer.sampleBufferRenderer, timebase: tb)
        }
        // Surfaces are created on the lifecycle queue, which never blocks the
        // main thread, so this hop cannot deadlock.
        if Thread.isMainThread {
            return MainActor.assumeIsolated(work)
        }
        return DispatchQueue.main.sync { MainActor.assumeIsolated(work) }
    }

    /// Show a still immediately. Must be an IOSurface-backed sample buffer —
    /// a CALayer.contents CGImage does not composite in a remote context
    /// (contract §5, RE-confirmed upstream).
    /// Synchronous on purpose: acquire must not reply until this still is on
    /// screen (contract §3.1). The render queue never calls back into the
    /// lifecycle queue synchronously, so this cannot deadlock.
    /// Seeds the layer and — this is the part that matters — waits until the
    /// layer reports it has something to show. `enqueue` is asynchronous, so
    /// replying to acquire right after it hands the Agent a context whose
    /// surface has never been written: an all-zero YUV surface composites as
    /// flat green, which is the flash seen when switching to our wallpaper.
    /// `posterURL` nil (or undecodable) falls back to black — a seeded black
    /// frame is still infinitely better than an unwritten surface.
    func enqueueStill(posterURL: URL?, size: CGSize) {
        queue.sync {
            let buffer = posterURL.flatMap { StillFrameFactory.makeSampleBuffer(imageURL: $0, size: size) }
                ?? StillFrameFactory.makeSampleBuffer(color: CGColor(gray: 0, alpha: 1), size: size)
            guard let buffer else { return }
            renderer.enqueue(buffer)
        }
        waitForFirstDisplay()
    }

    /// A live scene supplies an already-rendered IOSurface instead of a compressed video sample.
    func enqueueRenderedFrame(_ pixelBuffer: CVReadOnlyPixelBuffer, first: Bool,
                              isCurrent: @escaping @Sendable () -> Bool,
                              onFirstFrame: (@Sendable () -> Void)?,
                              onFrame: (@Sendable () -> Void)? = nil) {
        queue.async { [self] in
            guard isCurrent() else { return }
            pixelBuffer.withUnsafeBuffer { buffer in
                var format: CMVideoFormatDescription?
                guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault,
                                                                   imageBuffer: buffer, formatDescriptionOut: &format) == noErr, let format else { return }
                var sample: CMSampleBuffer?
                var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
                guard CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault,
                                                               imageBuffer: buffer, formatDescription: format, sampleTiming: &timing,
                                                               sampleBufferOut: &sample) == noErr, let sample else { return }
                if first {
                    renderer.flush()
                    presentedRenderedFrame = true
                    if let timebase {
                        CMTimebaseSetRate(timebase, rate: 0)
                    }
                }
                if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
                   CFArrayGetCount(attachments) > 0 {
                    let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
                    CFDictionarySetValue(dict, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                         Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
                }
                guard renderer.isReadyForMoreMediaData else { return }
                renderer.enqueue(sample)
                if first {
                    waitForFirstDisplay()
                    if isCurrent(), isLayerReadyForDisplay() {
                        onFirstFrame?()
                        onFrame?()
                    }
                } else if isCurrent() {
                    onFrame?()
                }
            }
        }
    }

    /// Bounded wait — a wallpaper switch must not hang on a layer that never
    /// reports ready, and one dropped frame beats a stalled Settings panel.
    private func waitForFirstDisplay(timeout: TimeInterval = 0.5) {
        let start = Date()
        let deadline = start.addingTimeInterval(timeout)
        while Date() < deadline {
            if isLayerReadyForDisplay() {
                let ms = Int(Date().timeIntervalSince(start) * 1000)
                wpxLog.info("seed still on screen after \(ms, privacy: .public)ms")
                return
            }
            usleep(4000)
        }
        wpxLog.info("still frame did not report ready within \(timeout, privacy: .public)s")
    }

    private func isLayerReadyForDisplay() -> Bool {
        let layer = displayLayer
        let read: @MainActor () -> Bool = { layer.isReadyForDisplay }
        if Thread.isMainThread {
            return MainActor.assumeIsolated(read)
        }
        return DispatchQueue.main.sync { MainActor.assumeIsolated(read) }
    }

    func start(url: URL, initialRate: Double = 1,
               onFirstFrame: (@Sendable () -> Void)? = nil,
               onFailure: (@Sendable (String) -> Void)? = nil) {
        queue.async { [weak self] in
            guard let self else { return }
            // Switching videos reuses this renderer (a fresh layer would not
            // composite in an already-hosted context, contract §5), so the
            // previous pump has to be torn down first: requesting media data
            // twice without stopping is an AVFoundation contract violation and
            // would leave two readers feeding one layer.
            renderer.stopRequestingMediaData()
            reader?.cancelReading()
            reader = nil
            output = nil
            cancelDeepPauseTimer()
            cancelDecodeRetry()
            // A still-running ease from the previous video must not keep
            // steering the new video's clock.
            cancelRamp()
            // On a switch the timebase has been running for as long as the old
            // video played; the new video's samples start at PTS 0 and would
            // all be judged hours late, so drop the queued tail (the displayed
            // frame stays) and wind the clock back before the new pump starts.
            // The first start after the poster seed must NOT flush — the seed
            // may not have displayed yet and flushing would un-seed the surface.
            if sourceURL != nil || didSignalFirstFrame || presentedRenderedFrame {
                presentedRenderedFrame = false
                renderer.flush()
                if let timebase {
                    CMTimebaseSetRate(timebase, rate: 0)
                    CMTimebaseSetTime(timebase, time: .zero)
                }
                currentRate = 0
            }
            ptsOffset = .zero
            maxSampleEnd = .zero
            firstFrameHandler = onFirstFrame
            failureHandler = onFailure
            failureReported = false
            requestGeneration &+= 1
            observeDecodeFailures(generation: requestGeneration)
            let generation = requestGeneration
            desiredRate = initialRate
            didSignalFirstFrame = false
            sourceURL = url
            isDeepPaused = false
            openReader(url: url)
            armFirstFrameTimeout(generation: generation)
        }
    }

    private func armFirstFrameTimeout(generation: UInt64) {
        let retriesAtArm = decodeRetryCount
        queue.asyncAfter(deadline: .now() + 5) { [weak self] in
            self?.firstFrameTimeoutFired(generation: generation, retriesAtArm: retriesAtArm)
        }
    }

    private func firstFrameTimeoutFired(generation: UInt64, retriesAtArm: Int) {
        guard requestGeneration == generation, !didSignalFirstFrame, failureHandler != nil else { return }
        guard decodeRetryWork == nil, decodeRetryCount == retriesAtArm else {
            armFirstFrameTimeout(generation: generation)
            return
        }
        reportFailure("video.firstFrameTimeout")
    }

    private func openReader(url: URL, from startTime: CMTime = .zero) {
        let asset = AVURLAsset(url: url)
        self.asset = asset
        guard let track = loadFirstVideoTrack(asset) else {
            reportFailure("video.trackUnavailable")
            return
        }
        do {
            let reader = try AVAssetReader(asset: asset)
            if startTime > .zero {
                // Resuming a deep-paused wallpaper: read on from where the
                // still froze, not from the top of the file. timeRange only
                // filters — samples keep their file PTS — so `ptsOffset` must
                // stay whatever the loop seam accumulated: adding the start
                // again would double-shift every sample past the clock.
                reader.timeRange = CMTimeRange(start: startTime, duration: .positiveInfinity)
            }
            // nil outputSettings passes compressed samples straight through.
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else { reportFailure("video.unsupportedTrack"); return }
            reader.add(output)
            guard reader.startReading() else {
                reportFailure("video.readerFailed")
                return
            }
            self.reader = reader
            self.output = output
            requestMedia()
        } catch {
            reportFailure("video.readerUnavailable")
        }
    }

    /// Blocks the render queue until the track metadata is in. Called only at
    /// open time, on a local file, before any frame is due — and the semaphore
    /// is what publishes the callback's write to this thread.
    private func loadFirstVideoTrack(_ asset: AVURLAsset) -> AVAssetTrack? {
        final class Box: @unchecked Sendable { var track: AVAssetTrack? }
        let box = Box()
        let semaphore = DispatchSemaphore(value: 0)
        asset.loadTracks(withMediaType: .video) { tracks, _ in
            box.track = tracks?.first
            semaphore.signal()
        }
        guard semaphore.wait(timeout: .now() + 5) == .success else {
            wpxLog.error("track load timed out")
            return nil
        }
        return box.track
    }

    private func requestMedia() {
        renderer.requestMediaDataWhenReady(on: queue) { [weak self] in
            guard let self else { return }
            while self.renderer.isReadyForMoreMediaData {
                guard let output = self.output,
                      let sample = output.copyNextSampleBuffer() else {
                    self.loopIfFinished()
                    return
                }
                if let shifted = self.shift(sample) {
                    self.renderer.enqueue(shifted)
                    guard pumpMayContinue(
                        status: renderer.status,
                        requiresFlush: renderer.requiresFlushToResumeDecoding
                    ) else { return }
                    if CMSampleBufferGetNumSamples(shifted) > 0 {
                        signalFirstFrameIfNeeded()
                    }
                }
            }
        }
    }

    /// False once the pump must stop feeding the current pipeline.
    private func pumpMayContinue(status: AVQueuedSampleBufferRenderingStatus, requiresFlush: Bool) -> Bool {
        guard status == .failed else { return true }
        // Decoder reclaim also reads `.failed`; `handleDecoderLoss` rebuilds it and is skipped once the latch is set.
        if !requiresFlush {
            handleDecodeFailure()
        }
        return false
    }

    /// Loop seam: offset every sample past the previous run's end so DTS/PTS
    /// stay monotonic (B-frames make the last PTS unreliable, so track the max
    /// sample end rather than the last one).
    private func shift(_ sample: CMSampleBuffer) -> CMSampleBuffer? {
        let pts = CMSampleBufferGetPresentationTimeStamp(sample)
        let duration = CMSampleBufferGetDuration(sample)
        // Zero-sample buffers are edit-list markers, not frames. A file with a
        // trailing empty edit ends with one carrying the asset's full duration
        // (measured 2026-08-29), and letting it set `maxSampleEnd` parks the
        // next loop that far past the last real frame — a freeze on every seam.
        if pts.isValid, CMSampleBufferGetNumSamples(sample) > 0 {
            let end = duration.isValid ? CMTimeAdd(pts, duration) : pts
            let shiftedEnd = CMTimeAdd(end, ptsOffset)
            if CMTimeCompare(shiftedEnd, maxSampleEnd) > 0 { maxSampleEnd = shiftedEnd }
        }
        guard ptsOffset != .zero else { return sample }
        var timing = CMSampleTimingInfo()
        guard CMSampleBufferGetSampleTimingInfo(sample, at: 0, timingInfoOut: &timing) == noErr else {
            return sample
        }
        if timing.presentationTimeStamp.isValid {
            timing.presentationTimeStamp = CMTimeAdd(timing.presentationTimeStamp, ptsOffset)
        }
        if timing.decodeTimeStamp.isValid {
            timing.decodeTimeStamp = CMTimeAdd(timing.decodeTimeStamp, ptsOffset)
        }
        var copy: CMSampleBuffer?
        CMSampleBufferCreateCopyWithNewTiming(allocator: kCFAllocatorDefault,
                                              sampleBuffer: sample,
                                              sampleTimingEntryCount: 1,
                                              sampleTimingArray: &timing,
                                              sampleBufferOut: &copy)
        return copy ?? sample
    }

    private func loopIfFinished() {
        guard let reader else { return }
        if reader.status == .failed {
            reportFailure("video.readFailed"); return
        }
        guard reader.status == .completed, let url = asset?.url else { return }
        guard didSignalFirstFrame else { reportFailure("video.noFrames"); return }
        ptsOffset = maxSampleEnd
        self.reader = nil
        self.output = nil
        openReader(url: url)
    }

    private func reportFailure(_ code: String) {
        guard !failureReported else { return }
        failureReported = true
        renderer.stopRequestingMediaData()
        firstFrameHandler = nil
        wpxLog.error("playback failed: \(code, privacy: .public)")
        failureHandler?(code)
    }

    private func signalFirstFrameIfNeeded() {
        guard !didSignalFirstFrame else { return }
        didSignalFirstFrame = true
        CATransaction.flush()
        if currentRate == 0 {
            if desiredRate > 0, let timebase {
                CMTimebaseSetRate(timebase, rate: desiredRate)
                currentRate = desiredRate
            } else {
                // The policy asked for a still before the first frame arrived
                // (ease-to-still, idle): stay parked, but arm the decoder
                // release — nothing else will, since no rate change follows.
                scheduleDeepPause()
            }
        }
        let handler = firstFrameHandler
        firstFrameHandler = nil
        handler?()
    }

    // MARK: - Deep pause

    /// A paused renderer still owns an AVAssetReader and a hardware video
    /// decoder. With "ease to a still" that is the whole session, so drop the
    /// pipeline once the wallpaper has been motionless for a while — the last
    /// frame stays on screen because the layer keeps it.
    private static let deepPauseDelay: TimeInterval = 30

    private func scheduleDeepPause() {
        cancelDeepPauseTimer()
        guard !isDeepPaused, reader != nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + Self.deepPauseDelay)
        timer.setEventHandler { [weak self] in self?.enterDeepPause() }
        deepPauseTimer = timer
        timer.resume()
    }

    private func cancelDeepPauseTimer() {
        deepPauseTimer?.cancel()
        deepPauseTimer = nil
    }

    private func enterDeepPause() {
        cancelDeepPauseTimer()
        guard !isDeepPaused, desiredRate == 0, currentRate == 0, rampTimer == nil, let reader else { return }
        renderer.stopRequestingMediaData()
        reader.cancelReading()
        self.reader = nil
        output = nil
        // The clock has been parked for `deepPauseDelay`, so the renderer holds
        // a full queue of frames ahead of it — the same frames the rebuilt
        // reader re-reads on resume, at the same timestamps. Dropping them also
        // releases the decoded frames deep pause exists to release; a plain
        // flush keeps the displayed image (AVSampleBufferVideoRenderer.h:134).
        renderer.flush()
        isDeepPaused = true
        // The timebase runs on the looped timeline (ptsOffset per completed
        // loop); the reader needs the position inside the file.
        let now = timebase.map { CMTimebaseGetTime($0) } ?? .zero
        let inAsset = CMTimeSubtract(now, ptsOffset)
        deepPauseResumePosition = CMTimeCompare(inAsset, .zero) > 0 ? inAsset : .zero
        wpxLog.info("deep pause — decoder released")
    }

    /// Rebuilds the pipeline from where the still froze, so resuming continues
    /// there instead of snapping back to the start.
    private func resumeFromDeepPause() {
        guard isDeepPaused, let sourceURL else { return }
        isDeepPaused = false
        didSignalFirstFrame = true
        openReader(url: sourceURL, from: deepPauseResumePosition)
        wpxLog.info("deep pause ended — pipeline rebuilt")
    }

    /// Ease the rate over `duration` — this is what reads as the wallpaper
    /// "settling into a still" rather than cutting to a frozen frame.
    func rampRate(to target: Double, duration: TimeInterval = 2.0) {
        queue.async { [weak self] in self?.rampRateOnQueue(to: target, duration: duration) }
    }

    private func rampRateOnQueue(to target: Double, duration: TimeInterval) {
        guard let timebase else { return }
        cancelRamp()
        if target > 0 {
            cancelDeepPauseTimer()
        }
        desiredRate = target
        // A deep-paused renderer has no reader — ramping only the timebase
        // would "resume" into a permanent freeze-frame (every policy update
        // funnels through here, so this is the main wake-up path).
        if target > 0, isDeepPaused { resumeFromDeepPause() }
        let start = currentRate
        guard abs(target - start) > 0.001 else { return }
        // A dead-stop 0 start never advances; nudge it so easing has an effect.
        if start == 0, target > 0 {
            CMTimebaseSetRate(timebase, rate: 0.01)
            currentRate = 0.01
        }
        let steps = max(1, Int(duration * 120))
        var step = 0
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: duration / Double(steps))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            step += 1
            let t = min(1.0, Double(step) / Double(steps))
            let eased = t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2
            let rate = start + (target - start) * eased
            CMTimebaseSetRate(timebase, rate: rate)
            self.currentRate = rate
            if t >= 1.0 {
                self.cancelRamp()
                // Landing on a still is what arms the decoder release.
                if rate == 0 { self.scheduleDeepPause() }
            }
        }
        rampTimer = timer
        timer.resume()
    }

    private func cancelRamp() {
        rampTimer?.cancel()
        rampTimer = nil
    }

    func stop() {
        queue.async { [weak self] in self?.stopOnQueue() }
    }

    /// Teardown wants the pump provably quiet before the remote context goes
    /// away, so this one blocks. Lifecycle → render queue sync is safe: the
    /// render queue never calls back into the lifecycle queue synchronously
    /// (same argument as `enqueueStill`).
    func stopSync() {
        queue.sync { self.stopOnQueue() }
    }

    private func stopOnQueue() {
        requestGeneration &+= 1
        if let decodeFailureObserver {
            NotificationCenter.default.removeObserver(decodeFailureObserver)
            self.decodeFailureObserver = nil
        }
        failureHandler = nil
        firstFrameHandler = nil
        cancelRamp()
        cancelDeepPauseTimer()
        cancelDecodeRetry()
        renderer.stopRequestingMediaData()
        reader?.cancelReading()
        reader = nil
        output = nil
        asset = nil
        sourceURL = nil
    }
}
