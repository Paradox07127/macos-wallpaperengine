import Foundation
@testable import LiveWallpaperProWPE
import simd
import XCTest

final class ParityPuppetAnimatorTests: XCTestCase {
    private func floats(_ matrix: simd_float4x4) -> [Float] {
        [matrix.columns.0, matrix.columns.1, matrix.columns.2, matrix.columns.3].flatMap { [$0.x, $0.y, $0.z, $0.w] }
    }

    private func translation(_ value: SIMD3<Float>) -> simd_float4x4 {
        var matrix = matrix_identity_float4x4
        matrix.columns.3 = SIMD4(value, 1)
        return matrix
    }

    private func key(_ frame: Int, _ translation: SIMD3<Float>, rotationZ: Float = 0) -> WPEPuppetAnimKey {
        WPEPuppetAnimKey(frame: frame, translation: translation, euler: SIMD3(0, 0, rotationZ), scale: SIMD3(1, 1, 1))
    }

    private func animation(id: Int, mode: String = "loop", fps: Float = 4,
                           channels: [[WPEPuppetAnimKey]]) -> WPEPuppetAnimation {
        WPEPuppetAnimation(id: id, name: "a\(id)", mode: mode, fps: fps, frameCount: channels[0].count - 1,
                           channels: channels.enumerated().map { WPEPuppetAnimChannel(boneIndex: $0, keyframes: $1) })
    }

    /// Root bound at (1, 0, 0), child at (0, 2, 0) under it.
    private func chain(_ animations: [WPEPuppetAnimation]) -> WPEPuppetModel {
        WPEPuppetModel(version: 23, meshes: [], bones: [
            WPEPuppetBone(index: 0, parentIndex: nil, rawMatrix: floats(translation(SIMD3(1, 0, 0)))),
            WPEPuppetBone(index: 1, parentIndex: 0, rawMatrix: floats(translation(SIMD3(0, 2, 0)))),
        ], animations: animations)
    }

    private func layer(_ animation: Int, id: Int = 1, rate: Double = 1, blend: Double = 1,
                       additive: Bool = false) -> WPESceneAnimationLayer {
        WPESceneAnimationLayer(id: id, rate: rate, visible: true, blend: blend, animation: animation, additive: additive)
    }

    private func rotationZ(_ angle: Float) -> simd_quatf {
        simd_quatf(angle: angle, axis: SIMD3(0, 0, 1))
    }

    private func assertEqual(_ lhs: simd_float4x4, _ rhs: simd_float4x4, accuracy: Float = 1e-5,
                             file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(simd_almost_equal_elements(lhs, rhs, accuracy), "\(lhs) != \(rhs)", file: file, line: line)
    }

    private func rotatingChild(mode: String = "loop", frames: Int = 1) -> WPEPuppetModel {
        let root = (0 ... frames).map { key($0, SIMD3(1, 0, 0)) }
        let child = (0 ... frames).map { key($0, SIMD3(0, 2, 0), rotationZ: Float($0) * .pi / 2) }
        return chain([animation(id: 7, mode: mode, channels: [root, child])])
    }

    func testBindPoseKeysGiveIdentityRows() {
        let animator = WPEParityPuppetAnimator(model: rotatingChild(), layers: [layer(7)])
        XCTAssertEqual(animator.bones.count, 6)
        for bone in 0 ..< 2 {
            for row in 0 ..< 3 {
                let expected = SIMD4<Float>((0 ..< 4).map { $0 == row ? 1 : 0 })
                XCTAssertLessThan(simd_length(animator.bones[bone * 3 + row] - expected), 1e-5, "bone \(bone) row \(row)")
            }
        }
    }

    func testDisabledLayerKeepsIdentityCursorAndHotRateBlend() {
        let disabled = WPESceneAnimationLayer(id: 42, rate: 1, visible: false, blend: 1, animation: 7)
        var animator = WPEParityPuppetAnimator(model: rotatingChild(frames: 2), layers: [layer(999), disabled])
        XCTAssertEqual(animator.layers.count, 1)
        XCTAssertEqual(animator.layers[0].id, 42)
        XCTAssertEqual(animator.layers[0].sceneIndex, 1)
        XCTAssertFalse(animator.layers[0].enabled)
        animator.advance(dt: 0.25)
        XCTAssertEqual(animator.layers[0].time, 0)
        assertEqual(animator.palette[1], matrix_identity_float4x4)
        XCTAssertFalse(animator.updateLayer(at: 0, enabled: true), "missing animations do not shift authored indices")
        XCTAssertTrue(animator.updateLayer(at: 1, enabled: true, rate: 2))
        animator.advance(dt: 0.0625)
        XCTAssertEqual(animator.layers[0].time, 0.125)
        XCTAssertTrue(animator.updateLayer(at: 1, enabled: false))
        animator.advance(dt: 0.25)
        XCTAssertEqual(animator.layers[0].time, 0.125, "disabled playback holds its cursor")
        XCTAssertTrue(animator.updateLayer(at: 1, enabled: true, rate: 0, blend: 0.5))
        animator.advance(dt: 0.1)
        XCTAssertEqual(animator.layers[0].time, 0.125)
        XCTAssertEqual(animator.layers[0].weight, 0.5)
        let blended = simd_normalize(rotationZ(0) * 0.5 + rotationZ(.pi / 4) * 0.5)
        let expected = translation(SIMD3(1, 2, 0)) * simd_float4x4(blended) * translation(SIMD3(-1, -2, 0))
        assertEqual(animator.palette[1], expected)
    }

    func testAuthoredLayerDefaultsReachTheBonePalette() throws {
        // Native 14026c680 initializes rate=1, blendtime=0.5; 1401730d0 only parses keys present in JSON.
        let document = try ParityCameraFixture.document(json: """
        {"camera":{"eye":"0 0 10","center":"0 0 0","up":"0 1 0"},
         "general":{"orthogonalprojection":{"width":16,"height":16}},
         "objects":[{"id":1,"image":"models/puppet.json","animationlayers":[
          {"id":42,"animation":7,"name":" idle ","blendin":true}]}]}
        """)
        let authored = try XCTUnwrap(document.imageObjects.first).animationLayers
        var animator = WPEParityPuppetAnimator(model: rotatingChild(frames: 2), layers: authored)
        animator.advance(dt: 0.125)
        XCTAssertEqual(animator.layers[0].name, " idle ", "names are not trimmed")
        XCTAssertEqual(animator.layers[0].frame, 0.5, accuracy: 1e-6)
        XCTAssertEqual(animator.layers[0].weight, 0.5, accuracy: 1e-6)
        // At half a frame the sample rotates 45 degrees; blend-in weight halves that to 22.5 degrees.
        let expected = translation(SIMD3(1, 2, 0)) * simd_float4x4(rotationZ(.pi / 8))
            * translation(SIMD3(-1, -2, 0))
        assertEqual(animator.palette[1], expected)
    }

    func testHostPlaybackControlsPreservePauseSeekAndNativeEndedQualification() {
        var animator = WPEParityPuppetAnimator(model: rotatingChild(mode: "single", frames: 2), layers: [layer(7)])
        animator.advance(dt: 0.125)
        let held = animator.palette
        XCTAssertTrue(animator.controlLayer(at: 0, action: .pause))
        XCTAssertFalse(animator.layers[0].isPlaying)
        animator.advance(dt: 0.5)
        XCTAssertEqual(animator.layers[0].frame, 0.5)
        assertEqual(animator.palette[1], held[1])
        XCTAssertTrue(animator.controlLayer(at: 0, action: .setFrame(1.5)))
        XCTAssertEqual(animator.layers[0].frame, 1.5)
        assertEqual(animator.palette[1], held[1]) // Host writes wait for object evaluation.
        animator.advance(dt: 0)
        XCTAssertEqual(animator.layers[0].frame, 1.5)
        XCTAssertTrue(animator.endedLayers.isEmpty)
        XCTAssertTrue(animator.controlLayer(at: 0, action: .play))
        animator.advance(dt: 0.25)
        XCTAssertEqual(animator.layers[0].frame, 2)
        XCTAssertFalse(animator.layers[0].isPlaying)
        XCTAssertEqual(animator.endedLayers, [0])
        animator.advance(dt: 0.25)
        XCTAssertTrue(animator.endedLayers.isEmpty, "a finished single only notifies once")
        XCTAssertTrue(animator.controlLayer(at: 0, action: .play))
        XCTAssertEqual(animator.layers[0].frame, 0, "play restarts a finished single")
        XCTAssertTrue(animator.layers[0].isPlaying)
        XCTAssertTrue(animator.controlLayer(at: 0, action: .setFrame(1.5)))
        animator.advance(dt: 0.25)
        XCTAssertTrue(animator.layers[0].finished)
        XCTAssertTrue(animator.endedLayers.isEmpty, "setFrame suppresses one completion check")
        XCTAssertTrue(animator.controlLayer(at: 0, action: .stop))
        XCTAssertFalse(animator.layers[0].finished)
        XCTAssertTrue(animator.layers[0].paused)
        XCTAssertEqual(animator.layers[0].frame, 0)
        animator.advance(dt: 0)
        assertEqual(animator.palette[1], matrix_identity_float4x4)
        XCTAssertFalse(animator.controlLayer(at: 99, action: .play))
    }

    func testHostLayerFieldsDeferEvaluationAndKeepPlaybackIndependentOfVisibility() {
        var animator = WPEParityPuppetAnimator(model: rotatingChild(frames: 2), layers: [layer(7)])
        XCTAssertTrue(animator.updateLayer(at: 0, enabled: false, name: "hidden", additive: true,
                                           blendIn: true, blendOut: true, blendTime: 0.25))
        XCTAssertTrue(animator.layers[0].isPlaying, "native isPlaying ignores the visible descriptor")
        animator.advance(dt: 0.25)
        XCTAssertEqual(animator.layers[0].time, 0)
        XCTAssertTrue(animator.updateLayer(at: 0, enabled: true, rate: 0, blend: 0.5,
                                           additive: false, blendIn: false, blendOut: false))
        XCTAssertTrue(animator.controlLayer(at: 0, action: .setFrame(1)))
        animator.advance(dt: 0)
        XCTAssertEqual(animator.layers[0].name, "hidden")
        XCTAssertEqual(animator.layers[0].weight, 0.5)
        let expected = translation(SIMD3(1, 2, 0)) * simd_float4x4(rotationZ(.pi / 4))
            * translation(SIMD3(-1, -2, 0))
        assertEqual(animator.palette[1], expected)
    }

    func testChildPaletteFollowsNlerpBetweenKeys() {
        var animator = WPEParityPuppetAnimator(model: rotatingChild(), layers: [layer(7)])
        animator.advance(dt: 0.0625)
        // t = 0.25 of identity → 90° about Z, nlerp (not slerp) with the parent's (1, 2, 0) pivot.
        let rotation = simd_normalize(rotationZ(0) * 0.75 + rotationZ(.pi / 2) * 0.25)
        let expected = translation(SIMD3(1, 2, 0)) * simd_float4x4(rotation) * translation(SIMD3(-1, -2, 0))
        assertEqual(animator.palette[1], expected)
        assertEqual(animator.palette[0], matrix_identity_float4x4)
        let slerp = translation(SIMD3(1, 2, 0)) * simd_float4x4(rotationZ(.pi / 8)) * translation(SIMD3(-1, -2, 0))
        XCTAssertFalse(simd_almost_equal_elements(animator.palette[1], slerp, 1e-4))
    }

    func testLoopWrapsTime() {
        var animator = WPEParityPuppetAnimator(model: rotatingChild(frames: 2), layers: [layer(7)])
        animator.advance(dt: 0.625)
        XCTAssertEqual(animator.layers[0].time, 0.125, accuracy: 1e-6)
        XCTAssertFalse(animator.layers[0].reversing)
    }

    func testMirrorReversesAtTheEnd() {
        var animator = WPEParityPuppetAnimator(model: rotatingChild(mode: "mirror", frames: 2), layers: [layer(7)])
        animator.advance(dt: 0.625)
        XCTAssertEqual(animator.layers[0].time, 0.375, accuracy: 1e-6)
        XCTAssertTrue(animator.layers[0].reversing)
        animator.advance(dt: 0.125)
        XCTAssertEqual(animator.layers[0].time, 0.25, accuracy: 1e-6)
        animator.advance(dt: 0.375)
        XCTAssertEqual(animator.layers[0].time, 0.125, accuracy: 1e-6)
        XCTAssertFalse(animator.layers[0].reversing)
    }

    func testSingleClampsAtTheLastFrame() {
        var animator = WPEParityPuppetAnimator(model: rotatingChild(mode: "single", frames: 2), layers: [layer(7)])
        animator.advance(dt: 0.625)
        XCTAssertEqual(animator.layers[0].time, 0.5)
        XCTAssertTrue(animator.layers[0].finished)
        animator.advance(dt: 0.25)
        XCTAssertEqual(animator.layers[0].time, 0.5)
        let frame = WPEParityPuppetAnimator.frame(time: 0.5, frameDuration: 0.25, frameCount: 2, flags: 0)
        XCTAssertEqual([frame.a, frame.b], [1, 2])
        XCTAssertEqual(frame.t, 1)
    }

    func testFrameIndicesFollowWPE() {
        let mid = WPEParityPuppetAnimator.frame(time: 0.3125, frameDuration: 0.25, frameCount: 4, flags: 0)
        XCTAssertEqual([mid.a, mid.b], [1, 2])
        XCTAssertEqual(mid.t, 0.25, accuracy: 1e-6)
        let start = WPEParityPuppetAnimator.frame(time: 0, frameDuration: 0.25, frameCount: 4, flags: 0)
        XCTAssertEqual([start.a, start.b], [0, 1])
        let wrapped = WPEParityPuppetAnimator.frame(time: 3.5, frameDuration: 1, frameCount: 4, flags: 4)
        XCTAssertEqual([wrapped.a, wrapped.b], [3, 0])
        let held = WPEParityPuppetAnimator.frame(time: 3.5, frameDuration: 1, frameCount: 4, flags: 8)
        XCTAssertEqual([held.a, held.b], [3, 3])
    }

    func testFramePositionClampsToTheClipBeforeSelectingKeys() {
        let cases: [(time: Float, duration: Float, indices: [Int], t: Float)] = [
            (33.25, 1, [3, 4], 1), (-0.75, 1, [0, 1], 0), (2, 1, [2, 3], 0), (4, 1, [3, 4], 1),
            (Float(bitPattern: 0x4F00_0000), 1, [3, 4], 1), (Float(bitPattern: 0xCF00_0000), 1, [0, 1], 0),
            (.greatestFiniteMagnitude, 1, [3, 4], 1), (-.greatestFiniteMagnitude, 1, [0, 1], 0),
            (100, .leastNormalMagnitude, [3, 4], 1),
            (.nan, 1, [3, 4], 1), (.infinity, 1, [3, 4], 1), (-.infinity, 1, [0, 1], 0),
        ]
        for value in cases {
            let frame = WPEParityPuppetAnimator.frame(time: value.time, frameDuration: value.duration, frameCount: 4,
                                                      flags: 0)
            XCTAssertEqual([frame.a, frame.b], value.indices, "time=\(value.time), duration=\(value.duration)")
            XCTAssertEqual(frame.t, value.t, "time=\(value.time), duration=\(value.duration)")
        }

        var animator = WPEParityPuppetAnimator(model: rotatingChild(frames: 2), layers: [layer(7)])
        XCTAssertTrue(animator.controlLayer(at: 0, action: .pause))
        let last = translation(SIMD3(1, 2, 0)) * simd_float4x4(rotationZ(.pi)) * translation(SIMD3(-1, -2, 0))
        for frame: Float in [.nan, .infinity, Float(bitPattern: 0x4F00_0000)] {
            XCTAssertTrue(animator.controlLayer(at: 0, action: .setFrame(frame)))
            animator.advance(dt: 0)
            assertEqual(animator.palette[1], last)
        }
        XCTAssertTrue(animator.controlLayer(at: 0, action: .setFrame(-.infinity)))
        animator.advance(dt: 0)
        assertEqual(animator.palette[1], matrix_identity_float4x4)
    }

    func testRateScalesAdvance() {
        var animator = WPEParityPuppetAnimator(model: rotatingChild(frames: 2), layers: [layer(7, rate: 2)])
        animator.advance(dt: 0.0625)
        XCTAssertEqual(animator.layers[0].time, 0.125, accuracy: 1e-6)
    }

    func testSecondLayerAtHalfBlendMixesFiftyFifty() {
        let rootKeys = (0 ... 1).map { key($0, SIMD3(1, 0, 0)) }
        let first = animation(id: 1, channels: [rootKeys, (0 ... 1).map { key($0, SIMD3(4, 0, 0)) }])
        let second = animation(id: 2, channels: [rootKeys, (0 ... 1).map { key($0, SIMD3(0, 4, 0), rotationZ: .pi / 2) }])
        let animator = WPEParityPuppetAnimator(model: chain([first, second]),
                                               layers: [layer(1), layer(2, id: 2, blend: 0.5)])
        let rotation = simd_normalize(rotationZ(0) * 0.5 + rotationZ(.pi / 2) * 0.5)
        let world = translation(SIMD3(1, 0, 0)) * translation(SIMD3(2, 2, 0)) * simd_float4x4(rotation)
        let bind = translation(SIMD3(1, 2, 0))
        assertEqual(animator.palette[1], world * bind.inverse)
    }

    func testBlendInRampsOverHalfTheDurationAtMost() {
        let model = rotatingChild(frames: 2)
        let scene = WPESceneAnimationLayer(id: 1, rate: 1, visible: true, blend: 1, animation: 7,
                                           blendIn: true, blendTime: 1)
        var animator = WPEParityPuppetAnimator(model: model, layers: [scene])
        animator.advance(dt: 0.125)
        XCTAssertEqual(animator.layers[0].weight, 0.5, accuracy: 1e-6)
        animator.advance(dt: 0.125)
        XCTAssertEqual(animator.layers[0].weight, 1)
        XCTAssertFalse(animator.layers[0].blendIn)
    }

    func testRowsPackMathRowsWithTranslationInW() {
        let palette = simd_float4x4(rows: [
            SIMD4(1, 2, 3, 4), SIMD4(5, 6, 7, 8), SIMD4(9, 10, 11, 12), SIMD4(0, 0, 0, 1),
        ])
        let rows = WPEParityPuppetAnimator.packedRows([palette])
        XCTAssertEqual(rows, [SIMD4(1, 2, 3, 4), SIMD4(5, 6, 7, 8), SIMD4(9, 10, 11, 12)])
        let columnMajor = [palette.columns.0, palette.columns.1, palette.columns.2]
        XCTAssertNotEqual(rows, columnMajor)
    }

    func testBonesPackIntoFloat4x3ArrayAtFortyEightByteStride() throws {
        var animator = WPEParityPuppetAnimator(model: rotatingChild(), layers: [layer(7)])
        animator.advance(dt: 0.0625)
        let variable = WPEStageReflection.CBuffer.Variable(
            name: "g_Bones", offset: 0, size: 96, baseType: .float, class: .matrix_columns,
            rows: 4, columns: 3, elements: 2, used: true
        )
        let layout = try WPECBufferLayout(.init(name: "g_bufAnimation", register: 2, space: 0, size: 96,
                                                variables: [variable]))
        var packer = WPECBufferPacker(layout: layout)
        try packer.write(XCTUnwrap(animator.values["g_Bones"]), to: "g_Bones")
        let words = stride(from: 0, to: 96, by: 4).map { offset in
            (0 ..< 4).reduce(UInt32(0)) { $0 | UInt32(packer.bytes[offset + $1]) << ($1 * 8) }
        }
        XCTAssertEqual(words, animator.bones.flatMap { [$0.x, $0.y, $0.z, $0.w] }.map(\.bitPattern))
    }

    /// FUN_1401a8c10: case-insensitive "mirror" sets bit0, "single" bit1, anything else loops.
    func testModeStringsCompareWithoutCaseOrTrimming() {
        XCTAssertEqual(WPEParityPuppetAnimator.Mode("Mirror"), .mirror)
        XCTAssertEqual(WPEParityPuppetAnimator.Mode("SINGLE"), .single)
        XCTAssertEqual(WPEParityPuppetAnimator.Mode(" single"), .loop)
        XCTAssertEqual(WPEParityPuppetAnimator.Mode(""), .loop)
    }

    /// FUN_1401f9820 over a base layer, against the decompiled formula written out per component.
    func testAdditiveLayerMatchesTheDecompiledFormula() {
        typealias Q = SIMD4<Float> // (w, x, y, z)
        func euler(_ e: SIMD3<Float>) -> Q { // 140261880.c:2212-2234
            let (cx, cy, cz) = (cos(e.x * 0.5), cos(e.y * 0.5), cos(e.z * 0.5))
            let (sx, sy, sz) = (sin(e.x * 0.5), sin(e.y * 0.5), sin(e.z * 0.5))
            return Q(sx * sy * sz + cx * cy * cz, sx * cy * cz - cx * sy * sz,
                     sx * cy * sz + cx * sy * cz, cx * cy * sz - sx * sy * cz)
        }
        func mul(_ a: Q, _ b: Q) -> Q {
            Q(a.x * b.x - a.y * b.y - a.z * b.z - a.w * b.w, a.x * b.y + a.y * b.x + a.z * b.w - a.w * b.z,
              a.x * b.z - a.y * b.w + a.z * b.x + a.w * b.y, a.x * b.w + a.y * b.z - a.z * b.y + a.w * b.x)
        }
        func matrix(_ t: SIMD3<Float>, _ q: Q, _ s: SIMD3<Float>) -> simd_float4x4 {
            var m = simd_float4x4(simd_quatf(ix: q.y, iy: q.z, iz: q.w, r: q.x))
            m.columns.0 *= s.x
            m.columns.1 *= s.y
            m.columns.2 *= s.z
            m.columns.3 = SIMD4(t, 1)
            return m
        }
        let restT = SIMD3<Float>(1, 0, 0), restQ = euler(SIMD3(0, 0, 0.4)), restS = SIMD3<Float>(2, 2, 2)
        let rest = matrix(restT, restQ, restS)
        let base = [(SIMD3<Float>(0, 0, 0), SIMD3<Float>(0.2, 0, 0), SIMD3<Float>(1, 1, 1)),
                    (SIMD3<Float>(0, 4, 0), SIMD3<Float>(0.2, 0.3, 0.6), SIMD3<Float>(1, 2, 1))]
        let added = [(SIMD3<Float>(1, 0, 0), SIMD3<Float>(0, 0, 0.4), SIMD3<Float>(2, 2, 2)),
                     (SIMD3<Float>(1, 2, 0), SIMD3<Float>(0.5, 0, 1.2), SIMD3<Float>(3, 2, 2))]
        func keys(_ list: [(SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)]) -> [WPEPuppetAnimKey] {
            list.enumerated().map { WPEPuppetAnimKey(frame: $0, translation: $1.0, euler: $1.1, scale: $1.2) }
        }
        let model = WPEPuppetModel(version: 23, meshes: [], bones: [
            WPEPuppetBone(index: 0, parentIndex: nil, rawMatrix: floats(rest)),
        ], animations: [
            WPEPuppetAnimation(id: 1, name: "base", mode: "loop", fps: 4, frameCount: 1,
                               channels: [WPEPuppetAnimChannel(boneIndex: 0, keyframes: keys(base))]),
            WPEPuppetAnimation(id: 2, name: "add", mode: "single", fps: 4, frameCount: 1,
                               channels: [WPEPuppetAnimChannel(boneIndex: 0, keyframes: keys(added))]),
        ])
        var animator = WPEParityPuppetAnimator(model: model, layers: [
            layer(1), layer(2, id: 2, blend: 0.5, additive: true),
        ])
        func sample(_ list: [(SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)], _ t: Float)
            -> (SIMD3<Float>, Q, SIMD3<Float>) {
            let qa = euler(list[0].1), qb = euler(list[1].1)
            let tb = simd_dot(qa, qb) < 0 ? -t : t
            return (list[0].0 * (1 - t) + list[1].0 * t, simd_normalize(qa * (1 - t) + qb * tb),
                    list[0].2 * (1 - t) + list[1].2 * t)
        }
        for dt in [0.05, 0.05, 0.1] {
            animator.advance(dt: dt)
            let t = animator.layers.map { $0.time.truncatingRemainder(dividingBy: 0.25) / 0.25 }
            let w = animator.layers[1].weight
            XCTAssertEqual(w, 0.5)
            let (bt, bq, bs) = sample(base, t[0])
            let (at, aq, as_) = sample(added, t[1])
            let delta = mul(Q(restQ.x, -restQ.y, -restQ.z, -restQ.w), aq)
            let signed = delta.x.sign == .minus ? -w : w
            let ramp = simd_normalize(Q(signed * delta.x + (1 - w), signed * delta.y, signed * delta.z,
                                        signed * delta.w))
            let local = matrix(bt + (at - restT) * w, mul(bq, ramp), bs + (as_ - restS) * w)
            assertEqual(animator.palette[0], local * rest.inverse, accuracy: 1e-4)
            assertEqual(animator.boneWorld[0], local, accuracy: 1e-4)
        }
    }

    /// 1401fdf90.c:583-593, 1050-1052 and 1401fbae0.c:356-464: extras are the rest pose, the bind stays raw.
    private func sheetBone(_ animations: [WPEPuppetAnimation]) -> WPEPuppetModel {
        WPEPuppetModel(version: 23, meshes: [], bones: [
            WPEPuppetBone(index: 0, parentIndex: nil, rawMatrix: floats(translation(SIMD3(100, 0, 0))),
                          restMatrix: floats(translation(SIMD3(0, 50, 0)))),
        ], animations: animations)
    }

    func testExtrasRestIsTheAdditiveReferenceWhileTheBindStaysRaw() {
        let assembled = animation(id: 1, channels: [(0 ... 1).map { key($0, SIMD3(0, 50, 0)) }])
        let animator = WPEParityPuppetAnimator(model: sheetBone([assembled]), layers: [
            layer(1, additive: true), layer(1, id: 2, additive: true),
        ])
        assertEqual(animator.boneWorld[0], translation(SIMD3(0, 50, 0)))
        assertEqual(animator.palette[0], translation(SIMD3(-100, 50, 0)))
    }

    func testExtrasRestPosesABoneWithoutLayers() {
        let animator = WPEParityPuppetAnimator(model: sheetBone([]), layers: [])
        assertEqual(animator.boneWorld[0], translation(SIMD3(0, 50, 0)))
        assertEqual(animator.palette[0], translation(SIMD3(-100, 50, 0)))
    }

    func testDirectModelRestsAtItsRawBoneMatrices() {
        let animator = WPEParityPuppetAnimator(model: sheetBone([]), layers: [], directModel: true)
        assertEqual(animator.boneWorld[0], translation(SIMD3(100, 0, 0)))
        assertEqual(animator.palette[0], matrix_identity_float4x4)
    }

    func testRestPoseSplitsAReflectedMatrixIntoPositiveScalesAndTheNativeQuaternion() {
        var reflected = simd_float4x4(diagonal: SIMD4(-1, 1, 1, 1))
        reflected.columns.3 = SIMD4(3, 4, 5, 1)
        let pose = WPEParityPuppetAnimator.pose(of: reflected)
        XCTAssertEqual(pose.translation, SIMD3(3, 4, 5))
        XCTAssertEqual(pose.scale, SIMD3(1, 1, 1))
        XCTAssertEqual(pose.rotation.real, Float(2).squareRoot() * 0.5)
        XCTAssertEqual(pose.rotation.imag, .zero)
    }

    func testBoneWorldComposesAlongParents() {
        var animator = WPEParityPuppetAnimator(model: rotatingChild(), layers: [layer(7)])
        animator.advance(dt: 0.1)
        assertEqual(animator.boneWorld[0], translation(SIMD3(1, 0, 0)))
        // nlerp at t = 0.4 between 0 and a quarter turn.
        let root = Float(0.5).squareRoot()
        let half = SIMD2<Float>(0.6 + 0.4 * root, 0.4 * root)
        let child = translation(SIMD3(0, 2, 0)) * simd_float4x4(rotationZ(2 * atan2(half.y, half.x)))
        XCTAssertEqual(animator.boneWorld.count, 2)
        assertEqual(animator.boneWorld[1], animator.boneWorld[0] * child)
        assertEqual(animator.palette[1], animator.boneWorld[1] * translation(SIMD3(1, 2, 0)).inverse)
    }

    /// Workshop 3647999330's single morph target over one vertex.
    private func morphMesh(flags: UInt32 = 0x1000) -> WPEPuppetMesh {
        let target = WPEPuppetMorph.Target(name: "Shape 1706", positions: [-28174, 16728, 0], normals: nil,
                                           alpha: flags & 0x1000 != 0 ? [32767] : nil)
        return WPEPuppetMesh(materialPath: "", vertices: [], indices: [], parts: [], flags: flags,
                             morph: WPEPuppetMorph(scale: 10.269853, vertexCount: 1, targets: [target]))
    }

    private func morphAnimator(track: [Float], blend: Double, additive: Bool) -> WPEParityPuppetAnimator {
        let tail = WPEPuppetAnimationTail(mdlaVersion: 6, sourceRange: 0 ..< 0, blendCurves: nil, scalarCurves: nil,
                                          unknownSegments: [],
                                          morphTracks: [[WPEPuppetMorphTrack(targetIndex: 0, values: track)]])
        let clip = WPEPuppetAnimation(id: 749, name: "LogoShake", mode: "loop", fps: 4, frameCount: 1, channels: [],
                                      tail: tail)
        let model = WPEPuppetModel(version: 23, meshes: [morphMesh()], animations: [clip])
        var animator = WPEParityPuppetAnimator(model: model, layers: [layer(749, blend: blend, additive: additive)])
        animator.advance(dt: 0.125)
        return animator
    }

    private func lanes(_ value: WPECBufferValue?) -> [[Float]] {
        guard case let .array(groups)? = value else { return [] }
        return groups.map { group in
            switch group {
            case let .vector(lanes): lanes
            case let .uintVector(lanes): lanes.map { Float($0) }
            default: []
            }
        }
    }

    private let zeroLanes: [[Float]] = [[0, 0, 0, 0], [0, 0, 0, 0], [0, 0, 0, 0], [0, 0, 0, 0]]

    func testAdditiveMorphTrackFillsTheMorphUniforms() {
        let values = morphAnimator(track: [0, 1], blend: 1, additive: true).values
        guard case let .array(offsets)? = values["g_MorphOffsets"], case .uintVector = offsets.first else {
            return XCTFail("g_MorphOffsets must be uint4 groups")
        }
        guard case .uint(1)? = values["g_MorphTargetCount"], case .float(10.269853)? = values["g_MorphPositionScale"] else {
            return XCTFail("count \(String(describing: values["g_MorphTargetCount"])), scale \(String(describing: values["g_MorphPositionScale"]))")
        }
        XCTAssertEqual(lanes(values["g_MorphOffsets"]), zeroLanes)
        XCTAssertEqual(lanes(values["g_MorphWeights"]), [[0.5, 0, 0, 0], [0, 0, 0, 0], [0, 0, 0, 0], [0, 0, 0, 0]])
    }

    func testBlendedMorphTrackLerpsByTheLayerWeight() {
        let values = morphAnimator(track: [0, 1], blend: 0.5, additive: false).values
        XCTAssertEqual(lanes(values["g_MorphWeights"]).first, [0.25, 0, 0, 0])
    }

    func testZeroMorphTrackSetsNoTarget() {
        let values = morphAnimator(track: [0, 0], blend: 1, additive: false).values
        guard case .uint(0)? = values["g_MorphTargetCount"] else {
            return XCTFail("g_MorphTargetCount \(String(describing: values["g_MorphTargetCount"]))")
        }
        XCTAssertEqual(lanes(values["g_MorphWeights"]), zeroLanes)
    }

    func testMorphTargetSelectionKeepsTheSixteenLargestSignedWeights() {
        var weights = [Float](repeating: 0, count: 20)
        weights[0] = -0.75
        weights[1] = .ulpOfOne / 2
        weights[2] = 0.25
        weights[3] = 0.5
        weights[4] = 0.25
        XCTAssertEqual(WPEParityPuppetAnimator.morphTargets(weights).map(\.target), [3, 2, 4, 0])
        XCTAssertEqual(WPEParityPuppetAnimator.morphTargets(weights).map(\.weight), [0.5, 0.25, 0.25, -0.75])
        let many = (0 ..< 20).map { Float($0 + 1) / 32 }
        let picked = WPEParityPuppetAnimator.morphTargets(many)
        XCTAssertEqual(picked.map(\.target), Array((4 ..< 20).reversed()))
        let tied = WPEParityPuppetAnimator.morphTargets([Float](repeating: 1, count: 18))
        XCTAssertEqual(tied.map(\.target), Array(0 ..< 16))
    }

    func testMorphBufferLaysOutTargetsAfterTheRestEntry() throws {
        let buffer = try XCTUnwrap(WPEParityPuppetAnimator.morphBuffer(morphMesh()))
        XCTAssertEqual(buffer, [0, 0, 0, 32767, -28174, 16728, 0, 32767])
        XCTAssertEqual(WPEParityPuppetAnimator.morphBuffer(morphMesh(flags: 0)), [0, 0, 0, 32767, 0, 0, 0, 0])
    }

    private func modelMorphMesh(vertices: Int, flags: UInt32 = 0, scale: Float = 1,
                                targets: [WPEPuppetMorph.Target], morphVertices: Int) -> WPEPuppetMesh {
        let layout = WPEPuppetVertexLayout(format: 1)
        return WPEPuppetMesh(materialPath: "", vertices: [], indices: [], parts: [], flags: flags,
                             vertexStream: WPEPuppetVertexStream(data: Data(count: vertices * layout.stride), layout: layout),
                             morph: WPEPuppetMorph(scale: scale, vertexCount: morphVertices, targets: targets))
    }

    private func morphModel(tracks: [[WPEPuppetMorphTrack]]) -> WPEPuppetModel {
        let target = { (name: String) in
            WPEPuppetMorph.Target(name: name, positions: [1, 2, 3, 4, 5, 6, 7, 8, 9], normals: nil, alpha: nil)
        }
        let tail = WPEPuppetAnimationTail(mdlaVersion: 4, sourceRange: 0 ..< 0, blendCurves: nil, scalarCurves: nil,
                                          unknownSegments: [], morphTracks: tracks)
        let clip = WPEPuppetAnimation(id: 3, name: "morph", mode: "loop", fps: 4, frameCount: 1, channels: [], tail: tail)
        return WPEPuppetModel(version: 23, meshes: [
            modelMorphMesh(vertices: 3, flags: 0x2000, scale: 2, targets: [target("a"), target("b")], morphVertices: 3),
            modelMorphMesh(vertices: 5, scale: 7, targets: [target("c")], morphVertices: 3),
        ], animations: [clip])
    }

    func testDirectModelMorphReadsEachMeshsOwnTrackAndClampsABlendedLayer() {
        let model = morphModel(tracks: [[WPEPuppetMorphTrack(targetIndex: 1, values: [0, 6])],
                                        [WPEPuppetMorphTrack(targetIndex: 0, values: [0, 0.5])]])
        var blended = WPEParityPuppetAnimator(model: model, layers: [layer(3, blend: 0.5)], directModel: true)
        blended.advance(dt: 0.125)
        let first = blended.values(mesh: 0)
        XCTAssertEqual(lanes(first["g_MorphOffsets"]).first, [3, 0, 0, 0])
        XCTAssertEqual(lanes(first["g_MorphWeights"]).first, [1, 0, 0, 0])
        XCTAssertNil(first["g_MorphBoneTransform"])
        let second = blended.values(mesh: 1)
        XCTAssertEqual(lanes(second["g_MorphOffsets"]).first, [0, 0, 0, 0])
        XCTAssertEqual(lanes(second["g_MorphWeights"]).first, [0.125, 0, 0, 0])
        guard case .float(7)? = second["g_MorphPositionScale"] else {
            return XCTFail("mesh 1 scale \(String(describing: second["g_MorphPositionScale"]))")
        }
        var full = WPEParityPuppetAnimator(model: model, layers: [layer(3)], directModel: true)
        full.advance(dt: 0.125)
        XCTAssertEqual(lanes(full.values(mesh: 0)["g_MorphWeights"]).first, [3, 0, 0, 0])
        var puppet = WPEParityPuppetAnimator(model: model, layers: [layer(3, blend: 0.5)])
        puppet.advance(dt: 0.125)
        XCTAssertEqual(lanes(puppet.values["g_MorphWeights"]).first, [1.5, 0, 0, 0])
    }

    func testModelMorphBufferStridesTargetsByTheMeshVertexCount() throws {
        let targets = [
            WPEPuppetMorph.Target(name: "a", positions: [1, 2, 3, 4, 5, 6, 7, 8, 9], normals: nil, alpha: nil),
            WPEPuppetMorph.Target(name: "b", positions: [-1, -2, -3, -4, -5, -6], normals: nil, alpha: nil),
        ]
        let plainMesh = modelMorphMesh(vertices: 3, targets: targets, morphVertices: 2)
        let plain = try XCTUnwrap(WPEParityPuppetAnimator.modelMorphBuffer(plainMesh))
        XCTAssertEqual(plain, [1, 2, 3, 0, 4, 5, 6, 0, 0, 0, 0, 0,
                               -1, -2, -3, 0, -4, -5, -6, 0, 0, 0, 0, 0])
        let normal = [WPEPuppetMorph.Target(name: "n", positions: [1, 2, 3], normals: [4, 5, 6], alpha: nil)]
        let normalMesh = modelMorphMesh(vertices: 2, flags: 0x400, targets: normal, morphVertices: 1)
        let withNormals = try XCTUnwrap(WPEParityPuppetAnimator.modelMorphBuffer(normalMesh))
        XCTAssertEqual(withNormals, [1, 2, 3, 4, 5, 6, 0, 0, 0, 0, 0, 0])
    }

    func testFinishedSingleSamplesItsEndpointKey() {
        var animator = WPEParityPuppetAnimator(model: rotatingChild(mode: "single", frames: 2), layers: [layer(7)])
        animator.advance(dt: 0.625)
        let endpoint = translation(SIMD3(1, 2, 0)) * simd_float4x4(rotationZ(.pi)) * translation(SIMD3(-1, -2, 0))
        assertEqual(animator.palette[1], endpoint)
    }

    func testLastIntervalWrapsToTheFirstKeyOnlyForWrappingClips() {
        func clip(flags: UInt32) -> WPEPuppetAnimation {
            let root = [key(0, SIMD3(1, 0, 0)), key(1, SIMD3(1, 0, 0))]
            let child = [key(0, SIMD3(0, 2, 0)), key(1, SIMD3(0, 2, 0), rotationZ: .pi / 2)]
            return WPEPuppetAnimation(id: 7, name: "edge", mode: "loop", fps: 4, frameCount: 2,
                                      channels: [WPEPuppetAnimChannel(boneIndex: 0, keyframes: root),
                                                 WPEPuppetAnimChannel(boneIndex: 1, keyframes: child)], flags: flags)
        }
        func palette(flags: UInt32) -> simd_float4x4 {
            var animator = WPEParityPuppetAnimator(model: chain([clip(flags: flags)]), layers: [layer(7)])
            animator.advance(dt: 0.375)
            return animator.palette[1]
        }
        let pivot = (translation(SIMD3(1, 2, 0)), translation(SIMD3(-1, -2, 0)))
        assertEqual(palette(flags: 4), pivot.0 * simd_float4x4(rotationZ(.pi / 4)) * pivot.1)
        assertEqual(palette(flags: 8), pivot.0 * simd_float4x4(rotationZ(.pi / 2)) * pivot.1)
    }

    func testDisabledBoneChannelLeavesItsBoneAtRest() {
        let root = (0 ... 1).map { key($0, SIMD3(1, 0, 0)) }
        let placeholder = (0 ... 1).map { key($0, SIMD3(5, 5, 5), rotationZ: 1) }
        let clip = WPEPuppetAnimation(id: 7, name: "masked", mode: "loop", fps: 4, frameCount: 1,
                                      channels: [WPEPuppetAnimChannel(boneIndex: 0, keyframes: root),
                                                 WPEPuppetAnimChannel(boneIndex: 1, keyframes: placeholder, flags: 1)])
        for direct in [false, true] {
            var animator = WPEParityPuppetAnimator(model: chain([clip]), layers: [layer(7)], directModel: direct)
            animator.advance(dt: 0.125)
            assertEqual(animator.palette[1], matrix_identity_float4x4)
        }
    }

    func testTracksShorterThanTheClipAreNotSampledPastTheirEnd() {
        let short = [key(0, SIMD3(1, 0, 0))]
        let tail = WPEPuppetAnimationTail(
            mdlaVersion: 6, sourceRange: 0 ..< 0, blendCurves: nil, scalarCurves: nil, unknownSegments: [],
            morphTracks: [[WPEPuppetMorphTrack(targetIndex: 0, values: [1])]],
            targetChannels: [WPEPuppetAnimChannel(boneIndex: 0, keyframes: short)],
            constraintCurves: [WPEPuppetAnimationCurve(reserved: 0, values: [1], sourceRange: 0 ..< 0)]
        )
        let clip = WPEPuppetAnimation(id: 7, name: "short", mode: "loop", fps: 4, frameCount: 2,
                                      channels: [WPEPuppetAnimChannel(boneIndex: 0, keyframes: short)], tail: tail)
        let ik = WPEPuppetIK(
            targets: [WPEPuppetIK.Target(name: "goal", boneIndex: 1, kind: 0, matrix: matrix_identity_float4x4)],
            constraints: [WPEPuppetIK.Constraint(boneIndex: 1, weightIndex: 0, sourceBone: 0, flags: 0, parameter: 0,
                                                 value: 0)]
        )
        let target = WPEPuppetMorph.Target(name: "t", positions: [1, 2, 3], normals: nil, alpha: nil)
        let model = WPEPuppetModel(version: 26, meshes: [modelMorphMesh(vertices: 1, targets: [target], morphVertices: 1)],
                                   bones: chain([]).bones, animations: [clip], ik: ik)
        for direct in [false, true] {
            var animator = WPEParityPuppetAnimator(model: model, layers: [layer(7)], directModel: direct)
            animator.advance(dt: 0.3)
            assertEqual(animator.palette[0], matrix_identity_float4x4)
            assertEqual(animator.palette[1], matrix_identity_float4x4)
            XCTAssertEqual(lanes(animator.values(mesh: 0)["g_MorphWeights"]).first, [0, 0, 0, 0])
        }
    }

    func testModelMorphBufferRejectsMoreTargetsThanTheNativeLoaderAccepts() {
        let target = WPEPuppetMorph.Target(name: "t", positions: [1, 2, 3], normals: nil, alpha: nil)
        let accepted = modelMorphMesh(vertices: 1, targets: Array(repeating: target, count: 256), morphVertices: 1)
        XCTAssertEqual(WPEParityPuppetAnimator.modelMorphBuffer(accepted)?.count, 256 * 4)
        let rejected = modelMorphMesh(vertices: 1, targets: Array(repeating: target, count: 257), morphVertices: 1)
        XCTAssertNil(WPEParityPuppetAnimator.modelMorphBuffer(rejected))
        let oversized = modelMorphMesh(vertices: 699_051, flags: 0x400, targets: Array(repeating: target, count: 256),
                                       morphVertices: 1)
        XCTAssertNil(WPEParityPuppetAnimator.modelMorphBuffer(oversized))
        let animator = WPEParityPuppetAnimator(model: WPEPuppetModel(version: 23, meshes: [rejected]), layers: [],
                                               directModel: true)
        XCTAssertNil(animator.values(mesh: 0)["g_MorphTargetCount"])
    }

    func testModelMorphBufferPacksOnlyTheDeclaredLanesAndRejectsShortSources() {
        let stray = [WPEPuppetMorph.Target(name: "p", positions: [1, 2, 3], normals: [4, 5, 6], alpha: nil)]
        XCTAssertEqual(WPEParityPuppetAnimator.modelMorphBuffer(modelMorphMesh(vertices: 1, targets: stray,
                                                                               morphVertices: 1)), [1, 2, 3, 0])
        let short = [WPEPuppetMorph.Target(name: "s", positions: [1, 2, 3, 4, 5, 6], normals: [4], alpha: nil)]
        XCTAssertNil(WPEParityPuppetAnimator.modelMorphBuffer(modelMorphMesh(vertices: 2, flags: 0x400, targets: short,
                                                                             morphVertices: 2)))
        XCTAssertNil(WPEParityPuppetAnimator.modelMorphBuffer(modelMorphMesh(vertices: 3, targets: short,
                                                                             morphVertices: 3)))
    }

    func testDirectModelMorphAppliesRepeatedTargetTracksInOrder() {
        let model = morphModel(tracks: [[WPEPuppetMorphTrack(targetIndex: 1, values: [0.2, 0.2]),
                                         WPEPuppetMorphTrack(targetIndex: 1, values: [0.8, 0.8])], []])
        var full = WPEParityPuppetAnimator(model: model, layers: [layer(3)], directModel: true)
        full.advance(dt: 0)
        XCTAssertEqual(lanes(full.values(mesh: 0)["g_MorphWeights"]).first, [0.8, 0, 0, 0])
        var half = WPEParityPuppetAnimator(model: model, layers: [layer(3, blend: 0.5)], directModel: true)
        half.advance(dt: 0)
        XCTAssertEqual(lanes(half.values(mesh: 0)["g_MorphWeights"]).first?[0] ?? 0, 0.45, accuracy: 1e-6)
    }

    func testBlendedDirectModelMorphMergesEachMotionsTracksInRecordOrder() {
        func clip(_ id: Int, _ tracks: [WPEPuppetMorphTrack]) -> WPEPuppetAnimation {
            WPEPuppetAnimation(id: id, name: "m\(id)", mode: "loop", fps: 4, frameCount: 1, channels: [],
                               tail: WPEPuppetAnimationTail(mdlaVersion: 4, sourceRange: 0 ..< 0, blendCurves: nil,
                                                            scalarCurves: nil, unknownSegments: [], morphTracks: [tracks]))
        }
        let target = WPEPuppetMorph.Target(name: "t", positions: [1, 2, 3], normals: nil, alpha: nil)
        let blend = WPEPuppetBlendAnimation(id: 9, name: "mix", parameterX: 0, parameterY: nil, samples: [
            .init(animation: 0, position: SIMD2(0, 0)), .init(animation: 1, position: SIMD2(1, 0)),
        ], referenceSample: 0)
        let model = WPEPuppetModel(
            version: 23, meshes: [modelMorphMesh(vertices: 1, targets: [target, target], morphVertices: 1)],
            animations: [clip(3, [WPEPuppetMorphTrack(targetIndex: 1, values: [0.2, 0.2])]),
                         clip(4, [WPEPuppetMorphTrack(targetIndex: 1, values: [0.6, 0.6]),
                                  WPEPuppetMorphTrack(targetIndex: 1, values: [1, 1])])],
            blendParameters: [WPEPuppetBlendParameter(id: 3, name: "mix", defaultValue: 0.5, minimum: 0, maximum: 1)],
            blendAnimations: [blend]
        )
        let animator = WPEParityPuppetAnimator(model: model, layers: [
            WPESceneAnimationLayer(id: 1, rate: 1, visible: true, blend: 1, animation: -1, blendAnimation: 9),
        ], directModel: true)
        XCTAssertEqual(lanes(animator.values(mesh: 0)["g_MorphWeights"]).first?[0] ?? 0, 0.7, accuracy: 1e-6)
    }
}
