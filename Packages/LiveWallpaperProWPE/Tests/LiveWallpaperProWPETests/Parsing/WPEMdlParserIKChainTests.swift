import Foundation
@testable import LiveWallpaperProWPE
import simd
import Testing

@Suite("WPEMdlParser MDLS IK chains")
struct WPEMdlParserIKChainTests {
    @Test("An MDLS0004 IK block yields targets, lengths, rest directions and chains with constrained targets kept")
    func parsesChainTable() throws {
        let model = try WPEMdlParser.parse(data: Self.model(jointCount: 3))

        #expect(model.bones.count == 3)
        #expect(model.ik.targets.map(\.name) == ["goal", "pole"])
        #expect(model.ik.targets.map(\.boneIndex) == [2, 2])
        #expect(model.ik.targets.map(\.kind) == [0, 1])
        #expect(model.ik.targets[0].matrix.columns.3 == SIMD4(12, 9, 0, 1))
        #expect(model.ik.lengths == [0, 10, 10])
        #expect(model.ik.restDirections == [[1: SIMD3(1, 0, 0)], [2: SIMD3(1, 0, 0)], [:]])
        let chain = try #require(model.ik.chains.first)
        #expect(model.ik.chains.count == 1)
        #expect(chain.boneIndex == 0)
        #expect(chain.targets == [0])
        #expect(chain.segments.map(\.boneIndex) == [0])
        let link = try #require(chain.segments.first?.links.first)
        #expect(link.boneIndex == 2)
        #expect(link.flags == 1)
        #expect(link.reach == 20)
        #expect(link.minimum == 0.5)
        #expect(link.bones == [0, 1, 2])
    }

    @Test("Alternate target matrices after the alternate bone matrices are kept per target")
    func keepsAlternateTargetMatrices() throws {
        let model = try WPEMdlParser.parse(data: Self.model(jointCount: 3, worldBinds: true))

        #expect(model.ik.targets.map { $0.restMatrix?.columns.3 } == [SIMD4(3, 4, 0, 1), SIMD4(0, -7, 0, 1)])
        #expect(model.ik.targets[0].matrix.columns.3 == SIMD4(12, 9, 0, 1))
        #expect(model.ik.chains.count == 1)
        #expect(try WPEMdlParser.parse(data: Self.model(jointCount: 3)).ik.targets.allSatisfy { $0.restMatrix == nil })
    }

    @Test("A link with fewer than two joints rejects the skeleton like the native loader")
    func singleJointLinkRejectsSkeleton() throws {
        let model = try WPEMdlParser.parse(data: Self.model(jointCount: 1))

        #expect(model.meshes.count == 1)
        #expect(model.bones.isEmpty)
        #expect(model.ik.chains.isEmpty)
    }

    @Test("MDLA0006 and MDLA0002 clips read one track per IK target and one weight track per constraint before the tail",
          arguments: [6, 2])
    func clipsReadTargetAndConstraintTracks(mdlaVersion: Int) throws {
        let model = try WPEMdlParser.parse(data: Self.model(jointCount: 3, mdlaVersion: mdlaVersion))

        #expect(model.animations.count == 1)
        #expect(model.animations.first?.tail?.events.map(\.payload) == ["after"])
    }

    @Test("Target tracks keep their flags and keys, constraint tracks their weights, and constraints their records")
    func keepsTargetTracksAndConstraints() throws {
        let model = try WPEMdlParser.parse(data: Self.model(jointCount: 3, mdlaVersion: 6))

        let constraint = WPEPuppetIK.Constraint(boneIndex: 2, weightIndex: 0, sourceBone: 1, flags: 2, parameter: 7,
                                                value: 0.25)
        #expect(model.ik.constraints == [constraint])
        let tail = try #require(model.animations.first?.tail)
        #expect(tail.targetChannels.map(\.flags) == [1, 0])
        #expect(tail.targetChannels.map(\.boneIndex) == [0, 1])
        #expect(tail.targetChannels[0].keyframes.map(\.translation) == [SIMD3(12, 9, 0), SIMD3(4, 5, 6)])
        #expect(tail.targetChannels[1].keyframes.map(\.scale) == [SIMD3(1, 1, 1), SIMD3(1, 1, 1)])
        #expect(tail.constraintCurves.map(\.values) == [[0, 0.75]])
        #expect(tail.constraintCurves.map(\.reserved) == [0])
    }

    private static func model(jointCount: UInt16, worldBinds: Bool = false, mdlaVersion: Int? = nil) -> Data {
        var data = Data()
        data.append(contentsOf: Array("MDLV0023".utf8))
        data.appendLE(UInt32(0x8000_0900))
        data.append(UInt8(1))
        data.appendLE(UInt32(1))
        data.appendLE(UInt32(1))
        data.appendCString("materials/test.json")
        data.appendLE(UInt32(0))
        for value in [Float(-10), -20, 0, 10, 20, 0] { data.appendLE(value) }
        data.appendLE(UInt32(0x180000F))
        let vertexData = Data.puppetVertices([
            (SIMD3<Float>(-10, -20, 0), SIMD2<Float>(0, 1)),
            (SIMD3<Float>(10, -20, 0), SIMD2<Float>(1, 1)),
            (SIMD3<Float>(0, 20, 0), SIMD2<Float>(0.5, 0)),
        ])
        data.appendLE(UInt32(vertexData.count))
        data.append(vertexData)
        data.appendLE(UInt32(3 * MemoryLayout<UInt16>.size))
        for index in [UInt16(0), 1, 2] { data.appendLE(index) }
        data.append(UInt8(0))
        data.append(UInt8(1))
        data.appendLE(UInt32(16))
        data.appendLE(UInt32(7))
        data.appendLE(UInt32(0))
        data.appendLE(UInt32(0))
        data.appendLE(UInt32(3))

        let start = data.count
        var section = Data()
        section.append(contentsOf: Array("MDLS0004".utf8))
        section.append(UInt8(0))
        let endField = section.count
        section.appendLE(UInt32(0))
        section.appendLE(UInt16(3))
        section.appendLE(UInt16(0))
        for (index, name) in ["root", "upper", "lower"].enumerated() {
            section.appendCString(name)
            section.appendLE(UInt32(index == 0 ? 0 : 2))
            section.appendLE(index == 0 ? UInt32.max : UInt32(index - 1))
            section.appendLE(UInt32(16 * MemoryLayout<Float>.size))
            section.appendMatrix(translation: index == 0 ? .zero : SIMD3(10, 0, 0))
            section.appendCString("")
        }
        section.appendLE(UInt16(2))
        for (name, kind) in [("goal", UInt32(0)), ("pole", 1)] {
            section.appendCString(name)
            section.appendLE(UInt32(2))
            section.appendLE(kind)
            section.appendMatrix(translation: kind == 0 ? SIMD3(12, 9, 0) : SIMD3(0, -5, 0))
        }
        section.append(UInt8(worldBinds ? 1 : 0))
        if worldBinds {
            for bone in 0 ..< 3 { section.appendMatrix(translation: SIMD3(Float(bone * 10), 0, 0)) }
            section.appendMatrix(translation: SIMD3(3, 4, 0))
            section.appendMatrix(translation: SIMD3(0, -7, 0))
        }
        section.appendLE(UInt32(1))
        section.appendLE(UInt32(2))
        section.appendLE(UInt32(0))
        section.appendLE(UInt32(1))
        section.appendLE(UInt32(2))
        section.appendLE(UInt32(7))
        section.appendLE(Float(0.25))
        section.appendLE(UInt16(3))
        for length in [Float(0), 10, 10] { section.appendLE(length) }
        for bone in 0 ..< 3 {
            section.appendLE(UInt16(bone < 2 ? 1 : 0))
            if bone < 2 {
                section.appendLE(UInt32(bone + 1))
                for value in [Float(1), 0, 0] { section.appendLE(value) }
            }
        }
        section.appendLE(UInt16(1))
        section.appendLE(UInt32(0))
        section.appendLE(UInt32(2))
        section.appendLE(UInt32(0))
        section.appendLE(UInt32(1))
        section.appendLE(UInt16(1))
        section.appendLE(UInt32(0))
        section.appendLE(UInt16(1))
        section.appendLE(UInt32(2))
        section.appendLE(UInt32(1))
        section.appendLE(Float(20))
        section.appendLE(Float(0.5))
        section.appendLE(jointCount)
        for joint in 0 ..< UInt32(jointCount) { section.appendLE(joint) }
        section.append(contentsOf: [0, 0, 0])

        var end = UInt32(start + section.count).littleEndian
        Swift.withUnsafeBytes(of: &end) {
            section.replaceSubrange(endField ..< endField + MemoryLayout<UInt32>.size, with: $0)
        }
        data.append(section)
        guard let mdlaVersion else { return data }
        func key(_ translation: SIMD3<Float>) -> [Float] {
            [translation.x, translation.y, translation.z, 0, 0, 0, 1, 1, 1]
        }
        data.append(contentsOf: Array("MDLA000\(mdlaVersion)".utf8))
        data.append(UInt8(0))
        let animationEndField = data.count
        data.appendLE(UInt32(0))
        data.appendLE(UInt32(1))
        data.appendLE(UInt32(1))
        data.appendLE(UInt32(0))
        data.appendCString("wave")
        data.appendCString("loop")
        data.appendLE(Float(30))
        data.appendLE(UInt32(1))
        data.appendLE(UInt32(0))
        data.appendLE(UInt32(3))
        for bone in 0 ..< 3 {
            data.appendLE(UInt32(0))
            data.appendLE(UInt32(72))
            for value in key(.zero) + key(SIMD3(Float(bone), 0, 0)) { data.appendLE(value) }
        }
        for (flags, end) in [(UInt32(1), SIMD3<Float>(4, 5, 6)), (0, SIMD3(0, -5, 0))] {
            data.appendLE(flags)
            data.appendLE(UInt32(72))
            for value in key(SIMD3(12, 9, 0)) + key(end) { data.appendLE(value) }
        }
        data.appendLE(UInt32(0))
        data.appendLE(UInt32(8))
        for value in [Float(0), 0.75] { data.appendLE(value) }
        if mdlaVersion >= 3 {
            data.appendLE(UInt32(0))
            data.append(UInt8(0))
        }
        if mdlaVersion >= 4 {
            data.append(UInt8(0))
        }
        if mdlaVersion >= 5 {
            for _ in 0 ..< 6 { data.appendLE(Float(0)) }
        }
        if mdlaVersion >= 6 {
            data.append(UInt8(0))
        }
        data.appendLE(UInt32(1))
        data.appendLE(Float(0))
        data.appendCString("after")
        var sectionEnd = UInt32(data.count).littleEndian
        Swift.withUnsafeBytes(of: &sectionEnd) {
            data.replaceSubrange(animationEndField ..< animationEndField + MemoryLayout<UInt32>.size, with: $0)
        }
        return data
    }
}

private extension Data {
    mutating func appendLE(_ value: UInt16) {
        var littleEndian = value.littleEndian
        Swift.withUnsafeBytes(of: &littleEndian) { append(contentsOf: $0) }
    }

    mutating func appendLE(_ value: UInt32) {
        var littleEndian = value.littleEndian
        Swift.withUnsafeBytes(of: &littleEndian) { append(contentsOf: $0) }
    }

    mutating func appendLE(_ value: Float) {
        appendLE(value.bitPattern)
    }

    mutating func appendCString(_ string: String) {
        append(contentsOf: Array(string.utf8))
        append(UInt8(0))
    }

    static func puppetVertices(_ vertices: [(position: SIMD3<Float>, uv: SIMD2<Float>)]) -> Data {
        var data = Data()
        for vertex in vertices {
            let body: [Float] = [0, 0, 1, 1, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0]
            for value in [vertex.position.x, vertex.position.y, vertex.position.z] + body + [vertex.uv.x, vertex.uv.y] {
                data.appendLE(value)
            }
        }
        return data
    }

    mutating func appendMatrix(translation: SIMD3<Float>) {
        for value in [Float(1), 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, translation.x, translation.y, translation.z, 1] {
            appendLE(value)
        }
    }
}
