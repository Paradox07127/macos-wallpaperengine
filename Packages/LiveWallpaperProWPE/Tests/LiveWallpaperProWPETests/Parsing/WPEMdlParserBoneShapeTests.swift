import Foundation
@testable import LiveWallpaperProWPE
import simd
import Testing

@Suite("WPEMdlParser MDLS bone shapes")
struct WPEMdlParserBoneShapeTests {
    @Test("An MDLS0004 shape table yields one size and shape matrix per bone and leaves only the index arrays")
    func parsesShapeTable() throws {
        var audit: WPEMdlParseAudit?
        let model = try WPEMdlParser.parse(data: Self.model(mdlsVersion: 4, shapes: true), audit: &audit)

        #expect(model.bones.count == 2)
        #expect(model.boneShapes.map(\.size) == [SIMD3(1, 4, 0.5), SIMD3(2, 0.25, 3)])
        #expect(model.boneShapes.map(\.matrix.columns.3) == [SIMD4(0, 2, 0, 1), SIMD4(5, -1, 0, 1)])
        let skips = try #require(audit?.sections.first { $0.kind == .mdls }).intentionallySkippedRanges
        #expect(skips.last?.label == "MDLS bone table")
        #expect(skips.last?.range.count == 18)
    }

    @Test("An absent shape table or a version-1 skeleton yields no shapes")
    func absentShapeTable() throws {
        #expect(try WPEMdlParser.parse(data: Self.model(mdlsVersion: 4, shapes: false)).boneShapes.isEmpty)
        #expect(try WPEMdlParser.parse(data: Self.model(mdlsVersion: 2, shapes: false)).boneShapes.isEmpty)
        let legacy = try WPEMdlParser.parse(data: Self.model(mdlsVersion: 1, shapes: false))
        #expect(legacy.bones.count == 2)
        #expect(legacy.boneShapes.isEmpty)
    }

    @Test("A section that ends right after the shape flag drops the skeleton instead of reading the next section")
    func shapeTableBeyondSectionEnd() throws {
        let model = try WPEMdlParser.parse(data: Self.model(mdlsVersion: 4, shapes: true, sectionEndsAfterShapeFlag: true))
        #expect(model.bones.isEmpty)
        #expect(model.boneShapes.isEmpty)
        #expect(model.meshes.count == 1)
    }

    private static func model(mdlsVersion: Int, shapes: Bool, sectionEndsAfterShapeFlag: Bool = false) -> Data {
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
        var vertexData = Data()
        for position in [SIMD3<Float>(-10, -20, 0), SIMD3(10, -20, 0), SIMD3(0, 20, 0)] {
            let body: [Float] = [0, 0, 1, 1, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0]
            for value in [position.x, position.y, position.z] + body { vertexData.appendLE(value) }
        }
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
        var declaredLength: Int?
        var section = Data()
        section.append(contentsOf: Array(String(format: "MDLS%04d", mdlsVersion).utf8))
        section.append(UInt8(0))
        let endField = section.count
        section.appendLE(UInt32(0))
        section.appendLE(UInt16(2))
        section.appendLE(UInt16(0))
        for (index, name) in ["root", "arm"].enumerated() {
            section.appendCString(name)
            section.appendLE(UInt32(0))
            section.appendLE(index == 0 ? UInt32.max : 0)
            section.appendLE(UInt32(16 * MemoryLayout<Float>.size))
            section.appendMatrix(translation: index == 0 ? .zero : SIMD3(10, 0, 0))
            section.appendCString("")
        }
        if mdlsVersion >= 2 {
            section.appendLE(UInt16(0))
            section.append(UInt8(0))
            section.appendLE(UInt32(0))
            section.appendLE(UInt16(0))
            section.appendLE(UInt16(0))
            section.append(UInt8(shapes ? 1 : 0))
            if sectionEndsAfterShapeFlag {
                declaredLength = section.count
            }
            if shapes {
                for (size, translation) in [(SIMD3<Float>(1, 4, 0.5), SIMD3<Float>(0, 2, 0)),
                                            (SIMD3(2, 0.25, 3), SIMD3(5, -1, 0))] {
                    for value in [size.x, size.y, size.z] { section.appendLE(value) }
                    section.appendMatrix(translation: translation)
                }
            }
            for _ in 0 ..< (mdlsVersion >= 3 ? 2 : 1) {
                section.append(UInt8(1))
                for bone in [UInt32(1), 0] { section.appendLE(bone) }
            }
        }

        var end = UInt32(start + (declaredLength ?? section.count)).littleEndian
        Swift.withUnsafeBytes(of: &end) {
            section.replaceSubrange(endField ..< endField + MemoryLayout<UInt32>.size, with: $0)
        }
        data.append(section)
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

    mutating func appendMatrix(translation: SIMD3<Float>) {
        for value in [Float(1), 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, translation.x, translation.y, translation.z, 1] {
            appendLE(value)
        }
    }
}
