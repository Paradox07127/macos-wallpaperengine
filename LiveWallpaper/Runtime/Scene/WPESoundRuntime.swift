#if !LITE_BUILD
import AVFoundation
import Foundation
import LiveWallpaperCore
import LiveWallpaperProWPE
import os
import simd

/// Unknown authored values fall back to `loop` at the consumption boundary.
enum WPESoundPlaybackMode: String, Equatable, Sendable {
    case loop
    case random
    case single

    init(authoredValue: String) {
        self = Self(rawValue: authoredValue.lowercased()) ?? .loop
    }
}

struct WPESoundSeededRandomNumberGenerator: RandomNumberGenerator, Equatable, Sendable {
    private(set) var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        // SplitMix64: compact, deterministic and sufficient for path selection.
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }

    /// Uniform in [0, 1).
    mutating func unitInterval() -> Double {
        Double(next() >> 11) * 0x1p-53
    }
}

/// WPE sound scheduling: random picks per play, with a single successful play in single mode.
struct WPESoundPathScheduler: Equatable, Sendable {
    let mode: WPESoundPlaybackMode
    private let initialSeed: UInt64
    private var random: WPESoundSeededRandomNumberGenerator
    private var singleDidSchedule = false

    init(playbackMode: String, seed: UInt64) {
        mode = WPESoundPlaybackMode(authoredValue: playbackMode)
        initialSeed = seed
        random = WPESoundSeededRandomNumberGenerator(seed: seed)
    }

    mutating func candidates(pathCount: Int) -> [Int] {
        guard pathCount > 0 else { return [] }
        if mode == .single, singleDidSchedule {
            return []
        }

        let startIndex = min(Int(random.unitInterval() * Double(pathCount)), pathCount - 1)
        return (0 ..< pathCount).map { (startIndex + $0) % pathCount }
    }

    /// WPE random mode's wait after a file ends: mintime + U × (maxtime − mintime).
    mutating func randomDelay(minTime: Double, maxTime: Double) -> Double {
        minTime + random.unitInterval() * (maxTime - minTime)
    }

    mutating func didSchedule() {
        if mode == .single {
            singleDidSchedule = true
        }
    }

    mutating func reset() {
        singleDidSchedule = false
        random = WPESoundSeededRandomNumberGenerator(seed: initialSeed)
    }
}

#if DEBUG
struct WPESoundRuntimeDebugTrackSnapshot: Equatable, Sendable {
    let id: String
    let availablePathCount: Int
    let lastScheduledPathIndex: Int?
    let hasOpenFile: Bool
    /// Queued segments on the player node; a loop needs more than one for gapless playback.
    let scheduledSegmentCount: Int
    let isEnabled: Bool
    let isVisible: Bool
    let sceneVolume: Float
    /// The gain actually applied on the player node (scene² × master, 0 when muted).
    let playerVolume: Float
    /// Seconds left before a WPE random-mode track plays again; nil when it is not waiting.
    let pendingDelay: Double?
    let spatialPosition: SIMD3<Float>?
    let appliedDistance: SIMD2<Float>?
    let startedPosition: SIMD3<Float>?
}
#endif

final class WPESoundRuntime: Sendable {
    private struct Spatial {
        let environment: AVAudioEnvironmentNode
        var attenuation: Float
        var minDistance: Float
        var startPending = false
    }

    private struct Track {
        let token: UInt64
        let id: String
        let player: AVAudioPlayerNode
        let urls: [URL]
        var scheduler: WPESoundPathScheduler
        /// In-flight segments: files must outlive the node's read; look-ahead depth is observable.
        var scheduledFiles: [AVAudioFile]
        var lastScheduledPathIndex: Int?
        var sceneVolume: Float
        var visible: Bool
        var enabled: Bool
        var needsReschedule: Bool
        /// Bumped only on teardown, not per-segment: look-ahead has several in-flight completions.
        var epoch: UInt64
        var randomDelay: (minTime: Double, maxTime: Double)
        /// Selected once when the current file starts; pause/resume must preserve this choice.
        var scheduledRandomDelay: Double?
        /// Seconds left of a WPE random-mode wait; the next file is scheduled only once it runs out.
        var delayRemaining: Double?
        /// Paused by SceneScript: the next play resumes the queued file instead of picking a new one.
        var scriptPaused = false
        var spatial: Spatial?
        #if DEBUG
        var startedPosition: SIMD3<Float>?
        #endif

        var waitsBetweenPlays: Bool {
            scheduler.mode == .random
        }

        /// Two queued segments is the minimum for a seamless loop (no completion/queue/lock round trip).
        var scheduleDepth: Int {
            waitsBetweenPlays ? 1 : 2
        }

        mutating func startSpatialStream() {
            guard let current = spatial, current.startPending else { return }
            WPESoundRuntime.applyDistance(to: current.environment, attenuation: current.attenuation,
                                          minDistance: current.minDistance)
            spatial?.startPending = false
            #if DEBUG
            startedPosition = SIMD3(player.position.x, player.position.y, player.position.z)
            #endif
        }
    }

    /// Unchecked because AVAudioEngine/AVAudioPlayerNode/AVAudioFile carry no Sendable
    /// conformance under the shipping 26.6 toolchain. The mechanism is the
    /// `OSAllocatedUnfairLock` below: every read and write happens inside `state.withLock`, so
    /// the AVFoundation objects are only ever touched by one thread at a time.
    private struct State: @unchecked Sendable {
        let engine = AVAudioEngine()
        var tracks: [Track] = []
        var masterVolume: Float = 1
        var isMuted = false
        var isSuspended = false
        var nextToken: UInt64 = 1
        #if DEBUG
        var renderedCompletionCount = 0
        #endif
    }

    private struct ResolvedSound {
        let id: String
        let urls: [URL]
        let volume: Float
        let playbackMode: String
        let startSilent: Bool
        let visible: Bool
        let randomDelay: (minTime: Double, maxTime: Double)
        let spatial: Bool
        let attenuation: Float
        let minDistance: Float
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let resolver: WPEMultiRootResourceResolver
    private let randomSeed: UInt64
    private let completionQueue = DispatchQueue(label: "com.loomscreen.wpe-sound-completion")

    init(
        resolver: WPEMultiRootResourceResolver,
        randomSeed: UInt64 = 0x5750_4553_4F55_4E44
    ) {
        self.resolver = resolver
        self.randomSeed = randomSeed
    }

    /// `scheduleFile` streams long assets; it does not allocate a PCM buffer of the whole file.
    @discardableResult
    func prepare(sounds: [WPESceneSoundObject]) -> Int {
        let resolvedSounds = sounds.compactMap { sound -> ResolvedSound? in
            var urls: [URL] = []
            for path in sound.soundRelativePaths {
                guard let url = try? resolver.resolveExistingFileURL(relativePath: path) else { continue }
                urls.append(url)
            }
            guard !urls.isEmpty else { return nil }
            return ResolvedSound(
                id: sound.id,
                urls: urls,
                volume: Float(sound.volume),
                playbackMode: sound.playbackMode,
                startSilent: sound.startSilent,
                visible: sound.visible,
                randomDelay: (minTime: sound.minTime, maxTime: sound.maxTime),
                spatial: sound.spatial,
                attenuation: Float(sound.attenuation),
                minDistance: Float(sound.minDistance)
            )
        }

        return state.withLock { state in
            Self.stopAndDetachAll(in: &state)
            let mainMixer = state.engine.mainMixerNode

            for (soundIndex, sound) in resolvedSounds.enumerated() {
                let player = AVAudioPlayerNode()
                state.engine.attach(player)
                var spatial: Spatial?
                if sound.spatial {
                    let environment = AVAudioEnvironmentNode()
                    Self.connectSpatial(player, through: environment, engine: state.engine)
                    player.position = AVAudio3DPoint(x: 0, y: 0, z: 99999)
                    spatial = Spatial(environment: environment, attenuation: sound.attenuation,
                                      minDistance: sound.minDistance)
                } else {
                    // A nil format lets AVAudioEngine accept authored files with
                    // differing sample rates/channel layouts on one player node.
                    state.engine.connect(player, to: mainMixer, format: nil)
                }

                let token = state.nextToken
                state.nextToken &+= 1
                let trackSeed = Self.derivedSeed(base: randomSeed, index: soundIndex)
                let sceneVolume = max(0, min(1, sound.volume))
                player.volume = effectiveVolume(
                    sceneVolume: sceneVolume,
                    appVolume: state.masterVolume,
                    isMuted: state.isMuted
                )
                state.tracks.append(Track(
                    token: token,
                    id: sound.id,
                    player: player,
                    urls: sound.urls,
                    scheduler: WPESoundPathScheduler(playbackMode: sound.playbackMode, seed: trackSeed),
                    scheduledFiles: [],
                    lastScheduledPathIndex: nil,
                    sceneVolume: sceneVolume,
                    visible: sound.visible,
                    enabled: sound.visible && !sound.startSilent,
                    needsReschedule: true,
                    epoch: 0,
                    randomDelay: sound.randomDelay,
                    scheduledRandomDelay: nil,
                    delayRemaining: nil,
                    spatial: spatial
                ))

                let index = state.tracks.count - 1
                guard fillSchedule(in: &state, trackIndex: index) else {
                    let failedTrack = state.tracks.removeLast()
                    failedTrack.player.stop()
                    state.engine.detach(failedTrack.player)
                    if let environment = failedTrack.spatial?.environment {
                        state.engine.detach(environment)
                    }
                    continue
                }
            }

            state.engine.prepare()
            return state.tracks.count
        }
    }

    @discardableResult
    func play() -> Bool {
        state.withLock { state in
            reconcileEngineRunState(state: &state)
            return state.engine.isRunning
        }
    }

    func stop() {
        state.withLock { state in
            Self.stopAndDetachAll(in: &state)
        }
    }

    /// SceneScript ISound under WPE rules; `volume` is the layer's current script volume. Returns isPlaying after the
    /// command. App mute, suspend and master volume only hold output and do not change the answer.
    func applyScriptSoundCommand(_ command: WPEParityScriptEngine.SoundCommand, forSoundID id: String,
                                 volume: Float) -> Bool {
        state.withLock { state in
            guard let index = state.tracks.firstIndex(where: { $0.id == id }) else { return false }
            state.tracks[index].sceneVolume = min(max(volume, 0), 1)
            applyAudioState(to: &state)
            let track = state.tracks[index]
            switch command {
            case .play:
                // PlayNext returns before anything else at zero per-sound gain (1401f5980.c:77-82), but an idle
                // loop/random sound still becomes pending: a later volume write starts it (1401f4c20).
                guard track.sceneVolume > 0
                    || track.scheduler.mode != .single && (!track.enabled || track.scheduledFiles.isEmpty)
                else { break }
                // A random sound's timer covers its file and the wait after it; play needs it run out (:750).
                let randomTimerRunning = track.waitsBetweenPlays && track.enabled
                    && (track.delayRemaining != nil || !track.scheduledFiles.isEmpty)
                if track.scriptPaused {
                    state.tracks[index].scriptPaused = false
                    state.tracks[index].enabled = true
                } else if !randomTimerRunning {
                    Self.stopTrack(at: index, state: &state)
                    state.tracks[index].enabled = true
                }
                reconcileEngineRunState(state: &state)
            case .stop:
                Self.stopTrack(at: index, state: &state)
                reconcileEngineRunState(state: &state)
            case .pause:
                guard track.enabled, !track.scriptPaused else { break }
                state.tracks[index].scriptPaused = true
                state.tracks[index].enabled = false
                track.player.pause()
                reconcileEngineRunState(state: &state)
            case .isPlaying:
                break
            }
            let current = state.tracks[index]
            return current.enabled && !current.scriptPaused
                && (!current.scheduledFiles.isEmpty || current.delayRemaining != nil)
        }
    }

    /// Visibility Play/Stops the sound; `startSilent` is initial state only and does not veto a later toggle.
    func setVisible(_ visible: Bool, forSoundID id: String) {
        state.withLock { state in
            guard let index = state.tracks.firstIndex(where: { $0.id == id }),
                  state.tracks[index].visible != visible else { return }
            state.tracks[index].visible = visible
            if visible {
                state.tracks[index].enabled = true
            } else {
                Self.stopTrack(at: index, state: &state)
            }
            reconcileEngineRunState(state: &state)
        }
    }

    /// Applies a project-property sound-volume binding. This is the authored
    /// per-sound control and remains multiplied by the app master volume/mute.
    func setVolume(_ volume: Double, forSoundID id: String) {
        state.withLock { state in
            guard let index = state.tracks.firstIndex(where: { $0.id == id }) else { return }
            state.tracks[index].sceneVolume = Float(min(max(volume, 0), 1))
            applyAudioState(to: &state)
            reconcileEngineRunState(state: &state)
        }
    }

    /// Native PlayNext reads +2f4/+2f8 when scheduling the next random play (1401f5980).
    /// A missing script field keeps the last authored/observed bound, and a pending wait keeps its deadline.
    func setRandomDelay(minTime: Double?, maxTime: Double?, forSoundID id: String) {
        state.withLock { state in
            guard let index = state.tracks.firstIndex(where: { $0.id == id }) else { return }
            if let minTime {
                state.tracks[index].randomDelay.minTime = minTime
            }
            if let maxTime {
                state.tracks[index].randomDelay.maxTime = maxTime
            }
        }
    }

    func setSpatialPosition(_ position: SIMD3<Float>, forSoundID id: String) {
        state.withLock { state in
            guard position.x.isFinite, position.y.isFinite, position.z.isFinite,
                  let track = state.tracks.first(where: { $0.id == id }), track.spatial != nil else { return }
            track.player.position = AVAudio3DPoint(x: position.x, y: position.y, z: position.z)
        }
    }

    func setDistance(attenuation: Float?, minDistance: Float?, forSoundID id: String) {
        state.withLock { state in
            guard let index = state.tracks.firstIndex(where: { $0.id == id }) else { return }
            if let attenuation {
                state.tracks[index].spatial?.attenuation = attenuation
            }
            if let minDistance {
                state.tracks[index].spatial?.minDistance = minDistance
            }
        }
    }

    static let spatialMaximumDistance: Float = 1_000_000

    static func applyDistance(to environment: AVAudioEnvironmentNode, attenuation: Float, minDistance: Float) {
        let parameters = environment.distanceAttenuationParameters
        parameters.distanceAttenuationModel = .inverse
        parameters.referenceDistance = minDistance
        parameters.rolloffFactor = attenuation
        parameters.maximumDistance = spatialMaximumDistance
    }

    static func connectSpatial(_ player: AVAudioPlayerNode, through environment: AVAudioEnvironmentNode,
                               engine: AVAudioEngine) {
        engine.attach(environment)
        engine.connect(environment, to: engine.mainMixerNode, format: nil)
        engine.connect(player, to: environment, format: nil)
        player.sourceMode = .pointSource
        player.renderingAlgorithm = .equalPowerPanning
    }

    static func listenerPosition(source: SIMD3<Float>, camera: WPEParityCamera) -> SIMD3<Float> {
        let axes = WPEParityUniformParallax.viewVectors(view: camera.view)
        let offset = source - camera.eyePosition
        let position = SIMD3(simd_dot(offset, axes.right), -simd_dot(offset, axes.up), simd_dot(offset, axes.forward))
        guard camera.scenePerspective == nil else { return position }
        let span = (camera.size.x.rounded(.towardZero) + camera.size.y.rounded(.towardZero)) * 0.25
        return position * (1 / simd_length(position)) * (max(span - source.z, 0) / span)
    }

    /// Performance suspend: pause engine, retain scheduled files for resume.
    func pause() {
        state.withLock { state in
            state.isSuspended = true
            reconcileEngineRunState(state: &state)
        }
    }

    func resume() {
        state.withLock { state in
            state.isSuspended = false
            reconcileEngineRunState(state: &state)
        }
    }

    func setMuted(_ muted: Bool) {
        state.withLock { state in
            guard state.isMuted != muted else { return }
            state.isMuted = muted
            applyAudioState(to: &state)
            reconcileEngineRunState(state: &state)
        }
    }

    func setMasterVolume(_ volume: Double) {
        state.withLock { state in
            let clamped = Float(min(max(volume, 0), 1))
            // Native 1816d0 compares the stored Float exactly. A small positive gain crossing zero
            // must still pause/resume WPE streams.
            guard state.masterVolume != clamped else { return }
            let crossesZero = (state.masterVolume > 0) != (clamped > 0)
            state.masterVolume = clamped
            applyAudioState(to: &state)
            if crossesZero {
                reconcileEngineRunState(state: &state)
            }
        }
    }

    /// Counts WPE random-mode waits down by `seconds` of frame time; a wait only runs while its track is audible.
    func advance(by seconds: Double) {
        state.withLock { state in
            guard !state.isSuspended else { return }
            var expired = false
            for index in state.tracks.indices where state.tracks[index].enabled {
                guard let remaining = state.tracks[index].delayRemaining,
                      effectiveVolume(sceneVolume: state.tracks[index].sceneVolume,
                                      appVolume: state.masterVolume, isMuted: state.isMuted) > 0 else { continue }
                if remaining > seconds {
                    state.tracks[index].delayRemaining = remaining - seconds
                } else {
                    state.tracks[index].delayRemaining = nil
                    expired = true
                }
            }
            if expired {
                reconcileEngineRunState(state: &state)
            }
        }
    }

    #if DEBUG
    func debugTrackSnapshots() -> [WPESoundRuntimeDebugTrackSnapshot] {
        state.withLock { state in
            state.tracks.map { track in
                let position = track.player.position
                let parameters = track.spatial?.environment.distanceAttenuationParameters
                return WPESoundRuntimeDebugTrackSnapshot(
                    id: track.id,
                    availablePathCount: track.urls.count,
                    lastScheduledPathIndex: track.lastScheduledPathIndex,
                    hasOpenFile: !track.scheduledFiles.isEmpty,
                    scheduledSegmentCount: track.scheduledFiles.count,
                    isEnabled: track.enabled,
                    isVisible: track.visible,
                    sceneVolume: track.sceneVolume,
                    playerVolume: track.player.volume,
                    pendingDelay: track.delayRemaining,
                    spatialPosition: track.spatial == nil ? nil : SIMD3(position.x, position.y, position.z),
                    appliedDistance: parameters.map { SIMD2($0.referenceDistance, $0.rolloffFactor) },
                    startedPosition: track.startedPosition
                )
            }
        }
    }

    /// Simulates a queued file starting and finishing; real completions capture their wait in the play path.
    func debugCompleteHeadSegment(forSoundID id: String) {
        let key = state.withLock { state in
            guard let index = state.tracks.firstIndex(where: { $0.id == id }) else { return nil as (token: UInt64, epoch: UInt64)? }
            captureRandomDelay(in: &state, trackIndex: index)
            return (token: state.tracks[index].token, epoch: state.tracks[index].epoch)
        }
        guard let key else { return }
        handleScheduledFileCompletion(token: key.token, epoch: key.epoch)
    }

    func debugEngineIsRunning() -> Bool {
        state.withLock { $0.engine.isRunning }
    }

    func debugRenderedCompletionCount() -> Int {
        state.withLock { $0.renderedCompletionCount }
    }
    #endif

    private func reconcileEngineRunState(state: inout State) {
        guard !state.tracks.isEmpty else { return }

        for index in state.tracks.indices where state.tracks[index].enabled && state.tracks[index].needsReschedule
            && state.tracks[index].delayRemaining == nil
            && state.tracks[index].sceneVolume > 0 {
            if !fillSchedule(in: &state, trackIndex: index) {
                state.tracks[index].enabled = false
            }
        }
        for index in state.tracks.indices where state.tracks[index].enabled
            && !state.tracks[index].scheduledFiles.isEmpty {
            state.tracks[index].startSpatialStream()
        }
        guard state.tracks.contains(where: \.enabled) else {
            if state.engine.isRunning {
                state.engine.pause()
            }
            return
        }
        // Mute stops decode/render (unlike WPE's gain-only mute); unmute resumes where it stopped.
        // WPE also pauses its streams while the global gain is 0.
        guard !state.isMuted, !state.isSuspended, state.masterVolume > 0 else {
            if state.engine.isRunning {
                state.engine.pause()
            }
            return
        }
        if !state.engine.isRunning {
            do {
                try state.engine.start()
            } catch {
                Logger.repeatedWarning("WPESoundRuntime reconcile: engine.start() failed: \(error.localizedDescription)", source: .soundEngineStart, category: .wpeRender)
                return
            }
        }
        for index in state.tracks.indices where state.tracks[index].enabled {
            captureRandomDelay(in: &state, trackIndex: index)
            if !state.tracks[index].player.isPlaying {
                state.tracks[index].player.play()
            }
        }
    }

    private func captureRandomDelay(in state: inout State, trackIndex: Int) {
        guard state.tracks[trackIndex].waitsBetweenPlays,
              !state.tracks[trackIndex].scheduledFiles.isEmpty,
              state.tracks[trackIndex].delayRemaining == nil,
              state.tracks[trackIndex].scheduledRandomDelay == nil else { return }
        let bounds = state.tracks[trackIndex].randomDelay
        state.tracks[trackIndex].scheduledRandomDelay = state.tracks[trackIndex].scheduler
            .randomDelay(minTime: bounds.minTime, maxTime: bounds.maxTime)
    }

    /// Returns whether anything is queued: `single` stopping at one is success; empty queue is failure.
    @discardableResult
    private func fillSchedule(in state: inout State, trackIndex: Int) -> Bool {
        guard state.tracks.indices.contains(trackIndex) else { return false }
        while state.tracks[trackIndex].scheduledFiles.count < state.tracks[trackIndex].scheduleDepth {
            guard scheduleOneSegment(in: &state, trackIndex: trackIndex) else { break }
        }
        let queued = !state.tracks[trackIndex].scheduledFiles.isEmpty
        state.tracks[trackIndex].needsReschedule = !queued
        return queued
    }

    private static func openSceneSound(at url: URL) -> AVAudioFile? {
        if let audio = try? AVAudioFile(forReading: url) {
            return audio
        }

        // Some scenes name their Ogg streams .mp3. Core Audio opens the same
        // bytes through a temporary .ogg name and retains its own open file.
        guard url.isFileURL, let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        do {
            guard try handle.read(upToCount: 4) == Data("OggS".utf8) else { return nil }
            let alias = FileManager.default.temporaryDirectory.appendingPathComponent("WPESound-\(UUID().uuidString).ogg")
            try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: url)
            defer { try? FileManager.default.removeItem(at: alias) }
            return try AVAudioFile(forReading: alias)
        } catch {
            return nil
        }
    }

    private func scheduleOneSegment(in state: inout State, trackIndex: Int) -> Bool {
        guard state.tracks.indices.contains(trackIndex) else { return false }
        let pathCount = state.tracks[trackIndex].urls.count
        let candidates = state.tracks[trackIndex].scheduler.candidates(pathCount: pathCount)
        // `.dataConsumed` can fire while start-silent is only prepared, so use `.dataRendered`.
        let callbackType: AVAudioPlayerNodeCompletionCallbackType = .dataRendered

        for pathIndex in candidates {
            let url = state.tracks[trackIndex].urls[pathIndex]
            guard let file = Self.openSceneSound(at: url) else { continue }

            let epoch = state.tracks[trackIndex].epoch
            let token = state.tracks[trackIndex].token
            let player = state.tracks[trackIndex].player
            if state.tracks[trackIndex].scheduledFiles.isEmpty {
                state.tracks[trackIndex].spatial?.startPending = true
            }
            state.tracks[trackIndex].scheduler.didSchedule()
            state.tracks[trackIndex].scheduledFiles.append(file)
            state.tracks[trackIndex].lastScheduledPathIndex = pathIndex
            state.tracks[trackIndex].needsReschedule = false
            if state.engine.isRunning, player.isPlaying {
                captureRandomDelay(in: &state, trackIndex: trackIndex)
            }
            player.scheduleFile(
                file,
                at: nil,
                completionCallbackType: callbackType
            ) { [weak self] _ in
                guard let self else { return }
                completionQueue.async { [weak self] in
                    self?.handleScheduledFileCompletion(token: token, epoch: epoch)
                }
            }
            return true
        }
        return false
    }

    private func handleScheduledFileCompletion(token: UInt64, epoch: UInt64) {
        state.withLock { state in
            #if DEBUG
            // Counted before token/epoch guards so tests can tell a deaf host stack from ignored deliveries.
            state.renderedCompletionCount += 1
            #endif
            guard let index = state.tracks.firstIndex(where: { $0.token == token }),
                  state.tracks[index].epoch == epoch else { return }

            // Completions arrive in schedule order, so the finished segment is
            // the head of the queue.
            if !state.tracks[index].scheduledFiles.isEmpty {
                state.tracks[index].scheduledFiles.removeFirst()
            }
            guard state.tracks[index].enabled else { return }
            if state.tracks[index].waitsBetweenPlays {
                state.tracks[index].delayRemaining = state.tracks[index].scheduledRandomDelay
                state.tracks[index].scheduledRandomDelay = nil
                state.tracks[index].needsReschedule = true
                return
            }
            if state.tracks[index].urls.count > 1 {
                state.tracks[index].spatial?.startPending = true
            }
            if fillSchedule(in: &state, trackIndex: index) {
                state.tracks[index].startSpatialStream()
                if state.engine.isRunning, !state.tracks[index].player.isPlaying {
                    state.tracks[index].player.play()
                }
            } else {
                // `single` reaches here after exactly one file. Resetting only
                // prepares a future explicit script play; it does not auto-loop.
                state.tracks[index].enabled = false
                state.tracks[index].scheduler.reset()
                state.tracks[index].needsReschedule = true
                reconcileEngineRunState(state: &state)
            }
        }
    }

    private func applyAudioState(to state: inout State) {
        for track in state.tracks {
            track.player.volume = effectiveVolume(
                sceneVolume: track.sceneVolume,
                appVolume: state.masterVolume,
                isMuted: state.isMuted
            )
        }
    }

    /// WPE applies volume² × the app volume.
    private func effectiveVolume(sceneVolume: Float, appVolume: Float, isMuted: Bool) -> Float {
        guard !isMuted else { return 0 }
        let authored = sceneVolume * sceneVolume
        return max(0, min(1, authored * appVolume))
    }

    private static func stopAndDetachAll(in state: inout State) {
        for track in state.tracks {
            track.player.stop()
            state.engine.detach(track.player)
            if let environment = track.spatial?.environment {
                state.engine.detach(environment)
            }
        }
        state.engine.stop()
        state.tracks.removeAll(keepingCapacity: false)
    }

    private static func stopTrack(at index: Int, state: inout State) {
        guard state.tracks.indices.contains(index) else { return }
        state.tracks[index].enabled = false
        state.tracks[index].scriptPaused = false
        state.tracks[index].epoch &+= 1
        state.tracks[index].player.stop()
        state.tracks[index].scheduledFiles.removeAll(keepingCapacity: false)
        state.tracks[index].scheduler.reset()
        state.tracks[index].needsReschedule = true
        state.tracks[index].scheduledRandomDelay = nil
        state.tracks[index].delayRemaining = nil
    }

    private static func derivedSeed(base: UInt64, index: Int) -> UInt64 {
        base &+ UInt64(index) &* 0x9E37_79B9_7F4A_7C15
    }
}
#endif
