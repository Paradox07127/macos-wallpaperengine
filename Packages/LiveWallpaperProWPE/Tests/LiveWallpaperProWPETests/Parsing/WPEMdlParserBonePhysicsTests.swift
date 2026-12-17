import Foundation
@testable import LiveWallpaperProWPE
import Testing

@Suite("WPEMdlParser bone simulation JSON")
struct WPEMdlParserBonePhysicsTests {
    @Test("Every physics key lands in its field, follow factors clamp and the three-axis locks need all keys")
    func physicsKeysParse() throws {
        let json = """
        {"r":true,"t":true,"se":true,"ge":true,"gd":"0 -1 0.5","m":2,"tf":3,"rs":4,"ts":5,"rf":6,"ri":25,"ti":150,
         "tp":"10  2","tm":7,"la":true,"lamin":"-0.1 -0.2 -0.3","lamax":"0.1 0.2 0.3","lt":true,"ltmax":45,
         "rax":true,"ray":false,"raz":false,"tax":false,"tay":false}
        """
        let physics = try #require(WPEPuppetBonePhysics(json: json, mdlvVersion: 26))
        #expect(physics.flags == 0x1000 | 0x2000 | 1 | 4 | 8 | 0x10 | 0x200000 | 0x400000)
        #expect(physics.simulates)
        #expect(physics.gravityDirection == SIMD3(0, -1, 0.5))
        #expect(physics.mass == 2)
        #expect(physics.translationFriction == 3)
        #expect(physics.rotationSpring == 4)
        #expect(physics.translationSpring == 5)
        #expect(physics.rotationFriction == 6)
        #expect(physics.rotationLag == 0.75)
        #expect(physics.translationLag == 0)
        #expect(physics.tip == SIMD3(10, 2, 0))
        #expect(physics.translationLimit == 7)
        #expect(physics.angleMin == SIMD3(-0.1, -0.2, -0.3))
        #expect(physics.angleMax == SIMD3(0.1, 0.2, 0.3))
        #expect(physics.coneLimit == 45)
    }

    @Test("Absent keys keep the record defaults and non-boolean flags do not count")
    func defaultsAndTypes() throws {
        let physics = try #require(WPEPuppetBonePhysics(json: #"{"r":true,"re":true,"ge":1,"ri":"50"}"#, mdlvVersion: 26))
        #expect(physics.flags == 0x1000 | 2)
        #expect(physics.rotationLag == 1)
        #expect(physics.translationLag == 1)
        #expect(physics.mass == 1000)
    }

    @Test("Without both a motion kind and a spring kind the bone has no simulation record")
    func gateDropsIncompleteBones() {
        #expect(WPEPuppetBonePhysics(json: #"{"r":true,"t":true}"#, mdlvVersion: 26) == nil)
        #expect(WPEPuppetBonePhysics(json: #"{"se":true,"re":true}"#, mdlvVersion: 26) == nil)
        #expect(WPEPuppetBonePhysics(json: "", mdlvVersion: 26) == nil)
        #expect(WPEPuppetBonePhysics(json: "[1]", mdlvVersion: 26) == nil)
    }

    @Test("An IK bone squares its friction into 0...1 and reads depth, range and its flag keys")
    func ikKeysParse() throws {
        let json = #"{"ik":true,"ge":true,"m":3,"tf":50,"ikd":4,"ikg":true,"ikr":true,"ikrd":0.5,"ikse":true,"ikfe":true,"#
            + #""rs":9,"ikrminl":1}"#
        let ik = try #require(WPEPuppetBonePhysics(json: json, mdlvVersion: 26))
        #expect(ik.flags == 0x4000 | 4 | 0x20 | 0x40 | 0x80 | 0x100)
        #expect(!ik.simulates)
        #expect(ik.mass == 3)
        #expect(ik.translationFriction == 0.25)
        #expect(ik.ikDepth == 4)
        #expect(ik.ikRangeDistance == 1)
        #expect(ik.rotationSpring == 0)
        #expect(ik.ikRotationMinimum == 0)
        let shallow = try #require(WPEPuppetBonePhysics(json: #"{"ik":true,"tf":300,"ikd":1,"ikrd":7}"#, mdlvVersion: 26))
        #expect(shallow.translationFriction == 1)
        #expect(shallow.ikDepth == 1)
        #expect(shallow.ikRangeDistance == 50)
        let defaults = try #require(WPEPuppetBonePhysics(json: #"{"ik":true}"#, mdlvVersion: 26))
        #expect(defaults.ikDepth == 2)
        let huge = try #require(WPEPuppetBonePhysics(json: #"{"ik":true,"ikd":1e30}"#, mdlvVersion: 26))
        #expect(huge.ikDepth == 966_823_146)
        let wide = try #require(WPEPuppetBonePhysics(json: #"{"ik":true,"ikd":4294967299}"#, mdlvVersion: 26))
        #expect(wide.ikDepth == 3)
        #expect(defaults.translationFriction == 0)
    }

    @Test("A constraint-only IK bone reads its rotation limits; a simulated bone ignores the IK keys")
    func ikConstraintAndPhysicsPrecedence() throws {
        let constraint = try #require(WPEPuppetBonePhysics(json: #"{"ikce":true,"ikrminl":-30,"ikrmaxl":45,"tf":50}"#,
                                                           mdlvVersion: 26))
        #expect(constraint.flags == 0x8000)
        #expect(constraint.ikRotationMinimum == -30)
        #expect(constraint.ikRotationMaximum == 45)
        #expect(constraint.translationFriction == 0)
        let both = try #require(WPEPuppetBonePhysics(json: #"{"r":true,"se":true,"ik":true,"tf":50,"ikd":5,"ikg":true}"#,
                                                     mdlvVersion: 26))
        #expect(both.flags == 0x1000 | 1 | 0x4000)
        #expect(both.translationFriction == 50)
        #expect(both.ikDepth == 2)
    }

    @Test("Before MDLV0026 rotation bones rescale their follow, spring, friction and mass")
    func legacyRescale() throws {
        let spring = try #require(WPEPuppetBonePhysics(json: #"{"r":true,"se":true,"ri":50,"rs":8}"#, mdlvVersion: 25))
        #expect(spring.rotationLag == Float(0.5) * 0.7)
        #expect(spring.rotationSpring == 6)
        let gravity = #"{"r":true,"re":true,"ge":true,"ri":50,"rf":3,"m":2}"#
        let rescaled = try #require(WPEPuppetBonePhysics(json: gravity, mdlvVersion: 25))
        #expect(rescaled.mass == 6)
        #expect(rescaled.rotationFriction == 3 * (Float(2) / 3))
        #expect(rescaled.rotationLag == 0.25)
        let current = try #require(WPEPuppetBonePhysics(json: gravity, mdlvVersion: 26))
        #expect(current.mass == 2)
        #expect(current.rotationFriction == 3)
        #expect(current.rotationLag == 0.5)
    }

    @Test("The MDLS bone string reaches the bone with the MDLV version's rescale")
    func skeletonCarriesPhysics() throws {
        let model = try WPEMdlParser.parse(data: mdl(json: #"{"r":true,"se":true,"rs":4}"#))
        #expect(model.bones.count == 1)
        #expect(model.bones.first?.physics?.flags == 0x1001)
        #expect(model.bones.first?.physics?.rotationSpring == 3)
        #expect(model.bones.first?.physics?.rotationLag == 0.7)
    }

    private func mdl(json: String) -> Data {
        var data = Data("MDLV0020".utf8)
        data.append(0)
        data.le([0, 1, 1] as [UInt32])
        data.append(contentsOf: Array("materials/a.json".utf8) + [0])
        data.le([0] as [UInt32])
        data.le([0, 0, 0, 1, 1, 0] as [Float])
        data.le([0x10001, 3 * 28] as [UInt32])
        for _ in 0 ..< 3 {
            data.le([1, 2, 3, 1, 2, 3, 1] as [Float])
        }
        data.le([6] as [UInt32])
        data.le([0, 1, 2] as [UInt16])
        data.append(contentsOf: Array("MDLS0001".utf8) + [0])
        let skeletonEnd = data.count
        data.le([0] as [UInt32])
        data.le([1, 0] as [UInt16])
        data.append(contentsOf: Array("bone".utf8) + [0])
        data.le([0, UInt32.max, 64] as [UInt32])
        data.le([1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1] as [Float])
        data.append(contentsOf: Array(json.utf8) + [0])
        withUnsafeBytes(of: UInt32(data.count).littleEndian) { data.replaceSubrange(skeletonEnd ..< skeletonEnd + 4, with: $0) }
        return data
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
}
