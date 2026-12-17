import Foundation
@testable import LiveWallpaperProWPE
import Testing

@Suite("WPEMdlParser MDLV0026 mesh groups and MDLA0007 state machines")
struct WPEMdlParserStateMachineTests {
    @Test("MDLV0026 reads the model flags and mesh groups after the meshes")
    func meshGroupsFollowTheMeshes() throws {
        let model = try WPEMdlParser.parse(data: mdl(groups: true))
        #expect(model.modelFlags == 0)
        #expect(model.meshGroups == [WPEPuppetMeshGroup(selection: 0xFFFF, meshSets: [[0]]),
                                     WPEPuppetMeshGroup(selection: 1, meshSets: [[0], [0]])])
        #expect(model.meshes.count == 1)
    }

    @Test("Mesh flag 0x10 without vertex format 0x2000000 is rejected")
    func meshFlagMustMatchTheSecondPosition() {
        #expect(throws: WPEMdlParserError.invalidHeader) {
            try WPEMdlParser.parse(data: mdl(groups: true, meshFlags: 0x10))
        }
    }

    @Test("MDLA0007 reads flags, extension blocks, state machines, parameters and blend animations")
    func stateMachineTablesFollowTheAnimations() throws {
        let model = try WPEMdlParser.parse(data: mdl(groups: true, modelFlags: 1, animations: true))
        #expect(model.animations.map(\.flags) == [0x802, 0x4])
        #expect(model.animations.map(\.keyframeCount) == [2, 1])
        #expect(model.animations[0].channels[0].keyframes.count == 2)
        #expect(model.animations[1].channels[0].keyframes.count == 1)
        #expect(model.animations[0].tail?.blocks == [WPEPuppetAnimationBlock(type: 2, argument: 1,
                                                                             data: Data(Self.segmentTable))])
        #expect(model.animations[0].tail?.motionBone == 0)
        #expect(model.animations[0].tail?.syncEvents == [WPEPuppetAnimationEvent(time: 0.5, payload: "step")])
        #expect(model.animations[0].tail?.events == [
            WPEPuppetAnimationEvent(time: 0.25, payload: #"{"name":"hit"}"#), WPEPuppetAnimationEvent(time: 0.75, payload: "plain"),
            WPEPuppetAnimationEvent(time: 0.2, payload: #"{"type":2,"name":"other"}"#),
        ])
        let machine = try #require(model.stateMachines.first)
        #expect(machine.name == "walk")
        #expect(machine.initialTarget == 0)
        #expect(machine.targets.map(\.name) == ["idle", "run"])
        #expect(machine.targets.map(\.state) == [0, 1])
        #expect(machine.states.map(\.motion) == [0, 0])
        #expect(machine.states[1].playsBlendAnimation)
        #expect(machine.states[0].loops == 1 ... 2)
        #expect(machine.states[0].transitions == 0 ..< 1)
        #expect(machine.states[0].enterEvents == ["in"])
        #expect(machine.states[0].exitEvents == ["out"])
        #expect(machine.transitions == [
            WPEPuppetStateMachine.Transition(id: 7, target: 1, destination: 1, blend: 0.25, weight: 1, flags: 0x1002,
                                             exitTime: 0.5, exitPoint: 0, eventName: ""),
            WPEPuppetStateMachine.Transition(id: 8, target: -1, destination: 0, blend: 0, weight: 2),
        ])
        #expect(model.blendParameters == [WPEPuppetBlendParameter(id: 3, name: "speed", defaultValue: 1,
                                                                  minimum: 0, maximum: 4)])
        let blend = try #require(model.blendAnimations.first)
        #expect(blend.parameterX == 0)
        #expect(blend.parameterY == nil)
        #expect(blend.samples.map(\.animation) == [0, 1])
        #expect(blend.samples.map(\.position) == [SIMD2(0, 0), SIMD2(0.5, 0)])
    }

    @Test("Animation flags 0xC together are rejected")
    func exclusiveKeyframeFlags() throws {
        let model = try WPEMdlParser.parse(data: mdl(groups: true, animations: true, secondFlags: 0xC))
        #expect(model.animations.isEmpty)
        #expect(model.stateMachines.isEmpty)
    }

    private func mdl(groups: Bool, meshFlags: UInt32 = 0, modelFlags: UInt32 = 0, animations: Bool = false,
                     secondFlags: UInt32 = 0x4) -> Data {
        var data = Data("MDLV0026".utf8)
        data.append(0)
        data.le([0, 1, 1] as [UInt32])
        data.cString("materials/a.json")
        data.le([meshFlags] as [UInt32])
        data.le([0, 0, 0, 1, 1, 0] as [Float])
        data.le([0x1, 3 * 12] as [UInt32])
        data.le([0, 0, 0, 1, 0, 0, 0, 1, 0] as [Float])
        data.le([6] as [UInt32])
        data.le([0, 1, 2] as [UInt16])
        data.append(contentsOf: [0, 0])
        data.le([0] as [UInt32])
        if groups {
            data.le([modelFlags, 2] as [UInt32])
            data.le([0xFFFF] as [UInt16])
            data.le([1, 1, 0] as [UInt32])
            data.le([1] as [UInt16])
            data.le([2, 1, 0, 1, 0] as [UInt32])
        }
        guard animations else { return data }
        data.append(contentsOf: Array("MDLS0001".utf8) + [0])
        let skeletonEnd = data.count
        data.le([0, 1] as [UInt32])
        data.cString("b")
        data.le([0, UInt32.max, 64] as [UInt32])
        data.le([1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1] as [Float])
        data.cString("")
        withUnsafeBytes(of: UInt32(data.count).littleEndian) { data.replaceSubrange(skeletonEnd ..< skeletonEnd + 4, with: $0) }
        data.append(contentsOf: Array("MDLA0007".utf8) + [0])
        let endOffset = data.count
        data.le([0, 2] as [UInt32])
        clip(&data, id: 1, flags: 0x800, length: 1, keyframes: 2, blocks: [(2, 1, Self.segmentTable)], events: [
            (0.5, #"{"type":1,"name":"step"}"#), (0.25, #"{"name":"hit"}"#), (0.75, "plain"),
            (0.1, #"{"type":1,"name":""}"#), (0.2, #"{"type":2,"name":"other"}"#),
        ])
        clip(&data, id: 2, flags: secondFlags, length: 1, keyframes: 1, blocks: [])

        data.le([1] as [UInt32])
        data.le([5] as [UInt64])
        data.cString("walk")
        data.le([0, 2, 2] as [UInt32])
        data.le([2] as [UInt16])
        for (id, name, state) in [(10, "idle", 0), (11, "run", 1)] as [(UInt64, String, UInt32)] {
            data.le([id] as [UInt64])
            data.cString(name)
            data.le([state] as [UInt32])
        }
        for (id, name, flags, first) in [(20, "Idle", 0, 0), (21, "Run", 2, 1)] as [(UInt64, String, UInt32, UInt16)] {
            data.le([id] as [UInt64])
            data.cString(name)
            data.le([0] as [UInt32])
            data.le([1] as [Float])
            data.le([1, 2, flags] as [UInt32])
            data.le([first, 1, first * 2] as [UInt16])
            data.append(contentsOf: [1, 1])
        }
        data.le([7] as [UInt64])
        data.le([1, 1] as [UInt32])
        data.le([0.25, 1] as [Float])
        data.le([0x1002] as [UInt32])
        data.le([0.5, 0] as [Float])
        data.cString("")
        data.le([8] as [UInt64])
        data.le([UInt32.max, 0] as [UInt32])
        data.le([0, 2] as [Float])
        data.le([0] as [UInt32])
        data.le([0, 0] as [Float])
        data.cString("")
        for name in ["in", "out", "go", "stop"] {
            data.cString(name)
        }

        data.le([1] as [UInt32])
        data.le([3] as [UInt64])
        data.cString("speed")
        data.le([1, 0, 4] as [Float])

        data.le([1] as [UInt32])
        data.le([4] as [UInt64])
        data.cString("move")
        data.le([0, 0, UInt32.max, 2, 0, 0, 0] as [UInt32])
        data.le([0] as [UInt32])
        data.le([0, 0] as [Float])
        data.le([1] as [UInt32])
        data.le([2, 0] as [Float])
        withUnsafeBytes(of: UInt32(data.count).littleEndian) { data.replaceSubrange(endOffset ..< endOffset + 4, with: $0) }
        return data
    }

    private static let segmentTable: [UInt8] = [1, 0, 0, 0, 0, 0, 0xFF, 0xFF, 0, 0]

    private func clip(_ data: inout Data, id: UInt64, flags: UInt32, length: Int32, keyframes: Int,
                      blocks: [(UInt32, UInt32, [UInt8])], events: [(Float, String)] = []) {
        data.le([id] as [UInt64])
        data.cString("clip\(id)")
        data.cString("loop")
        data.le([4] as [Float])
        data.le([length] as [Int32])
        data.le([flags, 1, 0, UInt32(keyframes * 36)] as [UInt32])
        for _ in 0 ..< keyframes {
            data.le([0, 0, 0, 0, 0, 0, 1, 1, 1] as [Float])
        }
        data.le([0] as [UInt32])
        data.append(contentsOf: [0, 0])
        data.le([0, 0, 0, 0, 0, 0] as [Float])
        data.append(0)
        if flags & 0x1F800 != 0 {
            data.le([0] as [UInt32])
        }
        data.le([UInt32(events.count)] as [UInt32])
        for (time, text) in events {
            data.le([time] as [Float])
            data.cString(text)
        }
        data.le([UInt32(blocks.count)] as [UInt32])
        for (type, argument, bytes) in blocks {
            data.le([type, argument, UInt32(bytes.count)] as [UInt32])
            data.append(contentsOf: bytes)
        }
    }
}

private extension Data {
    mutating func le(_ values: [some FixedWidthInteger]) {
        for value in values {
            Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
        }
    }

    mutating func le(_ values: [Float]) {
        le(values.map(\.bitPattern))
    }

    mutating func cString(_ string: String) {
        append(contentsOf: Array(string.utf8) + [0])
    }
}
