import AVFoundation
import CoreAudio
import Foundation
@testable import LiveWallpaper
import LiveWallpaperProWPE
import simd
import Testing

struct WPESoundRuntimeTests {

    private static var hasOutputDevice: Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain
        )
        var device = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout.size(ofValue: device))
        return AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr && device != kAudioObjectUnknown
    }

    @Test("Single scheduler accepts one file, stops, then explicit reset can replay")
    func singleSchedulerStopsAfterOneFile() {
        var scheduler = WPESoundPathScheduler(playbackMode: "single", seed: 23)
        let firstCandidates = scheduler.candidates(pathCount: 4)
        #expect(!firstCandidates.isEmpty)

        scheduler.didSchedule()
        #expect(scheduler.candidates(pathCount: 4).isEmpty)

        scheduler.reset()
        #expect(scheduler.candidates(pathCount: 4) == firstCandidates)
    }

    @Test("Random scheduler is reproducible for an injected seed")
    func randomSchedulerIsSeeded() throws {
        var lhs = WPESoundPathScheduler(playbackMode: "random", seed: 0xC0FFEE)
        var rhs = WPESoundPathScheduler(playbackMode: "random", seed: 0xC0FFEE)
        var lhsSelections: [Int] = []
        var rhsSelections: [Int] = []

        for _ in 0..<12 {
            let lhsIndex = try #require(lhs.candidates(pathCount: 5).first)
            let rhsIndex = try #require(rhs.candidates(pathCount: 5).first)
            lhsSelections.append(lhsIndex)
            rhsSelections.append(rhsIndex)
            lhs.didSchedule()
            rhs.didSchedule()
        }

        #expect(lhsSelections == rhsSelections)
        #expect(Set(lhsSelections).count > 1)
    }

    @Test("Unknown playback mode normalizes to loop at the runtime boundary")
    func unknownPlaybackModeFallsBackToLoop() {
        var scheduler = WPESoundPathScheduler(playbackMode: "future-mode", seed: 1)
        #expect(scheduler.mode == .loop)
        var loop = WPESoundPathScheduler(playbackMode: "loop", seed: 1)
        #expect(scheduler.candidates(pathCount: 2) == loop.candidates(pathCount: 2))
    }

    @Test("Parses sound object with array of paths")
    func parsesSoundObjectWithArrayPaths() throws {
        let json = #"""
        {
            "camera": {"center":"0 0 0"},
            "general": {"orthogonalprojection":{"width":100,"height":100,"auto":true}},
            "objects": [{
                "id": 7,
                "name": "BGM",
                "type": "sound",
                "sound": ["sounds/track1.mp3", "sounds/track2.mp3"],
                "volume": 0.5,
                "playbackmode": "loop"
            }]
        }
        """#
        let document = try WPESceneDocumentParser.parse(data: Data(json.utf8))
        #expect(document.soundObjects.count == 1)
        let sound = try #require(document.soundObjects.first)
        #expect(sound.soundRelativePaths == ["sounds/track1.mp3", "sounds/track2.mp3"])
        #expect(sound.volume == 0.5)
        #expect(sound.playbackMode == "loop")
    }

    @Test("Parses sound object with single string path")
    func parsesSoundObjectWithStringPath() throws {
        let json = #"""
        {
            "camera": {"center":"0 0 0"},
            "general": {"orthogonalprojection":{"width":100,"height":100,"auto":true}},
            "objects": [{
                "id": 7,
                "name": "Single",
                "type": "sound",
                "sound": "sounds/single.wav"
            }]
        }
        """#
        let document = try WPESceneDocumentParser.parse(data: Data(json.utf8))
        let sound = try #require(document.soundObjects.first)
        #expect(sound.soundRelativePaths == ["sounds/single.wav"])
        #expect(sound.volume == 1)
    }

    @Test("Sound visibility and volume user bindings preserve provenance and stay incremental")
    func soundBindingsPreserveAndResolve() throws {
        let payload: [String: Any] = [
            "camera": ["center": "0 0 0"],
            "general": ["orthogonalprojection": ["width": 100, "height": 100, "auto": true]],
            "objects": [
                ["id": 3, "name": "Hidden group", "visible": false],
                [
                    "id": 7,
                    "parent": 3,
                    "name": "Bound BGM",
                    "type": "sound",
                    "sound": ["sounds/bgm.wav"],
                    "volume": ["user": "musicVolume", "value": 0.25],
                    "visible": ["user": "musicEnabled", "value": true]
                ]
            ]
        ]
        let data = try JSONSerialization.data(withJSONObject: payload)
        let document = try WPESceneDocumentParser.parse(
            data: data,
            userValues: ["musicVolume": .number(0.75), "musicEnabled": .bool(true)]
        )
        let sound = try #require(document.soundObjects.first)

        #expect(sound.volume == 0.75)
        #expect(sound.volumeField.seed == 0.25)
        #expect(sound.volumeField.resolvedValue == 0.75)
        #expect(sound.volumeField.userBindings == [
            WPESceneAuthoredUserBinding(propertyKey: "musicVolume")
        ])
        #expect(sound.visibleField.seed)
        #expect(sound.visibleField.resolvedValue)
        #expect(sound.visible == false) // hidden ancestor is folded into the initial gate

        let volumeBinding = try #require(WPEParityUserProperties.bindings(document: document)["musicVolume"]?.first)
        #expect(volumeBinding.target == .soundObject(id: "7"))
        #expect(volumeBinding.kind == .volume)
        #expect(volumeBinding.action == .incremental)
        let visibleBinding = try #require(WPEParityUserProperties.bindings(document: document)["musicEnabled"]?.first)
        #expect(visibleBinding.target == .objectResource(objectID: "7", field: "visible"))
        #expect(visibleBinding.kind == .resource)
        #expect(visibleBinding.action == .reload)
        #expect(WPEScenePropertyPatch(
            bindingsByProperty: WPEParityUserProperties.bindings(document: document),
            oldValues: ["musicVolume": .number(0.25), "musicEnabled": .bool(true)],
            newValues: ["musicVolume": .number(0.75), "musicEnabled": .bool(false)]
        ).requiresReload)
    }

    @Test("Empty sound list rejects parse")
    func emptySoundRejected() throws {
        let json = #"""
        {
            "camera": {"center":"0 0 0"},
            "general": {"orthogonalprojection":{"width":100,"height":100,"auto":true}},
            "objects": [{
                "id": 7,
                "name": "Empty",
                "type": "sound",
                "sound": []
            }]
        }
        """#
        let document = try WPESceneDocumentParser.parse(data: Data(json.utf8))
        #expect(document.soundObjects.isEmpty)
    }

    /// Read through `playerVolume`, the only observable the master gain reaches.
    /// The scene volume is deliberately below 1 so an unclamped master above 1
    /// would scale the track UP instead of leaving it at its authored gain —
    /// with `sceneVolume == 1` the product clamp in `effectiveVolume` hides the
    /// missing clamp entirely.
    @Test("setMasterVolume clamps to [0, 1]")
    func masterVolumeClamps() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("WPESoundRuntimeMasterClamp-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Self.writeTinyWAV(to: root.appendingPathComponent("clamp.wav"))

        let runtime = WPESoundRuntime(
            resolver: WPEMultiRootResourceResolver(primaryRootURL: root, dependencyMounts: [])
        )
        defer { runtime.stop() }
        let sound = WPESceneSoundObject(
            id: "clamp",
            name: "Clamp",
            soundRelativePaths: ["clamp.wav"],
            volume: 0.5,
            playbackMode: "loop",
            startSilent: true
        )

        #expect(runtime.prepare(sounds: [sound]) == 1)
        var snapshot = try #require(runtime.debugTrackSnapshots().first)
        #expect(snapshot.playerVolume == 0.25)

        runtime.setMasterVolume(2.0)
        snapshot = try #require(runtime.debugTrackSnapshots().first)
        #expect(snapshot.playerVolume == 0.25, "master above 1 must not amplify the authored squared gain")

        runtime.setMasterVolume(-1.5)
        snapshot = try #require(runtime.debugTrackSnapshots().first)
        #expect(snapshot.playerVolume == 0)

        // Back inside the range the master scales normally, so the clamp is not
        // a latch: 0.5² scene × 0.5 master.
        runtime.setMasterVolume(0.5)
        snapshot = try #require(runtime.debugTrackSnapshots().first)
        #expect(snapshot.playerVolume == 0.125)
    }

    @Test("prepare() attaches without playing; play() is a no-op when nothing prepared")
    func prepareDefersPlayback() throws {
        let resolver = WPEMultiRootResourceResolver(
            primaryRootURL: FileManager.default.temporaryDirectory,
            dependencyMounts: []
        )
        let runtime = WPESoundRuntime(resolver: resolver)
        defer { runtime.stop() }
        let attached = runtime.prepare(sounds: [])
        #expect(attached == 0)
        #expect(runtime.play() == false)
    }

    @Test("prepare() then stop() without play() (stale-scene teardown) is safe")
    func prepareThenStopWithoutPlayIsSafe() throws {
        let resolver = WPEMultiRootResourceResolver(
            primaryRootURL: FileManager.default.temporaryDirectory,
            dependencyMounts: []
        )
        let runtime = WPESoundRuntime(resolver: resolver)
        _ = runtime.prepare(sounds: [])
        runtime.stop()
    }

    @Test("Scene sound schedules Ogg audio stored under an MP3 filename")
    func schedulesMislabeledOgg() throws {
        // 40 ms of synthetic mono silence, encoded as Ogg Opus.
        let silence = try #require(Data(base64Encoded: """
        T2dnUwACAAAAAAAAAAAuZ5AcAAAAAOOvOAABE09wdXNIZWFkAQE4AYC7AAAAAABPZ2dTAAAA
        AAAAAAAAAC5nkBwBAAAAhbF2dQEuT3B1c1RhZ3MGAAAAZmZtcGVnAQAAABQAAABlbmNvZGVy
        PUxhdmMgbGlib3B1c09nZ1MABLgIAAAAAAAALmeQHAIAAABV1D2ZAw4QD2gL5ME27MWNjElI
        QmzQaAfJcifhROpV8fDA0TIpMGgHyXnIyVfAohIj+lkgcA==
        """, options: .ignoreUnknownCharacters))
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("WPESoundOgg-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try silence.write(to: root.appendingPathComponent("sound.mp3"))
        let runtime = WPESoundRuntime(resolver: WPEMultiRootResourceResolver(primaryRootURL: root, dependencyMounts: []))
        defer { runtime.stop() }
        let sound = WPESceneSoundObject(
            id: "ogg", name: "Sound", soundRelativePaths: ["sound.mp3"],
            volume: 1, playbackMode: "single", startSilent: true
        )

        #expect(runtime.prepare(sounds: [sound]) == 1)
        let track = try #require(runtime.debugTrackSnapshots().first)
        #expect(track.scheduledSegmentCount == 1)
    }

    @Test("prepare streams a tiny WAV and retains all authored paths for scheduling")
    func prepareStreamsTinyWAVMultiPath() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("WPESoundRuntimeTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Self.writeTinyWAV(to: root.appendingPathComponent("first.wav"))
        try Self.writeTinyWAV(to: root.appendingPathComponent("second.wav"))

        let resolver = WPEMultiRootResourceResolver(primaryRootURL: root, dependencyMounts: [])
        let runtime = WPESoundRuntime(resolver: resolver, randomSeed: 99)
        defer { runtime.stop() }
        let sound = WPESceneSoundObject(
            id: "7",
            name: "Tiny",
            soundRelativePaths: ["first.wav", "second.wav"],
            volume: 0.4,
            playbackMode: "loop",
            startSilent: true
        )

        #expect(runtime.prepare(sounds: [sound]) == 1)
        let snapshot = try #require(runtime.debugTrackSnapshots().first)
        #expect(snapshot.availablePathCount == 2)
        // Look-ahead retains two randomly selected files before a sample plays.
        #expect(snapshot.scheduledSegmentCount == 2)
        let selected = try #require(snapshot.lastScheduledPathIndex)
        #expect((0 ..< snapshot.availablePathCount).contains(selected))
        #expect(snapshot.hasOpenFile)
        #expect(!snapshot.isEnabled)
    }

    @Test("A looping sound keeps the next segment queued so the wrap has no gap")
    func loopKeepsNextSegmentQueued() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("WPESoundRuntimeLoopGap-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Self.writeTinyWAV(to: root.appendingPathComponent("loop.wav"))

        let runtime = WPESoundRuntime(
            resolver: WPEMultiRootResourceResolver(primaryRootURL: root, dependencyMounts: [])
        )
        defer { runtime.stop() }
        let sound = WPESceneSoundObject(
            id: "loop",
            name: "Loop",
            soundRelativePaths: ["loop.wav"],
            volume: 1,
            playbackMode: "loop",
            startSilent: true
        )

        #expect(runtime.prepare(sounds: [sound]) == 1)
        let snapshot = try #require(runtime.debugTrackSnapshots().first)
        #expect(
            snapshot.scheduledSegmentCount >= 2,
            "a single-path loop must queue the wrap ahead, else every wrap is an audible gap"
        )
    }

    @Test("A single-shot sound queues exactly one segment")
    func singleQueuesOneSegment() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("WPESoundRuntimeSingle-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Self.writeTinyWAV(to: root.appendingPathComponent("once.wav"))

        let runtime = WPESoundRuntime(
            resolver: WPEMultiRootResourceResolver(primaryRootURL: root, dependencyMounts: [])
        )
        defer { runtime.stop() }
        let sound = WPESceneSoundObject(
            id: "once",
            name: "Once",
            soundRelativePaths: ["once.wav"],
            volume: 1,
            playbackMode: "single",
            startSilent: true
        )

        #expect(runtime.prepare(sounds: [sound]) == 1)
        let snapshot = try #require(runtime.debugTrackSnapshots().first)
        #expect(snapshot.scheduledSegmentCount == 1, "single must not be doubled by look-ahead")
    }

    @Test("Effective visibility gates initial sound and live bindings update visibility and volume")
    func visibilityAndVolumeBindingsUpdatePreparedTrack() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("WPESoundRuntimeBindings-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Self.writeTinyWAV(to: root.appendingPathComponent("bound.wav"))

        let runtime = WPESoundRuntime(
            resolver: WPEMultiRootResourceResolver(primaryRootURL: root, dependencyMounts: [])
        )
        defer { runtime.stop() }
        runtime.setMuted(true)
        let sound = WPESceneSoundObject(
            id: "bound",
            name: "Bound",
            soundRelativePaths: ["bound.wav"],
            volume: 0.25,
            playbackMode: "loop",
            startSilent: false,
            visible: false
        )

        #expect(runtime.prepare(sounds: [sound]) == 1)
        var snapshot = try #require(runtime.debugTrackSnapshots().first)
        #expect(snapshot.id == "bound")
        #expect(!snapshot.isVisible)
        #expect(!snapshot.isEnabled)
        #expect(snapshot.sceneVolume == 0.25)

        runtime.setVisible(true, forSoundID: "bound")
        runtime.setVolume(4, forSoundID: "bound")
        snapshot = try #require(runtime.debugTrackSnapshots().first)
        #expect(snapshot.isVisible)
        #expect(snapshot.isEnabled)
        #expect(snapshot.sceneVolume == 1)

        runtime.setVisible(false, forSoundID: "bound")
        snapshot = try #require(runtime.debugTrackSnapshots().first)
        #expect(!snapshot.isVisible)
        #expect(!snapshot.isEnabled)
        #expect(snapshot.hasOpenFile == false)
    }

    // MARK: - PAR-12: master mute is gain-only (WPE keeps the audio timeline running)

    @Test("Master mute zeroes player gain and unmute restores per-track volume")
    func muteIsGainOnlyOnPlayerGain() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("WPESoundRuntimeMuteGain-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Self.writeTinyWAV(to: root.appendingPathComponent("gain.wav"))

        let runtime = WPESoundRuntime(
            resolver: WPEMultiRootResourceResolver(primaryRootURL: root, dependencyMounts: [])
        )
        defer { runtime.stop() }
        let sound = WPESceneSoundObject(
            id: "gain",
            name: "Gain",
            soundRelativePaths: ["gain.wav"],
            volume: 0.5,
            playbackMode: "loop",
            startSilent: true
        )

        #expect(runtime.prepare(sounds: [sound]) == 1)
        var snapshot = try #require(runtime.debugTrackSnapshots().first)
        #expect(snapshot.playerVolume == 0.25)

        runtime.setMuted(true)
        snapshot = try #require(runtime.debugTrackSnapshots().first)
        #expect(snapshot.playerVolume == 0)

        runtime.setVolume(0.75, forSoundID: "gain")
        snapshot = try #require(runtime.debugTrackSnapshots().first)
        #expect(snapshot.playerVolume == 0)
        #expect(snapshot.sceneVolume == 0.75)

        runtime.setMuted(false)
        snapshot = try #require(runtime.debugTrackSnapshots().first)
        #expect(snapshot.playerVolume == 0.5625)
    }

    @Test("Mute stops the engine outright and unmute restarts it", .enabled(if: hasOutputDevice, "No default audio output device"))
    func muteStopsTheEngine() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("WPESoundRuntimeMuteRun-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Self.writeTinyWAV(to: root.appendingPathComponent("run.wav"))

        let runtime = WPESoundRuntime(
            resolver: WPEMultiRootResourceResolver(primaryRootURL: root, dependencyMounts: [])
        )
        defer { runtime.stop() }
        let sound = WPESceneSoundObject(
            id: "run",
            name: "Run",
            soundRelativePaths: ["run.wav"],
            volume: 1,
            playbackMode: "loop",
            startSilent: false
        )

        #expect(runtime.prepare(sounds: [sound]) == 1)
        #expect(!runtime.debugEngineIsRunning())
        runtime.setMuted(true)
        #expect(!runtime.debugEngineIsRunning())

        runtime.setMuted(false)
        try #require(runtime.play(), "Audio output exists but the prepared engine did not start; playback assertions were not reached")
        #expect(runtime.debugEngineIsRunning())

        runtime.setMuted(true)
        #expect(
            !runtime.debugEngineIsRunning(),
            "mute must stop decode and render callbacks, not just zero the gain"
        )
        runtime.setMuted(false)
        #expect(runtime.debugEngineIsRunning(), "unmute must restart the engine")
    }

    @Test("Unmuting stays paused while suspended; resume then restarts it", .enabled(if: hasOutputDevice, "No default audio output device"))
    func muteAndSuspendAreIndependentPauseReasons() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("WPESoundRuntimeSuspend-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Self.writeTinyWAV(to: root.appendingPathComponent("suspend.wav"))

        let runtime = WPESoundRuntime(
            resolver: WPEMultiRootResourceResolver(primaryRootURL: root, dependencyMounts: [])
        )
        defer { runtime.stop() }
        let sound = WPESceneSoundObject(
            id: "suspend",
            name: "Suspend",
            soundRelativePaths: ["suspend.wav"],
            volume: 1,
            playbackMode: "loop",
            startSilent: false
        )

        #expect(runtime.prepare(sounds: [sound]) == 1)
        try #require(runtime.play(), "Audio output exists but the prepared engine did not start; suspend assertions were not reached")

        runtime.setMuted(true)
        runtime.pause()
        #expect(!runtime.debugEngineIsRunning())
        runtime.setMuted(false)
        #expect(!runtime.debugEngineIsRunning(), "unmute must not defeat a performance suspend")
        runtime.resume()
        #expect(runtime.debugEngineIsRunning())
        let snapshot = try #require(runtime.debugTrackSnapshots().first)
        #expect(snapshot.playerVolume > 0, "resume must restore the unmuted gain")
    }

    @Test("Engine pauses when no track is enabled, muted or not", .enabled(if: hasOutputDevice, "No default audio output device"))
    func enginePausesWithoutEnabledTracks() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("WPESoundRuntimeIdle-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Self.writeTinyWAV(to: root.appendingPathComponent("idle.wav"))
        let resolver = WPEMultiRootResourceResolver(primaryRootURL: root, dependencyMounts: [])

        let runtime = WPESoundRuntime(resolver: resolver)
        defer { runtime.stop() }
        let silent = WPESceneSoundObject(
            id: "idle",
            name: "Idle",
            soundRelativePaths: ["idle.wav"],
            volume: 1,
            playbackMode: "loop",
            startSilent: true
        )
        #expect(runtime.prepare(sounds: [silent]) == 1)
        #expect(runtime.play() == false)
        #expect(!runtime.debugEngineIsRunning())

        let audible = WPESceneSoundObject(
            id: "idle",
            name: "Idle",
            soundRelativePaths: ["idle.wav"],
            volume: 1,
            playbackMode: "loop",
            startSilent: false
        )
        #expect(runtime.prepare(sounds: [audible]) == 1)
        try #require(runtime.play(), "Audio output exists but the prepared engine did not start; visibility assertions were not reached")
        runtime.setVisible(false, forSoundID: "idle")
        #expect(!runtime.debugEngineIsRunning(), "disabling the last track must pause the engine")
    }

    @Test("A muted loop stops advancing and resumes where it stopped", .enabled(if: hasOutputDevice, "No default audio output device"))
    func mutedLoopStopsAdvancing() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("WPESoundRuntimeMutedLoop-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Self.writeTinyWAV(to: root.appendingPathComponent("a.wav"))
        try Self.writeTinyWAV(to: root.appendingPathComponent("b.wav"))

        let runtime = WPESoundRuntime(
            resolver: WPEMultiRootResourceResolver(primaryRootURL: root, dependencyMounts: [])
        )
        defer { runtime.stop() }
        let sound = WPESceneSoundObject(
            id: "mutedloop",
            name: "MutedLoop",
            soundRelativePaths: ["a.wav", "b.wav"],
            volume: 1,
            playbackMode: "loop",
            startSilent: false
        )

        #expect(runtime.prepare(sounds: [sound]) == 1)
        try #require(runtime.play(), "Audio output exists but the loop engine did not start")
        // Control group: prepare() only queues two segments, so three delivered
        // completions prove a refilled one rendered end-to-end.
        let runningDeadline = Date().addingTimeInterval(3)
        while runtime.debugRenderedCompletionCount() < 3, Date() < runningDeadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        let controlCompletions = runtime.debugRenderedCompletionCount()
        try #require(controlCompletions > 0, "No control-loop callbacks in 3 seconds despite a running engine; audio behavior is unverified and the cause is unknown")
        #expect(controlCompletions >= 3, "control group: an unmuted loop must keep scheduling segments")

        runtime.setMuted(true)
        // Let any in-flight completion from before the mute settle before sampling.
        try await Task.sleep(nanoseconds: 200_000_000)
        let quiesced = runtime.debugRenderedCompletionCount()
        try await Task.sleep(nanoseconds: 500_000_000)
        #expect(
            runtime.debugRenderedCompletionCount() == quiesced,
            "a muted loop must stop advancing; the engine is paused, not just silenced"
        )
    }

    @Test("A muted single-shot is held, not consumed, and completes after unmute", .enabled(if: hasOutputDevice, "No default audio output device"))
    func mutedSingleShotIsHeldThenCompletes() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("WPESoundRuntimeMutedSingle-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        // 1 s of audio so the mute below lands well before the file can finish.
        try Self.writeTinyWAV(to: root.appendingPathComponent("one.wav"), frameLength: 8000)

        let runtime = WPESoundRuntime(
            resolver: WPEMultiRootResourceResolver(primaryRootURL: root, dependencyMounts: [])
        )
        defer { runtime.stop() }
        let sound = WPESceneSoundObject(
            id: "one",
            name: "One",
            soundRelativePaths: ["one.wav"],
            volume: 1,
            playbackMode: "single",
            startSilent: false
        )

        // Establish observable output with a throwaway loop before testing the single shot.
        try Self.writeTinyWAV(to: root.appendingPathComponent("probe.wav"))
        let probe = WPESceneSoundObject(
            id: "probe",
            name: "Probe",
            soundRelativePaths: ["probe.wav"],
            volume: 1,
            playbackMode: "loop",
            startSilent: false
        )
        #expect(runtime.prepare(sounds: [probe]) == 1)
        try #require(runtime.play(), "Audio output exists but the control-loop engine did not start")
        let probeDeadline = Date().addingTimeInterval(3)
        while runtime.debugRenderedCompletionCount() == 0, Date() < probeDeadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        try #require(runtime.debugRenderedCompletionCount() > 0, "No control-loop callbacks in 3 seconds; the single-shot behavior is unverified and the cause is unknown")

        #expect(runtime.prepare(sounds: [sound]) == 1)
        try #require(runtime.play(), "The single-shot engine did not start after the control succeeded")
        runtime.setMuted(true)

        // Muted for several times the file's own duration: a paused engine must not
        // consume it, so the track is still pending when we unmute.
        try await Task.sleep(nanoseconds: 3_000_000_000)
        #expect(
            try #require(runtime.debugTrackSnapshots().first).isEnabled,
            "a muted single must be held, not silently consumed"
        )

        runtime.setMuted(false)
        let deadline = Date().addingTimeInterval(5)
        var snapshot = try #require(runtime.debugTrackSnapshots().first)
        while snapshot.isEnabled, Date() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
            snapshot = try #require(runtime.debugTrackSnapshots().first)
        }
        #expect(!snapshot.isEnabled, "after unmute the single must reach its completion")
        #expect(snapshot.scheduledSegmentCount == 0)
    }

    private static func spatialRuntime(files: [String]) throws -> (WPESoundRuntime, URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("WPESoundSpatial-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for file in files {
            try writeTinyWAV(to: root.appendingPathComponent(file))
        }
        return (WPESoundRuntime(resolver: WPEMultiRootResourceResolver(primaryRootURL: root, dependencyMounts: [])), root)
    }

    private static func snapshot(_ runtime: WPESoundRuntime, _ id: String) -> WPESoundRuntimeDebugTrackSnapshot? {
        runtime.debugTrackSnapshots().first { $0.id == id }
    }

    @Test("A spatial source sits at (0, 0, 99999) until the first frame publishes its position")
    func spatialSourceStartsFarAway() throws {
        let (runtime, root) = try Self.spatialRuntime(files: ["tone.wav"])
        defer { try? FileManager.default.removeItem(at: root) }
        defer { runtime.stop() }
        let spatial = WPESceneSoundObject(id: "spatial", name: "Spatial", soundRelativePaths: ["tone.wav"], volume: 1,
                                          playbackMode: "loop", startSilent: false, spatial: true)
        let flat = WPESceneSoundObject(id: "flat", name: "Flat", soundRelativePaths: ["tone.wav"], volume: 1,
                                       playbackMode: "loop", startSilent: false)
        #expect(runtime.prepare(sounds: [spatial, flat]) == 2)
        #expect(Self.snapshot(runtime, "spatial")?.spatialPosition == SIMD3(0, 0, 99999))
        runtime.setSpatialPosition(SIMD3(3, 4, 5), forSoundID: "spatial")
        runtime.setSpatialPosition(SIMD3(3, 4, 5), forSoundID: "flat")
        #expect(Self.snapshot(runtime, "spatial")?.spatialPosition == SIMD3(3, 4, 5))
        #expect(Self.snapshot(runtime, "flat")?.spatialPosition == nil)
        #expect(Self.snapshot(runtime, "flat")?.appliedDistance == nil)
    }

    @Test("A non-finite listener position keeps the last finite one")
    func nonFiniteSpatialPositionIsIgnored() throws {
        let (runtime, root) = try Self.spatialRuntime(files: ["tone.wav"])
        defer { try? FileManager.default.removeItem(at: root) }
        defer { runtime.stop() }
        let spatial = WPESceneSoundObject(id: "spatial", name: "Spatial", soundRelativePaths: ["tone.wav"], volume: 1,
                                          playbackMode: "loop", startSilent: true, spatial: true)
        #expect(runtime.prepare(sounds: [spatial]) == 1)
        runtime.setSpatialPosition(SIMD3(3, 4, 5), forSoundID: "spatial")
        runtime.setSpatialPosition(SIMD3(.nan, 0, .infinity), forSoundID: "spatial")
        #expect(Self.snapshot(runtime, "spatial")?.spatialPosition == SIMD3(3, 4, 5))
    }

    @Test("A prequeued hidden spatial track takes the distance current when it starts")
    func prequeuedSpatialTrackTakesDistanceAtStart() throws {
        let (runtime, root) = try Self.spatialRuntime(files: ["tone.wav"])
        defer { try? FileManager.default.removeItem(at: root) }
        defer { runtime.stop() }
        let spatial = WPESceneSoundObject(id: "spatial", name: "Spatial", soundRelativePaths: ["tone.wav"], volume: 1,
                                          playbackMode: "loop", startSilent: false, visible: false, spatial: true,
                                          attenuation: 2, minDistance: 40)
        #expect(runtime.prepare(sounds: [spatial]) == 1)
        #expect(Self.snapshot(runtime, "spatial")?.hasOpenFile == true)
        runtime.setDistance(attenuation: 3, minDistance: 5, forSoundID: "spatial")
        runtime.setVisible(true, forSoundID: "spatial")
        #expect(Self.snapshot(runtime, "spatial")?.appliedDistance == SIMD2(5, 3))
    }

    @Test("A loop's look-ahead refill keeps the playing stream's distance; a new stream takes the current one")
    func loopRefillKeepsPlayingStreamDistance() throws {
        let (runtime, root) = try Self.spatialRuntime(files: ["a.wav", "b.wav"])
        defer { try? FileManager.default.removeItem(at: root) }
        defer { runtime.stop() }
        let single = WPESceneSoundObject(id: "single", name: "Single", soundRelativePaths: ["a.wav"], volume: 1,
                                         playbackMode: "loop", startSilent: false, spatial: true, attenuation: 2,
                                         minDistance: 40)
        let pair = WPESceneSoundObject(id: "pair", name: "Pair", soundRelativePaths: ["a.wav", "b.wav"], volume: 1,
                                       playbackMode: "loop", startSilent: false, spatial: true, attenuation: 2,
                                       minDistance: 40)
        #expect(runtime.prepare(sounds: [single, pair]) == 2)
        runtime.play()
        #expect(Self.snapshot(runtime, "single")?.appliedDistance == SIMD2(40, 2))
        runtime.setDistance(attenuation: 3, minDistance: 5, forSoundID: "single")
        runtime.setDistance(attenuation: 3, minDistance: 5, forSoundID: "pair")

        runtime.debugCompleteHeadSegment(forSoundID: "single")
        #expect(Self.snapshot(runtime, "single")?.scheduledSegmentCount == 2)
        #expect(Self.snapshot(runtime, "single")?.appliedDistance == SIMD2(40, 2))
        runtime.debugCompleteHeadSegment(forSoundID: "pair")
        #expect(Self.snapshot(runtime, "pair")?.appliedDistance == SIMD2(5, 3))

        _ = runtime.applyScriptSoundCommand(.stop, forSoundID: "single", volume: 1)
        _ = runtime.applyScriptSoundCommand(.play, forSoundID: "single", volume: 1)
        #expect(Self.snapshot(runtime, "single")?.appliedDistance == SIMD2(5, 3))
    }

    @Test("A spatial stream held by mute or zero gain takes the distance current when it becomes audible")
    func heldSpatialStreamTakesDistanceWhenAudible() throws {
        let (runtime, root) = try Self.spatialRuntime(files: ["tone.wav"])
        defer { try? FileManager.default.removeItem(at: root) }
        defer { runtime.stop() }
        let muted = WPESceneSoundObject(id: "muted", name: "Muted", soundRelativePaths: ["tone.wav"], volume: 1,
                                        playbackMode: "loop", startSilent: false, spatial: true, attenuation: 2,
                                        minDistance: 40)
        let silent = WPESceneSoundObject(id: "silent", name: "Silent", soundRelativePaths: ["tone.wav"], volume: 0,
                                         playbackMode: "loop", startSilent: false, spatial: true, attenuation: 2,
                                         minDistance: 40)
        runtime.setMuted(true)
        #expect(runtime.prepare(sounds: [muted, silent]) == 2)
        runtime.play()
        runtime.setDistance(attenuation: 3, minDistance: 5, forSoundID: "muted")
        runtime.setDistance(attenuation: 3, minDistance: 5, forSoundID: "silent")
        runtime.setMuted(false)
        try #require(runtime.debugEngineIsRunning(), "This consumer guard requires a working audio output")
        #expect(Self.snapshot(runtime, "muted")?.appliedDistance == SIMD2(5, 3))
        runtime.setDistance(attenuation: 4, minDistance: 6, forSoundID: "silent")
        runtime.setVolume(1, forSoundID: "silent")
        #expect(Self.snapshot(runtime, "silent")?.appliedDistance == SIMD2(6, 4))
    }

    @Test("A spatial track with several files queues one file at a time so each file starts with the current distance")
    func multiFileSpatialTrackQueuesOneFile() throws {
        let (runtime, root) = try Self.spatialRuntime(files: ["a.wav", "b.wav"])
        defer { try? FileManager.default.removeItem(at: root) }
        defer { runtime.stop() }
        let pair = WPESceneSoundObject(id: "pair", name: "Pair", soundRelativePaths: ["a.wav", "b.wav"], volume: 1,
                                       playbackMode: "loop", startSilent: false, spatial: true)
        let flat = WPESceneSoundObject(id: "flat", name: "Flat", soundRelativePaths: ["a.wav", "b.wav"], volume: 1,
                                       playbackMode: "loop", startSilent: false)
        #expect(runtime.prepare(sounds: [pair, flat]) == 2)
        #expect(Self.snapshot(runtime, "pair")?.scheduledSegmentCount == 1,
                "a queued successor would start before its distance could be applied")
        #expect(Self.snapshot(runtime, "flat")?.scheduledSegmentCount == 2)
    }

    @Test("Spatial gain follows the clamped inverse model: ref / (ref + rolloff · (max(d, ref) − ref))")
    func spatialGainFollowsInverseClampedDistance() throws {
        func level(distance: Float) throws -> Float {
            let engine = AVAudioEngine()
            let output = try #require(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2))
            try engine.enableManualRenderingMode(.offline, format: output, maximumFrameCount: 4096)
            let player = AVAudioPlayerNode()
            let environment = AVAudioEnvironmentNode()
            engine.attach(player)
            WPESoundRuntime.connectSpatial(player, through: environment, engine: engine)
            WPESoundRuntime.applyDistance(to: environment, attenuation: 1.5, minDistance: 2)
            player.position = AVAudio3DPoint(x: 0, y: 0, z: -distance)
            let input = player.outputFormat(forBus: 0)
            #expect(input.channelCount == 2, "a stereo stream must be attenuated as well")
            let tone = try #require(AVAudioPCMBuffer(pcmFormat: input, frameCapacity: 4800))
            tone.frameLength = 4800
            for channel in 0 ..< Int(input.channelCount) {
                for index in 0 ..< 4800 {
                    tone.floatChannelData?[channel][index] = 0.5 * sin(Float(index) * 2 * .pi * 400 / Float(input.sampleRate))
                }
            }
            try engine.start()
            defer { engine.stop() }
            player.scheduleBuffer(tone, at: nil, options: .loops)
            player.play()
            let rendered = try #require(AVAudioPCMBuffer(pcmFormat: output, frameCapacity: 4096))
            var sum: Float = 0
            for pass in 0 ..< 4 {
                #expect(try engine.renderOffline(4096, to: rendered) == .success)
                guard pass == 3 else { continue }
                for channel in 0 ..< 2 {
                    for index in 0 ..< Int(rendered.frameLength) {
                        let sample = rendered.floatChannelData?[channel][index] ?? 0
                        sum += sample * sample
                    }
                }
            }
            return sqrt(sum / Float(rendered.frameLength * 2))
        }
        func gain(_ distance: Float) -> Float {
            2 / (2 + 1.5 * (max(distance, 2) - 2))
        }
        let near = try level(distance: 1)
        let reference = try level(distance: 2)
        let mid = try level(distance: 4)
        let far = try level(distance: 10)
        #expect(reference > 0)
        #expect(abs(near / reference - 1) < 0.02)
        #expect(abs(mid / reference - gain(4)) < 0.02)
        #expect(abs(far / reference - gain(10)) < 0.02)
    }

    @Test("Orthographic listener position is a unit direction, so default distances do not attenuate")
    func orthographicListenerPositionIsUnitLength() {
        let camera = WPEParityCamera(eye: .zero, center: SIMD3(0, 0, -1), up: SIMD3(0, 1, 0), size: SIMD2(1920, 1080),
                                     renderTargetSize: SIMD2(1920, 1080))
        let left = WPESoundRuntime.listenerPosition(source: SIMD3(100, 200, 0), camera: camera)
        #expect(abs(simd_length(left) - 1) < 1e-5)
        #expect(left.x < 0)
        #expect(left.y > 0)
        #expect(left.z > 0)
        let lifted = WPESoundRuntime.listenerPosition(source: SIMD3(960, 540, 375), camera: camera)
        #expect(abs(simd_length(lifted) - 0.5) < 1e-5)
    }

    @Test("Perspective listener position is the raw offset on the camera axes")
    func perspectiveListenerPositionIsRawOffset() {
        var camera = WPEParityCamera(eye: SIMD3(0, 0, 10), center: .zero, up: SIMD3(0, 1, 0), size: SIMD2(1920, 1080),
                                     renderTargetSize: SIMD2(1920, 1080))
        camera.scenePerspective = WPEParityScenePerspective()
        #expect(WPESoundRuntime.listenerPosition(source: SIMD3(3, 2, 0), camera: camera) == SIMD3(3, -2, 10))
    }

    private static func writeTinyWAV(to url: URL, frameLength: AVAudioFrameCount = 80) throws {
        let format = try #require(AVAudioFormat(
            standardFormatWithSampleRate: 8000,
            channels: 1
        ))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameLength))
        buffer.frameLength = frameLength
        if let samples = buffer.floatChannelData?[0] {
            for index in 0..<Int(buffer.frameLength) {
                samples[index] = 0
            }
        }
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
    }
}
