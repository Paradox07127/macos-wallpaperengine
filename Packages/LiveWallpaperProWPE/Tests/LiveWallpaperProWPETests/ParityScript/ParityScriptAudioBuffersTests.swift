import Foundation
import LiveWallpaperCore
@testable import LiveWallpaperProWPE
import XCTest

final class ParityScriptAudioBuffersTests: XCTestCase {
    private static let script = "const b16=engine.registerAudioBuffers(engine.AUDIO_RESOLUTION_16), "
        + "b32=engine.registerAudioBuffers(engine.AUDIO_RESOLUTION_32), "
        + "b64=engine.registerAudioBuffers(engine.AUDIO_RESOLUTION_64); export function update(v){ return "
        + "[b64.average[0], b32.average[0], b16.average[0], b16.left[0], b16.right[0]].join(','); }"

    func testAverageMaxPoolsTheChannelMean() throws {
        var bins = [Float](repeating: 0, count: 128)
        (bins[0], bins[65]) = (1, 1)
        let (engine, value) = try run(bins)
        XCTAssertEqual(value, .string("0.5,0.5,0.5,1,1"))
        XCTAssertEqual(engine.audioBuffer(resolution: 16)?[32], 0.5)
    }

    func testSixteenPoolsTheThirtyTwoAverage() throws {
        var bins = [Float](repeating: 0, count: 128)
        (bins[0], bins[66]) = (1, 1)
        let (engine, _) = try run(bins)
        let half = try XCTUnwrap(engine.audioBuffer(resolution: 32))
        XCTAssertEqual(half[64], 0.5)
        XCTAssertEqual(half[65], 0.5)
        XCTAssertEqual(engine.audioBuffer(resolution: 16)?[32], 0.5)
    }

    func testMonoKeepsAverageEqualToLeft() throws {
        let levels: [Float] = [0, 0.25, 0.5, 1]
        let channel = (0 ..< 64).map { levels[($0 * 7 + $0 / 3) % 4] }
        let (engine, _) = try run(channel + channel)
        for resolution in [16, 32, 64] {
            let buffer = try XCTUnwrap(engine.audioBuffer(resolution: resolution))
            XCTAssertEqual(Array(buffer[2 * resolution ..< 3 * resolution]), Array(buffer[0 ..< resolution]),
                           "resolution \(resolution)")
        }
    }

    func testFramesWithoutASubscriberLeaveTheBuffersUnwritten() throws {
        let (engine, _) = try run([Float](repeating: 1, count: 128), script: "export function update(v){ return v; }")
        XCTAssertTrue(engine.audioResolutions.isEmpty)
        let buffer = try XCTUnwrap(engine.audioBuffer(resolution: 64))
        XCTAssertEqual(Array(buffer), [Float](repeating: 0, count: 192))
    }

    func testARegistrationDuringUpdateReadsTheCurrentFrame() throws {
        let script = "let b = null; export function update(v){ if (!b) b = engine.registerAudioBuffers(16); "
            + "return [b.left[0], b.right[0]].join(','); }"
        let (engine, value) = try run([Float](repeating: 0.25, count: 64) + [Float](repeating: 0.75, count: 64), script: script)
        XCTAssertEqual(engine.audioResolutions, [16])
        XCTAssertEqual(value, .string("0.25,0.75"))
    }

    private func run(_ bins: [Float], script: String = ParityScriptAudioBuffersTests.script) throws
        -> (WPEParityScriptEngine, WPEParitySceneState.ScriptValue?) {
        let json: [String: Any] = [
            "camera": ["eye": "0 0 0", "center": "0 0 -1", "up": "0 1 0"],
            "general": ["orthogonalprojection": ["width": 64, "height": 64]],
            "objects": [["id": 1, "text": ["value": "seed", "script": script]]],
        ]
        let document = try WPESceneDocumentParser.parse(data: JSONSerialization.data(withJSONObject: json),
                                                        userValues: [:])
        var state = WPEParitySceneState(document: document, hdr: false)
        let assets = try ParityScriptTestScene.fixedAssets()
        let engine = try WPEParityScriptEngine(document: document, state: state, configuration: .init(
            assets: assets, canvasSize: SIMD2(64, 64), screenResolution: SIMD2(64, 64)
        ))
        try engine.start(state: &state)
        engine.updateAudio(bins)
        engine.tick(dt: 0.1, state: &state)
        XCTAssertEqual(engine.exceptionCount, 0, engine.exceptions.joined(separator: "\n"))
        return (engine, state.scriptField("text", of: "1"))
    }
}
