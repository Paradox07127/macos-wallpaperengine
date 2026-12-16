#if !LITE_BUILD
import AVFoundation
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import LiveWallpaperCore
import Metal
import os
import QuartzCore
import simd

final class WPEVideoTextureSource {
    let scriptSourceGeneration = UUID()
    private let device: MTLDevice
    private let textureCache: CVMetalTextureCache
    private let player: AVQueuePlayer?
    /// Retained for source lifetime — looper drops item rotation if released.
    private let playerLooper: AVPlayerLooper?
    /// Resource-loader delegate is weak — hold the loader so in-memory bytes survive.
    private let inMemoryAssetLoader: InMemoryVideoAssetLoader?
    private let cleanupURL: URL?
    /// Disk-cache reclaim hook on invalidate; nil unlinks the temp file (tests).
    private let onInvalidate: (@Sendable (URL) -> Void)?
    /// Attach BEFORE the looper rotates to the item: attaching after would freeze the last frame at every wrap.
    private var itemOutputs: [(item: AVPlayerItem, output: AVPlayerItemVideoOutput)] = []
    /// Retirement is deferred two rotations (or `invalidate()`): releasing immediately would tear down a pool wrappers may still reference.
    private var retiredItemOutputs: [(item: AVPlayerItem, output: AVPlayerItemVideoOutput)] = []
    private var playerLevelOutput: AnyObject?
    /// Last player-level frame PTS — avoid re-wrapping the same buffer every tick.
    private var lastPlayerLevelPresentationTime: CMTime?
    private var latest: PublishedFrame?
    /// Staged until its NV12→BGRA pass is encoded into the scene command buffer, so a dropped buffer is never sampled unconverted.
    private var staged: StagedFrame?
    /// Arm on the scene buffer at encode; move to `pendingRetirements` only after commit — waiting on an uncommitted buffer never returns.
    private var armedRetirement: PendingFrameRetirement?
    private var isInvalidated = false

    private let conversionQueue: MTLCommandQueue
    private var conversionPipeline: MTLRenderPipelineState?
    private var conversionSetupFailed = false
    private var workingTarget: MTLTexture?
    /// HDR fallback engaged — outputs are pinned to 32BGRA for the source's lifetime.
    private var forcedBGRAOutput = false
    private var loggedUnsupportedFormat = false
    private var loggedBGRAWrapFailure = false

    enum PublishPath {
        case biPlanar
        case bgra
    }

    #if DEBUG
    private(set) var lastPublishPathForTesting: PublishPath?
    /// Counts working-texture clears: an unwritten `.private` texture's contents are not decidable, so tests pin that the clear happens.
    private(set) var workingTextureClearsForTesting = 0
    var didForceBGRAOutputForTesting: Bool { forcedBGRAOutput }
    private(set) var publishedFrameCountForTesting = 0
    var forceBGRAWrapFailureForTesting = false
    var forceWorkingTextureClearFailureForTesting = false
    var lastPlayerPresentationTimeForTesting: CMTime? {
        lastPlayerLevelPresentationTime
    }

    private(set) var bgraWrapFailuresForTesting = 0
    #endif

    private struct StagedFrame {
        let frame: PublishedFrame
        /// Nil on the BGRA path: that wrap is sampleable as-is, only the
        /// publish/retire transaction waits for the scene command buffer.
        let conversion: PendingConversion?
    }

    private struct PendingConversion {
        let pipeline: MTLRenderPipelineState
        let target: MTLTexture
        let luma: MTLTexture
        let chroma: MTLTexture
        let uniforms: WPEVideoYCbCrConversion
    }

    private struct PublishedFrame {
        let texture: MTLTexture
        /// Wrappers move to `pendingRetirements` at replacement, fenced by the scene buffer; the completed handler releases nothing (see `WPEFrameFenceFlag`).
        let retainedSourceTextures: [CVMetalTexture]
    }

    private var pendingRetirements: [PendingFrameRetirement] = []

    #if DEBUG
    var pendingRetirementCountForTesting: Int { pendingRetirements.count }

    /// Total fences ever registered: `pendingRetirements` is empty both after drain and when never fenced.
    private(set) var retirementFencesCreatedForTesting = 0
    #endif

    private let forceLegacyItemLevelOutput: Bool
    #if DEBUG
    var playerForTesting: AVQueuePlayer? {
        player
    }

    var inMemoryAssetLoaderForTesting: InMemoryVideoAssetLoader? {
        inMemoryAssetLoader
    }

    /// Runs the real publish/conversion/retirement paths with injected buffers and no AVPlayer.
    init(device: MTLDevice, commandQueue: MTLCommandQueue) throws {
        self.device = device
        conversionQueue = commandQueue
        cleanupURL = nil
        onInvalidate = nil
        forceLegacyItemLevelOutput = false
        player = nil
        playerLooper = nil
        inMemoryAssetLoader = nil
        var cache: CVMetalTextureCache?
        guard CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cache) == kCVReturnSuccess,
              let cache else {
            throw WPEMetalTextureLoaderError.textureAllocationFailed
        }
        textureCache = cache
    }
    #endif

    init(
        device: MTLDevice,
        videoURL: URL,
        commandQueue: MTLCommandQueue? = nil,
        onInvalidate: (@Sendable (URL) -> Void)? = nil,
        forceLegacyItemLevelOutputForTesting: Bool = false
    ) throws {
        self.cleanupURL = videoURL
        self.onInvalidate = onInvalidate
        self.device = device
        self.forceLegacyItemLevelOutput = forceLegacyItemLevelOutputForTesting
        guard let queue = commandQueue ?? device.makeCommandQueue() else {
            throw WPEMetalTextureLoaderError.textureAllocationFailed
        }
        self.conversionQueue = queue

        var cache: CVMetalTextureCache?
        let status = CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cache)
        guard status == kCVReturnSuccess, let cache else {
            throw WPEMetalTextureLoaderError.textureAllocationFailed
        }
        self.textureCache = cache

        let assetOptions: [String: any Sendable] = [
            AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue,
            AVURLAssetAllowsCellularAccessKey: false,
            AVURLAssetAllowsExpensiveNetworkAccessKey: false,
            AVURLAssetAllowsConstrainedNetworkAccessKey: false,
        ]
        let activeURL: URL
        let loader: InMemoryVideoAssetLoader?
        do {
            let result = try InMemoryVideoAssetLoader.load(from: videoURL)
            loader = result.loader
            activeURL = result.customURL
        } catch {
            loader = nil
            activeURL = videoURL
        }
        inMemoryAssetLoader = loader

        let asset = AVURLAsset(url: activeURL, options: assetOptions)
        if let loader {
            asset.resourceLoader.setDelegate(loader, queue: Self.resourceLoaderQueue)
        }

        let playerItem = AVPlayerItem(asset: asset)
        // No forward-buffer hint: it is inert on this path.
        playerItem.canUseNetworkResourcesForLiveStreamingWhilePaused = false

        let queuePlayer = AVQueuePlayer()
        // Do not set actionAtItemEnd = .none: the looper advances the queue and that pin would stall at the last frame. Prefetch the next looped item before wrap.
        queuePlayer.automaticallyWaitsToMinimizeStalling = true
        queuePlayer.preventsDisplaySleepDuringVideoPlayback = false
        // Frames are consumed as a Metal texture and never presented by a
        // player layer, so an AirPlay route would be meaningless — and it is
        // picked from the player regardless of what it outputs.
        queuePlayer.allowsExternalPlayback = false
        queuePlayer.isMuted = true
        queuePlayer.volume = 0
        player = queuePlayer

        // macOS 15+: attach player-level output BEFORE looper enqueues items.
        if #available(macOS 15.0, *), !forceLegacyItemLevelOutputForTesting {
            playerLevelOutput = WPEPlayerLevelVideoOutput(
                player: queuePlayer,
                pixelFormats: Self.negotiatedPixelFormats
            )
        }

        playerLooper = AVPlayerLooper(player: queuePlayer, templateItem: playerItem)

        if playerLevelOutput == nil {
            ensureItemOutputs()
        }
    }

    /// A staged frame wins over published — handed out before its conversion runs; `ensureWorkingTexture` clears new backing at allocation.
    private var currentTexture: MTLTexture? { staged?.frame.texture ?? latest?.texture }

    func texture(at time: TimeInterval) -> MTLTexture? {
        _ = time   // Wall-clock pacing comes from AVPlayer, not the scene clock.
        guard !isInvalidated else { return nil }
        guard player != nil else { return currentTexture }

        observeScriptPlaybackBoundary()
        if scriptControlled, scriptHeldAtEnd || !playbackRequested || policySuspended || unsampledPaused {
            return currentTexture
        }

        if #available(macOS 15.0, *), let playerOutput = playerLevelOutput as? WPEPlayerLevelVideoOutput {
            if let frame = playerOutput.currentFrame() {
                publishPlayerLevelFrame(pixelBuffer: frame.pixelBuffer,
                                        presentationTime: frame.presentationTime, output: playerOutput)
            }
            return currentTexture
        }

        ensureItemOutputs()
        guard let videoOutput = currentItemOutput else { return currentTexture }

        let host = CACurrentMediaTime()
        let itemTime = videoOutput.itemTime(forHostTime: host)
        guard itemTime.isValid else { return currentTexture }

        if videoOutput.hasNewPixelBuffer(forItemTime: itemTime),
           let pixelBuffer = videoOutput.copyPixelBuffer(
               forItemTime: itemTime,
               itemTimeForDisplay: nil
           ) {
            publish(pixelBuffer: pixelBuffer)
        }
        return currentTexture
    }

    func applyPerformanceProfile(_ profile: WallpaperPerformanceProfile) {
        guard !isInvalidated else { return }
        policySuspended = profile == .suspended
        if profile == .quality, !scriptControlled {
            playbackRequested = true
        }
        reconcilePlaybackIntent()
        if policySuspended {
            drainRetiredFrames()
        }
    }

    // MARK: - SceneScript playback control (`thisLayer.getVideoTexture()`)

    /// Script owns playback intent independently of policy suspension and looping.
    private var scriptControlled = false
    private var playbackRequested = false
    private var policySuspended = false
    /// Closed while no executed draw samples this video; only the parity renderer closes it.
    private var unsampledPaused = false
    private var scriptRate = 1.0
    private var scriptLoop = true
    private var scriptAcknowledgedPausedSeekTime: Double?
    private var scriptSeekCompletion: OSAllocatedUnfairLock<Bool?>?
    /// Loop count when the current seek was issued.
    private var scriptSeekLoopBaseline = 0
    /// Playhead first observed after the current seek completed; nil until then. An approximate seek lands on either side of its target.
    private var scriptSeekPlayheadBaseline: Double?

    func setUnsampledPaused(_ paused: Bool) {
        guard !isInvalidated, paused != unsampledPaused else { return }
        unsampledPaused = paused
        reconcilePlaybackIntent()
    }

    private func reconcilePlaybackIntent() {
        if playbackRequested, !policySuspended, !unsampledPaused, !scriptHeldAtEnd {
            player?.defaultRate = Float(scriptRate)
            player?.play()
        } else {
            player?.pause()
        }
    }

    private var scriptLastLoopCount = 0
    /// Nonlooping playback retains the last published frame and logical endpoint.
    private var scriptHeldAtEnd = false

    private func observeScriptPlaybackBoundary() {
        guard scriptControlled, !isInvalidated else { return }
        observeAcknowledgedSeekResume()
        let loopCount = playerLooper?.loopCount ?? 0
        defer { scriptLastLoopCount = loopCount }
        guard loopCount > scriptLastLoopCount, playbackRequested, !scriptLoop else { return }
        playbackRequested = false
        player?.pause()
        scriptHeldAtEnd = true
        scriptAcknowledgedPausedSeekTime = nil
    }

    var scriptPlaybackSnapshot: WPEVideoPlaybackSnapshot? {
        guard !isInvalidated, player != nil else { return nil }
        observeScriptPlaybackBoundary()
        let decoderTime = playheadSeconds
        return .init(
            sourceGeneration: scriptSourceGeneration,
            currentTime: scriptAcknowledgedPausedSeekTime ?? (scriptHeldAtEnd ? loopDurationSeconds : decoderTime),
            duration: loopDurationSeconds,
            isPlaying: playbackRequested && !policySuspended && !unsampledPaused && !scriptHeldAtEnd,
            rate: scriptRate,
            loop: scriptLoop,
            hasPresentedFrame: latest != nil,
            acknowledgedPausedSeekTime: scriptAcknowledgedPausedSeekTime,
            playbackRequested: playbackRequested,
            decoderCurrentTime: decoderTime
        )
    }

    private func observeAcknowledgedSeekResume() {
        guard scriptAcknowledgedPausedSeekTime != nil,
              scriptSeekCompletion?.withLock({ $0 }) == true else { return }
        // A wrap is progress even though the playhead is now below the seek landing.
        guard (playerLooper?.loopCount ?? 0) <= scriptSeekLoopBaseline else {
            scriptAcknowledgedPausedSeekTime = nil
            return
        }
        let playhead = playheadSeconds
        guard let baseline = scriptSeekPlayheadBaseline else {
            scriptSeekPlayheadBaseline = playhead
            return
        }
        guard playbackRequested, !policySuspended, !unsampledPaused, !scriptHeldAtEnd, (player?.rate ?? 0) > 0,
              playhead > baseline else { return }
        scriptAcknowledgedPausedSeekTime = nil
    }

    private func seekScriptPlayer(to seconds: Double) {
        let completion = OSAllocatedUnfairLock<Bool?>(initialState: nil)
        scriptSeekCompletion = completion
        let target = CMTime(seconds: seconds, preferredTimescale: 600)
        scriptSeekLoopBaseline = playerLooper?.loopCount ?? 0
        scriptSeekPlayheadBaseline = nil
        player?.seek(to: target) { succeeded in
            completion.withLock { $0 = succeeded }
        }
    }

    private func enterScriptControlledMode() {
        guard !scriptControlled else { return }
        scriptControlled = true
        resetScriptPlayback()
    }

    /// Count completed replica items, rather than confusing a backward seek with a wrap.
    private func resetScriptPlayback() {
        scriptHeldAtEnd = false
        scriptLastLoopCount = playerLooper?.loopCount ?? 0
    }

    func scriptPlay() {
        guard !isInvalidated else { return }
        enterScriptControlledMode()
        resetScriptPlayback()
        playbackRequested = true
        reconcilePlaybackIntent()
    }

    func scriptPause() {
        guard !isInvalidated else { return }
        enterScriptControlledMode()
        playbackRequested = false
        reconcilePlaybackIntent()
    }

    /// Rewind the decoder while retaining the presented texture.
    func scriptStop() {
        guard !isInvalidated else { return }
        enterScriptControlledMode()
        playbackRequested = false
        reconcilePlaybackIntent()
        seekScriptPlayer(to: 0)
        resetScriptPlayback()
    }

    func scriptSetCurrentTime(_ seconds: TimeInterval) {
        guard !isInvalidated, seconds.isFinite else { return }
        enterScriptControlledMode()
        if seconds <= 0 || seconds >= loopDurationSeconds {
            scriptAcknowledgedPausedSeekTime = nil
        }
        if !playbackRequested, latest != nil, seconds > 0, seconds < loopDurationSeconds,
           scriptAcknowledgedPausedSeekTime == nil {
            scriptAcknowledgedPausedSeekTime = seconds
        }
        seekScriptPlayer(to: max(0, seconds))
        resetScriptPlayback()
    }

    /// Wallpaper Engine forwards a scene script's rate to the player unclamped; only non-positive or non-finite rates are dropped.
    func scriptSetAnyPositiveRate(_ rate: Double) {
        guard !isInvalidated, rate.isFinite, rate > 0 else { return }
        enterScriptControlledMode()
        scriptRate = rate
        reconcilePlaybackIntent()
    }

    func scriptSetLoop(_ loop: Bool) {
        guard !isInvalidated else { return }
        enterScriptControlledMode()
        scriptLoop = loop
    }

    /// Dropping the last Swift reference does not stop a playing `AVQueuePlayer`; `invalidate()` is the teardown backstop.
    deinit {
        invalidate()
    }

    func invalidate() {
        guard !isInvalidated else { return }
        isInvalidated = true
        // Drain in-flight GPU work before releasing any CV wrapper; BGRA is sampled directly so fence the still-published frame now.
        if let current = latest, let marker = conversionQueue.makeCommandBuffer() {
            WPEFrameOccupancyMeter.count(.videoMarkerCommandBuffer)
            retire(current, fence: marker)
            marker.commit()
        }
        drainRetiredFrames()
        // A staged frame needs no fence: `commitStagedFrameWork` clears `staged`
        // in the same synchronous step that commits its buffer, so anything
        // still staged here was never handed to committed GPU work. Same for an
        // armed retirement — its buffer never reached `pendingRetirements`.
        armedRetirement = nil
        staged = nil
        // Drop the published frame BEFORE the player goes away: releasing CV wrappers after the pool is torn down is EXC_BAD_ACCESS.
        latest = nil
        CVMetalTextureCacheFlush(textureCache, 0)
        workingTarget = nil
        conversionPipeline = nil
        if #available(macOS 15.0, *), let playerOutput = playerLevelOutput as? WPEPlayerLevelVideoOutput {
            playerOutput.detach()
        }
        playerLevelOutput = nil
        lastPlayerLevelPresentationTime = nil
        inMemoryAssetLoader?.close()
        playerLooper?.disableLooping()
        player?.pause()
        for entry in itemOutputs { entry.item.remove(entry.output) }
        itemOutputs.removeAll()
        for entry in retiredItemOutputs { entry.item.remove(entry.output) }
        retiredItemOutputs.removeAll()
        player?.removeAllItems()
        // CoreMedia may still be copying served chunks; freeing the player before they drain is a use-after-free.
        inMemoryAssetLoader?.retire([player, playerLooper])
        if let cleanupURL {
            if let onInvalidate {
                onInvalidate(cleanupURL)
            } else {
                try? FileManager.default.removeItem(at: cleanupURL)
            }
        }
    }

    // MARK: - Internals

    private func ensureItemOutputs() {
        guard let player else { return }
        let items = player.items()
        itemOutputs.removeAll { entry in
            guard !items.contains(where: { $0 === entry.item }) else { return false }
            retiredItemOutputs.append(entry)
            return true
        }
        while retiredItemOutputs.count > 2 {
            let entry = retiredItemOutputs.removeFirst()
            entry.item.remove(entry.output)
        }
        for item in items where !itemOutputs.contains(where: { $0.item === item }) {
            let attributes = Self.pixelBufferAttributes(
                pixelFormats: forcedBGRAOutput
                    ? [kCVPixelFormatType_32BGRA]
                    : Self.negotiatedPixelFormats
            )
            let output = AVPlayerItemVideoOutput(pixelBufferAttributes: attributes)
            output.suppressesPlayerRendering = true
            item.add(output)
            itemOutputs.append((item, output))
        }
    }

    private var currentItemOutput: AVPlayerItemVideoOutput? {
        guard let current = player?.currentItem else { return nil }
        return itemOutputs.first { $0.item === current }?.output
    }

    /// Only a successfully staged frame consumes its PTS. Rebuilding the output
    /// invalidates the old identity, even if its first replacement has the same PTS.
    private func publishPlayerLevelFrame(pixelBuffer: CVPixelBuffer, presentationTime: CMTime, output: AnyObject?) {
        guard lastPlayerLevelPresentationTime.map({ CMTimeCompare($0, presentationTime) != 0 }) ?? true else { return }
        if publish(pixelBuffer: pixelBuffer), playerLevelOutput === output {
            lastPlayerLevelPresentationTime = presentationTime
        }
    }

    #if DEBUG
    func ingestPlayerLevelFrameForTesting(pixelBuffer: CVPixelBuffer, presentationTime: CMTime) {
        publishPlayerLevelFrame(pixelBuffer: pixelBuffer, presentationTime: presentationTime, output: playerLevelOutput)
    }
    #endif

    @discardableResult
    private func publish(pixelBuffer: CVPixelBuffer) -> Bool {
        #if DEBUG
        publishedFrameCountForTesting += 1
        #endif
        sweepRetiredFrames()
        switch CVPixelBufferGetPixelFormatType(pixelBuffer) {
        case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange:
            return publishBiPlanar(pixelBuffer: pixelBuffer, fullRange: false)
        case kCVPixelFormatType_420YpCbCr8BiPlanarFullRange:
            return publishBiPlanar(pixelBuffer: pixelBuffer, fullRange: true)
        case kCVPixelFormatType_32BGRA:
            return publishBGRA(pixelBuffer: pixelBuffer)
        default:
            // A format outside the requested set — drop the frame, keep the last one.
            if !loggedUnsupportedFormat {
                loggedUnsupportedFormat = true
                Logger.warning(
                    "[WPE.video] unsupported pixel format \(CVPixelBufferGetPixelFormatType(pixelBuffer)) — frame dropped",
                    category: .wpeRender
                )
            }
            return false
        }
    }

    private func publishBiPlanar(pixelBuffer: CVPixelBuffer, fullRange: Bool) -> Bool {
        if !forcedBGRAOutput, Self.isHDRTransfer(pixelBuffer) {
            rebuildOutputsForBGRAFallback(reason: "HDR transfer function detected")
            return false
        }
        guard let pipeline = ensureConversionPipeline() else { return false }
        let lumaWidth = CVPixelBufferGetWidthOfPlane(pixelBuffer, 0)
        let lumaHeight = CVPixelBufferGetHeightOfPlane(pixelBuffer, 0)
        let chromaWidth = CVPixelBufferGetWidthOfPlane(pixelBuffer, 1)
        let chromaHeight = CVPixelBufferGetHeightOfPlane(pixelBuffer, 1)

        var lumaCV: CVMetalTexture?
        guard CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault, textureCache, pixelBuffer, nil,
            .r8Unorm, lumaWidth, lumaHeight, 0, &lumaCV
        ) == kCVReturnSuccess, let lumaCV, let lumaTexture = CVMetalTextureGetTexture(lumaCV) else {
            return false
        }
        var chromaCV: CVMetalTexture?
        guard CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault, textureCache, pixelBuffer, nil,
            .rg8Unorm, chromaWidth, chromaHeight, 1, &chromaCV
        ) == kCVReturnSuccess, let chromaCV, let chromaTexture = CVMetalTextureGetTexture(chromaCV) else {
            return false
        }
        guard let working = ensureWorkingTexture(width: lumaWidth, height: lumaHeight) else { return false }

        let matrixAttachment = CVBufferCopyAttachment(pixelBuffer, kCVImageBufferYCbCrMatrixKey, nil) as? String
        let conversion = WPEVideoYCbCrConversion.make(
            kind: WPEVideoYCbCrConversion.kind(matrixAttachment: matrixAttachment, sourceHeight: lumaHeight),
            fullRange: fullRange
        )

        #if DEBUG
        lastPublishPathForTesting = .biPlanar
        #endif
        stage(
            PublishedFrame(texture: working, retainedSourceTextures: [lumaCV, chromaCV]),
            conversion: PendingConversion(
                pipeline: pipeline,
                target: working,
                luma: lumaTexture,
                chroma: chromaTexture,
                uniforms: conversion
            )
        )
        return true
    }

    private func publishBGRA(pixelBuffer: CVPixelBuffer) -> Bool {
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        #if DEBUG
        let forceWrapFailure = forceBGRAWrapFailureForTesting
        #else
        let forceWrapFailure = false
        #endif
        var cvTexture: CVMetalTexture?
        let status = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault,
            textureCache,
            pixelBuffer,
            nil,
            .bgra8Unorm,
            width,
            height,
            0,
            &cvTexture
        )
        guard !forceWrapFailure,
              status == kCVReturnSuccess,
              let cvTexture,
              let texture = CVMetalTextureGetTexture(cvTexture) else {
            // Refuse failed wraps; keep the last complete frame published.
            #if DEBUG
            bgraWrapFailuresForTesting += 1
            #endif
            if !loggedBGRAWrapFailure {
                loggedBGRAWrapFailure = true
                Logger.warning(
                    "[WPE.video] BGRA wrap failed (CVReturn \(status)) — keeping the last frame",
                    category: .wpeRender
                )
            }
            return false
        }
        #if DEBUG
        lastPublishPathForTesting = .bgra
        #endif
        // Nothing to convert, but the publish still goes through staging: the
        // scene command buffer is what fences the frame this one replaces.
        stage(PublishedFrame(texture: texture, retainedSourceTextures: [cvTexture]), conversion: nil)
        return true
    }

    /// Hand a decoded frame to the renderer without publishing it. Replacing an already-staged
    /// frame drops its wrappers immediately — safe because a staged frame is only ever
    /// referenced by a command buffer that was NOT committed (commit clears `staged`
    /// synchronously), so no GPU work can still be reading it.
    private func stage(_ frame: PublishedFrame, conversion: PendingConversion?) {
        staged = StagedFrame(frame: frame, conversion: conversion)
        // The cache holds a mapping per pixel buffer it has wrapped; the pool
        // rotates buffers, so without a periodic flush the mappings accumulate
        // for the source's lifetime. Flushing only drops unreferenced mappings —
        // the frame just staged retains its wrappers, so the in-use ones survive.
        CVMetalTextureCacheFlush(textureCache, 0)
    }

    // MARK: - Renderer frame contract

    var hasStagedFrameWork: Bool {
        staged != nil
    }

    private(set) var stagedFrameWorkEncodingFailed = false

    /// Encode into the scene command buffer before any scene pass so same-buffer ordering puts the write ahead of every read.
    func encodeStagedFrameWork(into commandBuffer: MTLCommandBuffer) {
        stagedFrameWorkEncodingFailed = false
        guard !isInvalidated, let staged else { return }
        if let conversion = staged.conversion {
            let passDescriptor = MTLRenderPassDescriptor()
            passDescriptor.colorAttachments[0].texture = conversion.target
            passDescriptor.colorAttachments[0].loadAction = .dontCare
            passDescriptor.colorAttachments[0].storeAction = .store
            guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: passDescriptor) else {
                stagedFrameWorkEncodingFailed = true
                // The renderer already captured the staged texture before encoding.
                // It must abandon this scene buffer, not sample an unconverted resize target.
                return
            }
            WPEFrameOccupancyMeter.count(.helperEncoder)
            var uniforms = conversion.uniforms
            encoder.setRenderPipelineState(conversion.pipeline)
            encoder.setFragmentTexture(conversion.luma, index: 0)
            encoder.setFragmentTexture(conversion.chroma, index: 1)
            encoder.setFragmentBytes(
                &uniforms, length: MemoryLayout<WPEVideoYCbCrConversion>.stride, index: 0
            )
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            encoder.endEncoding()
        }
        armRetirement(of: latest, fence: commandBuffer)
    }

    func commitStagedFrameWork() {
        guard let armed = armedRetirement, let staged else {
            armedRetirement = nil
            return
        }
        armedRetirement = nil
        #if DEBUG
        retirementFencesCreatedForTesting += 1
        #endif
        pendingRetirements.append(armed)
        latest = staged.frame
        self.staged = nil
    }

    /// Step 2b. Drop the armed retirement only — its wrappers are a copy of the
    /// ones `latest` still holds, and `latest` did not move. The staged frame
    /// stays staged so the next scene command buffer re-encodes it.
    func rollbackStagedFrameWork() {
        armedRetirement = nil
    }

    /// Arm the replaced frame's wrappers behind the scene command buffer. Also
    /// armed with `nil` (first publish) purely to track the fence, so
    /// `invalidate()` can wait out the pass reading the CURRENT frame's planes.
    private func armRetirement(of previous: PublishedFrame?, fence: MTLCommandBuffer) {
        let flag = WPEFrameFenceFlag()
        fence.addCompletedHandler { _ in flag.markCompleted() }
        armedRetirement = PendingFrameRetirement(
            fence: fence,
            flag: flag,
            wrappers: previous?.retainedSourceTextures ?? []
        )
    }

    /// Teardown-only twin of `armRetirement`: `invalidate()`'s marker buffer is
    /// committed on the spot, so the entry can go straight into
    /// `pendingRetirements`. Must run before `fence` is committed.
    private func retire(_ previous: PublishedFrame?, fence: MTLCommandBuffer) {
        #if DEBUG
        retirementFencesCreatedForTesting += 1
        #endif
        let flag = WPEFrameFenceFlag()
        fence.addCompletedHandler { _ in flag.markCompleted() }
        pendingRetirements.append(PendingFrameRetirement(
            fence: fence,
            flag: flag,
            wrappers: previous?.retainedSourceTextures ?? []
        ))
    }

    private func sweepRetiredFrames() {
        guard !pendingRetirements.isEmpty else { return }
        pendingRetirements.removeAll { $0.flag.isCompleted }
    }

    private func drainRetiredFrames() {
        for retirement in pendingRetirements {
            retirement.fence.waitUntilCompleted()
        }
        pendingRetirements.removeAll()
    }

    /// PQ/HLG buffers must not go through the 8-bit matrix path; pin outputs to 32BGRA and let AVFoundation own HDR→SDR.
    static func isHDRTransfer(_ pixelBuffer: CVPixelBuffer) -> Bool {
        guard let transfer = CVBufferCopyAttachment(
            pixelBuffer, kCVImageBufferTransferFunctionKey, nil
        ) as? String else {
            return false
        }
        return transfer == (kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String)
            || transfer == (kCVImageBufferTransferFunction_ITU_R_2100_HLG as String)
    }

    private func rebuildOutputsForBGRAFallback(reason: String) {
        guard !forcedBGRAOutput else { return }
        forcedBGRAOutput = true
        lastPlayerLevelPresentationTime = nil
        #if DEBUG
        bgraFallbackRebuildCountForTesting += 1
        #endif
        Logger.info(
            "[WPE.video] \(reason) — pinning video output to 32BGRA",
            category: .wpeRender
        )
        // Deferred, not released: `latest` may still be backed by these pools.
        retiredItemOutputs.append(contentsOf: itemOutputs)
        itemOutputs.removeAll()
        if #available(macOS 15.0, *), !forceLegacyItemLevelOutput, let player {
            (playerLevelOutput as? WPEPlayerLevelVideoOutput)?.detach()
            playerLevelOutput = WPEPlayerLevelVideoOutput(
                player: player,
                pixelFormats: [kCVPixelFormatType_32BGRA]
            )
        } else {
            // `forcedBGRAOutput` is latched above, so this recreates every
            // item's output with the BGRA-pinned attributes.
            ensureItemOutputs()
        }
    }

    #if DEBUG
    private(set) var bgraFallbackRebuildCountForTesting = 0
    #endif

    private func ensureConversionPipeline() -> MTLRenderPipelineState? {
        if let conversionPipeline { return conversionPipeline }
        guard !conversionSetupFailed else { return nil }
        guard let library = device.makeDefaultLibrary(),
              let vertexFunction = library.makeFunction(name: "wpe_fullscreen_vertex"),
              let fragmentFunction = try? WPEMetalColorOutput.fragment(library: library, name: "wpe_video_nv12_convert_fragment", format: .bgra8Unorm) else {
            conversionSetupFailed = true
            // Same escape hatch as HDR: don't latch into dropping every NV12
            // frame (frozen video) — rebuild the outputs as 32BGRA and keep playing.
            rebuildOutputsForBGRAFallback(reason: "NV12 conversion shaders unavailable")
            return nil
        }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertexFunction
        descriptor.fragmentFunction = fragmentFunction
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        do {
            let pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
            conversionPipeline = pipeline
            return pipeline
        } catch {
            conversionSetupFailed = true
            rebuildOutputsForBGRAFallback(reason: "NV12 conversion pipeline failed: \(error)")
            return nil
        }
    }

    private func ensureWorkingTexture(width: Int, height: Int) -> MTLTexture? {
        if let workingTarget, workingTarget.width == width, workingTarget.height == height {
            return workingTarget
        }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: width,
            height: height,
            mipmapped: false
        )
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .private
        guard let target = device.makeTexture(descriptor: descriptor) else { return nil }
        target.label = "WPE video NV12 working texture"
        // Both NV12 conversion and BGRA ingestion publish identity-transfer R'G'B'
        // samples. Scene shaders perform arithmetic on those stored numbers.
        // Clear once at allocation, not per frame: texture(at:) hands a staged target out before conversion, so an unwritten .private backing would sample as undefined if the encoder is nil.
        let clearPass = MTLRenderPassDescriptor()
        clearPass.colorAttachments[0].texture = target
        clearPass.colorAttachments[0].loadAction = .clear
        clearPass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1)
        clearPass.colorAttachments[0].storeAction = .store
        #if DEBUG
        let forceClearFailure = forceWorkingTextureClearFailureForTesting
        #else
        let forceClearFailure = false
        #endif
        // An uncleared texture is never cached or handed out; the next frame allocates again.
        guard !forceClearFailure,
              let clearBuffer = conversionQueue.makeCommandBuffer(),
              let clearEncoder = clearBuffer.makeRenderCommandEncoder(descriptor: clearPass) else {
            return nil
        }
        clearEncoder.endEncoding()
        clearBuffer.commit()
        #if DEBUG
        workingTextureClearsForTesting += 1
        #endif
        workingTarget = target
        return target
    }

    #if DEBUG
    func ingestForTesting(pixelBuffer: CVPixelBuffer, drivesFrame: Bool = true) {
        publish(pixelBuffer: pixelBuffer)
        if drivesFrame { driveStagedFrameWorkForTesting() }
    }

    @discardableResult
    func driveStagedFrameWorkForTesting() -> Bool {
        guard hasStagedFrameWork, let commandBuffer = conversionQueue.makeCommandBuffer() else {
            return false
        }
        encodeStagedFrameWork(into: commandBuffer)
        guard !stagedFrameWorkEncodingFailed else {
            rollbackStagedFrameWork()
            return false
        }
        commandBuffer.commit()
        commitStagedFrameWork()
        return true
    }
    #endif

    /// NV12 video-range then full-range, 32BGRA tail; buffers retain the source dimensions.
    static let negotiatedPixelFormats: [OSType] = [
        kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
        kCVPixelFormatType_32BGRA
    ]

    static func pixelBufferAttributes(pixelFormats: [OSType]) -> [String: any Sendable] {
        [
            kCVPixelBufferPixelFormatTypeKey as String: pixelFormats,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: any Sendable]()
        ]
    }

    private static let resourceLoaderQueue = DispatchQueue(
        label: "app.livewallpaper.wpe.video.in-memory-loader",
        qos: .userInitiated,
        autoreleaseFrequency: .workItem
    )

    /// Actual current item time, independent of the retained presentation texture.
    private var playheadSeconds: TimeInterval {
        guard let time = player?.currentTime(), time.isValid, !time.isIndefinite else { return 0 }
        let seconds = time.seconds
        return seconds.isFinite ? seconds : 0
    }

    // MARK: - Playback state

    #if DEBUG
    var currentPlayheadSeconds: TimeInterval { playheadSeconds }
    #endif

    var loopDurationSeconds: TimeInterval {
        let duration = player?.currentItem?.duration ?? .invalid
        guard duration.isValid, !duration.isIndefinite else { return 0 }
        let seconds = duration.seconds
        return seconds.isFinite ? seconds : 0
    }

    #if DEBUG
    var isActivelyPlaying: Bool { !isInvalidated && (player?.rate ?? 0) > 0 }
    #endif

    /// nil while the player is still opening the file; false once it can't play it.
    var openState: Bool? {
        switch playerLooper?.status {
        case .ready?: true
        case .failed?, .cancelled?: false
        default: nil
        }
    }

    /// Completed plays of the item; grows on every loop wrap.
    var completedLoopCount: Int {
        playerLooper?.loopCount ?? 0
    }

    #if DEBUG
    /// Capture harness only: parks the paused decoder at `seconds` of media time and stages that frame for the next
    /// `texture(at:)`; script playback intent is left as is. False = no frame arrived.
    nonisolated(nonsending) func seekForCapture(to seconds: Double) async -> Bool {
        guard !isInvalidated, let player, #available(macOS 15.0, *),
              let output = playerLevelOutput as? WPEPlayerLevelVideoOutput else { return false }
        player.pause()
        let duration = loopDurationSeconds
        let landing = scriptLoop && duration > 0 ? seconds.truncatingRemainder(dividingBy: duration) : min(seconds, duration)
        let target = CMTime(seconds: max(0, landing), preferredTimescale: 600)
        let finished = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            let pending = OSAllocatedUnfairLock<CheckedContinuation<Bool, Never>?>(initialState: continuation)
            let resume: @Sendable (Bool) -> Void = { value in
                pending.withLock { state in defer { state = nil }; return state }?.resume(returning: value)
            }
            player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) { resume($0) }
            DispatchQueue.global().asyncAfter(deadline: .now() + 5) { resume(false) }
        }
        guard finished else { return false }
        // A frame decoded before the seek is older than one frame interval (≥ 10 fps) and must not be staged.
        let earliest = CMTimeSubtract(target, CMTime(value: 1, timescale: 10))
        for _ in 0 ..< 100 {
            if let frame = output.currentFrame(), CMTimeCompare(frame.presentationTime, target) <= 0,
               CMTimeCompare(frame.presentationTime, earliest) >= 0 {
                publishPlayerLevelFrame(pixelBuffer: frame.pixelBuffer, presentationTime: frame.presentationTime,
                                        output: output)
                return true
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }
    #endif
}


/// The completed handler must capture only this flag — never the source, cache, or wrappers (that crashed after invalidate tore the pool down).
/// `completed` is read and written only under `lock`.
private final class WPEFrameFenceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var completed = false

    func markCompleted() {
        lock.lock()
        completed = true
        lock.unlock()
    }

    var isCompleted: Bool {
        lock.lock()
        defer { lock.unlock() }
        return completed
    }
}

private struct PendingFrameRetirement {
    let fence: MTLCommandBuffer
    let flag: WPEFrameFenceFlag
    let wrappers: [CVMetalTexture]
}

@available(macOS 15.0, *)
private final class WPEPlayerLevelVideoOutput {
    private let output: AVPlayerVideoOutput
    private weak var player: AVQueuePlayer?

    init(player: AVQueuePlayer, pixelFormats: [OSType]) {
        let specification = AVVideoOutputSpecification(tagCollections: [.monoscopicForVideoOutput()])
        specification.defaultOutputSettings = WPEVideoTextureSource.pixelBufferAttributes(
            pixelFormats: pixelFormats
        )
        let output = AVPlayerVideoOutput(specification: specification)
        player.videoOutput = output
        self.output = output
        self.player = player
    }

    /// Frame for current host time, or nil (caller keeps last frame).
    func currentFrame() -> (pixelBuffer: CVPixelBuffer, presentationTime: CMTime)? {
        guard let sample = output.taggedBuffers(
            forHostTime: CMClockGetTime(.hostTimeClock)
        ) else {
            return nil
        }
        for tagged in sample.taggedBufferGroup {
            if case let .pixelBuffer(pixelBuffer) = tagged.buffer {
                return (pixelBuffer, sample.presentationTime)
            }
        }
        return nil
    }

    func detach() {
        player?.videoOutput = nil
    }
}

/// CPU YCbCr→RGB params laid out as float3x3 + float3 (64 bytes) for `setFragmentBytes`, matching the shader uniforms.
struct WPEVideoYCbCrConversion: Equatable {
    enum MatrixKind: Equatable {
        case bt601
        case bt709
        case bt2020
    }

    var matrix: simd_float3x3
    var offset: SIMD3<Float>

    /// Honors the buffer's `kCVImageBufferYCbCrMatrixKey`; untagged buffers use
    /// the conventional SD→601 / HD→709 line-count heuristic.
    static func kind(matrixAttachment: String?, sourceHeight: Int) -> MatrixKind {
        if let matrixAttachment {
            if matrixAttachment == (kCVImageBufferYCbCrMatrix_ITU_R_709_2 as String) { return .bt709 }
            if matrixAttachment == (kCVImageBufferYCbCrMatrix_ITU_R_601_4 as String) { return .bt601 }
            if matrixAttachment == (kCVImageBufferYCbCrMatrix_ITU_R_2020 as String) { return .bt2020 }
        }
        return sourceHeight < 720 ? .bt601 : .bt709
    }

    /// Standard full-matrix derivation from the luma coefficients:
    /// R = y + 2(1−Kr)·cr, G = y − 2Kb(1−Kb)/Kg·cb − 2Kr(1−Kr)/Kg·cr,
    /// B = y + 2(1−Kb)·cb, with 219/224 range expansion folded in for
    /// video-range sources.
    static func make(kind: MatrixKind, fullRange: Bool) -> WPEVideoYCbCrConversion {
        let (kr, kb): (Float, Float)
        switch kind {
        case .bt601: (kr, kb) = (0.299, 0.114)
        case .bt709: (kr, kb) = (0.2126, 0.0722)
        case .bt2020: (kr, kb) = (0.2627, 0.0593)
        }
        let kg = 1 - kr - kb
        let yScale: Float = fullRange ? 1 : 255.0 / 219.0
        let cScale: Float = fullRange ? 1 : 255.0 / 224.0
        let matrix = simd_float3x3(columns: (
            SIMD3(yScale, yScale, yScale),
            SIMD3(0, -2 * kb * (1 - kb) / kg * cScale, 2 * (1 - kb) * cScale),
            SIMD3(2 * (1 - kr) * cScale, -2 * kr * (1 - kr) / kg * cScale, 0)
        ))
        let offset = SIMD3<Float>(fullRange ? 0 : 16.0 / 255.0, 128.0 / 255.0, 128.0 / 255.0)
        return WPEVideoYCbCrConversion(matrix: matrix, offset: offset)
    }

    func apply(_ ycbcr: SIMD3<Float>) -> SIMD3<Float> {
        simd_clamp(matrix * (ycbcr - offset), SIMD3<Float>(repeating: 0), SIMD3<Float>(repeating: 1))
    }
}
#endif
