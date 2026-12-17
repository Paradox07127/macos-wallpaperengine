import Foundation
@testable import LiveWallpaperProWPE
import simd
import XCTest

final class ParityCameraQueueTests: XCTestCase {
    func testSequentialQueueFreezesHiddenAndAdvancesAfterFinishedStep() throws {
        let (queue, document) = try fixture(mode: "sequential", visible: [true, false, true]) { _, _ in
            XCTFail("sequential mode must not consume the scene random stream")
            return 0
        }
        var state = WPEParitySceneState(document: document, hdr: false)
        let world = matrix_identity_float4x4
        for index in [0, 2, 0] {
            let output = try XCTUnwrap(queue.advance(dt: 0.1, daytime: 0, world: world, orthographic: true, active: true,
                                                     state: &state))
            XCTAssertEqual(queue.selectedIndex, index)
            XCTAssertEqual(output.origin, SIMD3(Float((index + 1) * 10), 0, 0))
            XCTAssertEqual(output.angles, .zero)
            XCTAssertEqual(queue.selectedTime, 0.1)
        }
        state.set(.visible, of: "1", to: .zero)
        XCTAssertNil(queue.advance(dt: 100, daytime: 0, world: world, orthographic: true, active: true, state: &state))
        XCTAssertEqual(queue.selectedIndex, 0)
        XCTAssertEqual(queue.selectedTime, 0.1)
        state.set(.visible, of: "1", to: SIMD4(1, 0, 0, 0))
        _ = queue.advance(dt: 0.1, daytime: 0, world: world, orthographic: true, active: true, state: &state)
        XCTAssertEqual(queue.selectedIndex, 2)
    }

    func testRandomQueueConsumesOneInclusiveDrawAndScansToAvoidBoundaryRepeat() throws {
        var ranges: [[Int32]] = []
        var calls = 0
        let (queue, document) = try fixture(mode: "random", visible: [true, true, true]) { low, high in
            ranges.append([low, high])
            defer { calls += 1 }
            return calls == 3 ? 2 : 0
        }
        var state = WPEParitySceneState(document: document, hdr: false)
        for expected in [0, 1, 2, 0] {
            _ = queue.advance(dt: 0.1, daytime: 0, world: matrix_identity_float4x4, orthographic: true, active: true,
                              state: &state)
            XCTAssertEqual(queue.selectedIndex, expected)
        }
        XCTAssertEqual(calls, 4, "avoiding the last item scans the bag; it must not redraw RNG")
        XCTAssertEqual(ranges, [[0, 2], [0, 1], [0, 0], [0, 2]])
    }

    func testQueuePartialAxesKeepWorldDefaultsAndProjectionSpecificScalars() throws {
        let (queue, document) = try fixture(mode: "sequential", visible: [true]) { _, _ in 0 }
        var state = WPEParitySceneState(document: document, hdr: false)
        var world = matrix_identity_float4x4
        world.columns.1.y = 3
        world.columns.2.z = 4
        world.columns.3 = SIMD4(20, 30, 40, 1)
        let ortho = try XCTUnwrap(queue.advance(dt: 0.025, daytime: 0, world: world, orthographic: true, active: true,
                                                state: &state))
        XCTAssertEqual(ortho.origin, SIMD3(10, 30, 40))
        XCTAssertEqual(ortho.angles, .zero)
        XCTAssertEqual(queue.selectedZoom, 2)
        XCTAssertEqual(queue.selectedFOV, 50, "native only evaluates item zoom in an orthographic scene")
        XCTAssertNotNil(queue.advance(dt: 0.025, daytime: 0, world: world, orthographic: false, active: true,
                                      state: &state))
        XCTAssertEqual(queue.selectedZoom, 2)
        XCTAssertEqual(queue.selectedFOV, 60)
        XCTAssertEqual(queue.selectedTime, 0.05)
    }

    func testSharedClockResetsOnlyFinishedAndCanSuppressQueueEventDispatch() throws {
        let options: WPESceneJSONValue = .object([
            "fps": .number(10), "length": .number(1), "mode": .string("single"),
            "events": .array([.object(["name": .string("crossing"), "frame": .number(0)])]),
        ])
        let clock = try XCTUnwrap(WPEParityPropertyAnimation(property: .object([
            "animation": .object(["options": options]),
        ]), valueType: .float))
        let channel = try XCTUnwrap(WPEParityPropertyAnimation(property: .object([
            "animation": .object(["options": options, "c0": .array([
                .object(["frame": .number(0), "value": .number(7)]),
            ])]),
        ]), valueType: .float, sharingClock: clock))
        clock.advance(dt: 0.1, collectEvents: false)
        XCTAssertTrue(clock.finished)
        XCTAssertTrue(clock.firedEvents.isEmpty)
        XCTAssertEqual(channel.time, clock.time)
        XCTAssertEqual(channel.value?.x, 7)
        clock.resetFinished()
        XCTAssertEqual(clock.time, 0)
        XCTAssertFalse(clock.finished)
        channel.advance(dt: 0.025, frameStamp: 1)
        XCTAssertEqual(clock.firedEvents.map(\.name), ["crossing"])
        clock.advance(dt: 0.025, frameStamp: 1)
        XCTAssertEqual(clock.time, 0.025, "shared samplers cannot advance the same root twice in one frame")
        clock.resetFinished()
        XCTAssertEqual(clock.time, 0.025, "resetFinished must not restart a running queue item")
    }

    func testPathInterpolatesIntegerFramesAndShowsTheLastFrameOnceFinished() throws {
        let (queue, document) = try ramp(mode: "single")
        var state = WPEParitySceneState(document: document, hdr: false)
        let identity = matrix_identity_float4x4
        var output = try XCTUnwrap(queue.advance(dt: 0.15, daytime: 0, world: identity, orthographic: true,
                                                 active: true, state: &state))
        XCTAssertEqual(output.origin.x, 15, accuracy: 0.02)
        output = try XCTUnwrap(queue.advance(dt: 0.1, daytime: 0, world: identity, orthographic: true, active: true,
                                             state: &state))
        XCTAssertEqual(output.origin.x, 20, accuracy: 1e-4, "a finished single path samples frame `length`")
    }

    func testLoopWrapsAndMirrorReflectsThePathClock() throws {
        let identity = matrix_identity_float4x4
        let (loop, loopDocument) = try ramp(mode: "loop")
        var loopState = WPEParitySceneState(document: loopDocument, hdr: false)
        let wrapped = try XCTUnwrap(loop.advance(dt: 0.25, daytime: 0, world: identity, orthographic: true,
                                                 active: true, state: &loopState))
        XCTAssertEqual(wrapped.origin.x, 5, accuracy: 0.02)
        let (mirror, mirrorDocument) = try ramp(mode: "mirror")
        var mirrorState = WPEParitySceneState(document: mirrorDocument, hdr: false)
        let reflected = try XCTUnwrap(mirror.advance(dt: 0.25, daytime: 0, world: identity, orthographic: true,
                                                     active: true, state: &mirrorState))
        XCTAssertEqual(reflected.origin.x, 15, accuracy: 0.02)
    }

    func testRateScalesThePathClockAndTimeOfDayIgnoresIt() throws {
        let identity = matrix_identity_float4x4
        let (fast, fastDocument) = try ramp(mode: "single", rate: 2)
        var fastState = WPEParitySceneState(document: fastDocument, hdr: false)
        let doubled = try XCTUnwrap(fast.advance(dt: 0.05, daytime: 0, world: identity, orthographic: true,
                                                 active: true, state: &fastState))
        XCTAssertEqual(doubled.origin.x, 10, accuracy: 0.02)
        let (day, dayDocument) = try ramp(mode: "timeofday", rate: 2)
        var dayState = WPEParitySceneState(document: dayDocument, hdr: false)
        let noon = try XCTUnwrap(day.advance(dt: 0.05, daytime: 0.75, world: identity, orthographic: true,
                                             active: true, state: &dayState))
        XCTAssertEqual(noon.origin.x, 15, accuracy: 0.02, "time of day sets the clock to duration · daytime")
    }

    func testNonfiniteScriptRateOnALoopingPathSamplesFrameZeroInsteadOfTrapping() throws {
        let (queue, document) = try ramp(mode: "loop")
        var state = WPEParitySceneState(document: document, hdr: false)
        state.setScriptField("paths.0.rate", of: "1", to: .vector(SIMD4(.infinity, 0, 0, 0)), invalidating: .none)
        let output = try XCTUnwrap(queue.advance(dt: 0.1, daytime: 0, world: matrix_identity_float4x4, orthographic: true,
                                                 active: true, state: &state))
        XCTAssertTrue(output.origin.x.isNaN, "a NaN clock truncates to frame 0 and interpolates with a NaN fraction")
    }

    func testPathEventsAndRepeatedSequence() throws {
        let (queue, document) = try fixture(mode: "sequential", visible: [true, true]) { _, _ in 0 }
        var state = WPEParitySceneState(document: document, hdr: false)
        let identity = matrix_identity_float4x4
        var fired: [[String]] = []
        for _ in 0 ..< 3 {
            _ = queue.advance(dt: 0.1, daytime: 0, world: identity, orthographic: true, active: true, state: &state)
            fired.append(queue.firedEvents.flatMap { [$0.type, $0.path?.name ?? "-", $0.path?.id ?? "-"] })
        }
        XCTAssertEqual(fired, [
            ["pathstarted", "path0", "100", "pathcompleted", "path0", "100"],
            ["pathstarted", "path1", "101", "pathcompleted", "path1", "101"],
            ["pathstarted", "path0", "100", "pathcompleted", "path0", "100"],
        ], "a repeated sequence never reports allpathscompleted")
    }

    func testSequenceWithoutRepeatCompletesOnceAndDisablesTheCamera() throws {
        let (queue, document) = try fixture(mode: "sequential", visible: [true, true],
                                            flags: ["repeatsequence": false, "disableaftercompletion": ["value": true]]) { _, _ in 0 }
        var state = WPEParitySceneState(document: document, hdr: false)
        let identity = matrix_identity_float4x4
        var fired: [[WPEParityCameraQueue.Event]] = []
        for _ in 0 ..< 4 {
            _ = queue.advance(dt: 0.1, daytime: 0, world: identity, orthographic: true, active: true, state: &state)
            fired.append(queue.firedEvents)
            queue.applyCompletionDisable(state: &state, engine: nil)
        }
        XCTAssertEqual(fired.map { $0.map(\.type) }, [["pathstarted", "pathcompleted"], ["pathstarted", "pathcompleted"],
                                                      ["allpathscompleted"], []])
        XCTAssertNil(fired[2].first?.path)
        XCTAssertEqual(queue.selectedIndex, 1, "the finished sequence keeps its last path")
        XCTAssertFalse(state.isVisible("1"))
    }

    func testCompletionHandlerRestartKeepsTheCameraVisible() throws {
        let (queue, document) = try fixture(mode: "sequential", visible: [true, true],
                                            flags: ["repeatsequence": false, "disableaftercompletion": ["value": true]]) { _, _ in 0 }
        var state = WPEParitySceneState(document: document, hdr: false)
        let identity = matrix_identity_float4x4
        for _ in 0 ..< 3 {
            _ = queue.advance(dt: 0.1, daytime: 0, world: identity, orthographic: true, active: true, state: &state)
        }
        XCTAssertEqual(queue.firedEvents.map(\.type), ["allpathscompleted"])
        XCTAssertTrue(state.isVisible("1"), "the camera stays enabled until its completion handlers have run")
        XCTAssertEqual(queue.command(.restart, item: 0, value: 0, visible: true, cameraVisible: true, daytime: 0), 1)
        queue.applyCompletionDisable(state: &state, engine: nil)
        XCTAssertTrue(state.isVisible("1"), "a handler that restarted the sequence cancels the automatic disable")
        _ = queue.advance(dt: 0.05, daytime: 0, world: identity, orthographic: true, active: true, state: &state)
        XCTAssertEqual(queue.selectedIndex, 0)
        XCTAssertEqual(queue.firedEvents.map(\.type), ["pathstarted"])
    }

    func testHidingThePlayingLastUnplayedPathCompletesTheSequence() throws {
        let (queue, document) = try fixture(mode: "sequential", visible: [true, true],
                                            flags: ["repeatsequence": false, "disableaftercompletion": ["value": true]]) { _, _ in 0 }
        var state = WPEParitySceneState(document: document, hdr: false)
        let identity = matrix_identity_float4x4
        for _ in 0 ..< 3 {
            _ = queue.advance(dt: 0.05, daytime: 0, world: identity, orthographic: true, active: true, state: &state)
        }
        XCTAssertEqual(queue.selectedIndex, 1)
        XCTAssertEqual(queue.firedEvents.map(\.type), ["pathstarted"])
        state.setScriptField("paths.1.visible", of: "1", to: .vector(.zero), invalidating: .none)
        XCTAssertNil(queue.advance(dt: 0.05, daytime: 0, world: identity, orthographic: true, active: true, state: &state))
        XCTAssertEqual(queue.firedEvents.map(\.type), ["allpathscompleted"])
        queue.applyCompletionDisable(state: &state, engine: nil)
        XCTAssertFalse(state.isVisible("1"))
    }

    func testHidingARequestedPathCancelsTheRequestAndKeepsTheCurrentPath() throws {
        let (queue, document) = try fixture(mode: "sequential", visible: [true, true, true]) { _, _ in 0 }
        var state = WPEParitySceneState(document: document, hdr: false)
        let identity = matrix_identity_float4x4
        _ = queue.advance(dt: 0.05, daytime: 0, world: identity, orthographic: true, active: true, state: &state)
        XCTAssertEqual(queue.selectedIndex, 0)
        XCTAssertEqual(queue.command(.play, item: 1, value: 0, visible: true, cameraVisible: true, daytime: 0), 1)
        state.setScriptField("paths.1.visible", of: "1", to: .vector(.zero), invalidating: .none)
        _ = queue.advance(dt: 0.025, daytime: 0, world: identity, orthographic: true, active: true, state: &state)
        XCTAssertEqual(queue.selectedIndex, 0)
        XCTAssertEqual(queue.firedEvents.map(\.type), [])
    }

    func testARequestForAPathHiddenAgainBeforeTheAdvanceKeepsTheCurrentPath() throws {
        let (queue, document) = try fixture(mode: "sequential", visible: [true, false, true]) { _, _ in 0 }
        var state = WPEParitySceneState(document: document, hdr: false)
        let identity = matrix_identity_float4x4
        _ = queue.advance(dt: 0.05, daytime: 0, world: identity, orthographic: true, active: true, state: &state)
        XCTAssertEqual(queue.selectedIndex, 0)
        XCTAssertEqual(queue.command(.play, item: 1, value: 0, visible: true, cameraVisible: true, daytime: 0), 1)
        state.setScriptField("paths.1.visible", of: "1", to: .vector(.zero), invalidating: .none)
        _ = queue.advance(dt: 0.025, daytime: 0, world: identity, orthographic: true, active: true, state: &state)
        XCTAssertEqual(queue.selectedIndex, 0, "a stale request for a hidden path switched the queue")
        XCTAssertEqual(queue.firedEvents.map(\.type), [])
    }

    func testTimeOfDayGetFrameReadsTheCurrentDaytimeBeforeSelection() throws {
        let (queue, _) = try ramp(mode: "timeofday")
        XCTAssertEqual(queue.command(.getFrame, item: 0, value: 0, visible: true, cameraVisible: true, daytime: 0.5), 1)
    }

    func testBackgroundPlayOffHoldsAnInactiveCamera() throws {
        let (queue, document) = try fixture(mode: "sequential", visible: [true], flags: ["backgroundplay": false]) { _, _ in 0 }
        var state = WPEParitySceneState(document: document, hdr: false)
        let identity = matrix_identity_float4x4
        XCTAssertNil(queue.advance(dt: 0.05, daytime: 0, world: identity, orthographic: true, active: false, state: &state))
        XCTAssertNil(queue.selectedIndex)
        XCTAssertNotNil(queue.advance(dt: 0.05, daytime: 0, world: identity, orthographic: true, active: true,
                                      state: &state))
        XCTAssertEqual(queue.selectedTime, 0.05)
    }

    func testScriptWrittenPathVisibilityAndRateDriveSelectionAndClock() throws {
        let (queue, document) = try fixture(mode: "sequential", visible: [true, true]) { _, _ in 0 }
        var state = WPEParitySceneState(document: document, hdr: false)
        let identity = matrix_identity_float4x4
        state.setScriptField("paths.0.visible", of: "1", to: .vector(.zero), invalidating: .none)
        state.setScriptField("paths.1.rate", of: "1", to: .vector(SIMD4(2, 0, 0, 0)), invalidating: .none)
        _ = queue.advance(dt: 0.025, daytime: 0, world: identity, orthographic: true, active: true, state: &state)
        XCTAssertEqual(queue.selectedIndex, 1, "a path hidden by its script is not selectable")
        XCTAssertEqual(queue.selectedTime, 0.05, "the item clock advances by dt times the live path rate")
        state.setScriptField("paths.1.visible", of: "1", to: .vector(.zero), invalidating: .none)
        state.setScriptField("paths.0.visible", of: "1", to: .vector(SIMD4(1, 0, 0, 0)), invalidating: .none)
        _ = queue.advance(dt: 0.025, daytime: 0, world: identity, orthographic: true, active: true, state: &state)
        XCTAssertEqual(queue.selectedIndex, 0, "hiding the playing path releases it and restarts selection")
        XCTAssertEqual(queue.firedEvents.map(\.type), ["pathstarted"])
        state.setScriptField("paths.0.visible", of: "1", to: .vector(.zero), invalidating: .none)
        XCTAssertNil(queue.advance(dt: 0.025, daytime: 0, world: identity, orthographic: true, active: true, state: &state))
        XCTAssertFalse(queue.hasEligibleItems)
    }

    func testPathItemScriptsDoNotPreventTheQueue() throws {
        var record: [String: Any] = ["options": ["fps": 10, "length": 1, "mode": "single"], "name": "scripted", "id": 1,
                                     "eye": ["c0": [["frame": 0, "value": 3]]]]
        record["rate"] = ["value": 1, "script": "export function update(value) { return value; }"]
        let (queue, document) = try queue(records: [record], mode: "sequential", flags: [:]) { _, _ in 0 }
        var state = WPEParitySceneState(document: document, hdr: false)
        let output = try XCTUnwrap(queue.advance(dt: 0.025, daytime: 0, world: matrix_identity_float4x4, orthographic: true,
                                                 active: true, state: &state))
        XCTAssertEqual(output.origin.x, 3)
    }

    private func ramp(mode: String, rate: Double? = nil) throws -> (WPEParityCameraQueue, WPESceneDocument) {
        var options: [String: Any] = ["fps": 10, "length": 2, "mode": mode]
        options["rate"] = rate
        let record: [String: Any] = ["options": options, "name": "ramp", "id": 5,
                                     "eye": ["c0": [["frame": 0, "value": 0], ["frame": 2, "value": 20]]]]
        return try queue(records: [record], mode: "sequential", flags: [:]) { _, _ in 0 }
    }

    private func fixture(mode: String, visible: [Bool], flags: [String: Any] = [:],
                         random: @escaping (Int32, Int32) -> Int32) throws -> (WPEParityCameraQueue, WPESceneDocument) {
        func keys(_ value: Int) -> [[String: Any]] {
            [["frame": 0, "value": value]]
        }
        let records = visible.enumerated().map { index, visible -> [String: Any] in
            ["options": ["fps": 10, "length": 1, "mode": "single"], "visible": visible,
             "name": "path\(index)", "id": 100 + index,
             "eye": ["c0": keys((index + 1) * 10)], "center": ["c0": keys((index + 1) * 10)],
             "zoom": keys(2 + index), "fov": keys(60 + index)]
        }
        return try queue(records: records, mode: mode, flags: flags, random: random)
    }

    private func queue(records: [[String: Any]], mode: String, flags: [String: Any],
                       random: @escaping (Int32, Int32) -> Int32) throws -> (WPEParityCameraQueue, WPESceneDocument) {
        var object: [String: Any] = ["id": 1, "camera": "default", "path": "camera.json", "queuemode": mode]
        object.merge(flags) { _, flag in flag }
        let scene: [String: Any] = [
            "camera": ["eye": "0 0 0", "center": "0 0 -1", "up": "0 1 0"],
            "general": ["orthogonalprojection": ["width": 200, "height": 100]], "objects": [object],
        ]
        let sceneJSON = try XCTUnwrap(String(data: JSONSerialization.data(withJSONObject: scene), encoding: .utf8))
        let document = try ParityCameraFixture.document(json: sceneJSON)
        let data = try JSONSerialization.data(withJSONObject: ["paths": records])
        let assets = WPEParityProgramAssets(sources: [.lookup(FileManager.default.temporaryDirectory) {
            $0 == "camera.json" ? data : nil
        }])
        let header = try XCTUnwrap(document.paritySeeds.objects.first)
        return try (XCTUnwrap(WPEParityCameraQueue(header: header, assets: assets, randomInteger: random)), document)
    }
}
