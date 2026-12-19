@testable import LiveWallpaperProWPE
import Testing

private typealias F = ParitySceneFixtures
private typealias R = WPEParitySceneResource

struct ParitySceneReflectionTests {
    private static func model(_ id: String, sortKey: Int, frameReads: [WPEResourceID] = [],
                              reflected: Bool = true) -> WPEParitySceneObject {
        let path = "materials/\(id).json"
        return WPEParitySceneObject(id: id, kind: .model(WPEParitySceneModel(meshes: [
            WPEParitySceneModelMesh(material: WPEParitySceneMaterialSource(materialPath: path), shader: "generic4",
                                    blend: .normal),
        ], reflected: reflected)), sortKey: sortKey, width: 0, height: 0, materialFrameReads: [path: frameReads])
    }

    @Test func modelsDrawIntoTheReflectionBeforeTheSceneAndItsReaderSamplesIt() throws {
        let frame = WPEParitySceneFrameBuilder.build(F.scene([
            Self.model("car", sortKey: 0), Self.model("grid", sortKey: 1, frameReads: [R.reflection]),
            Self.model("shadow", sortKey: 2), Self.model("hidden", sortKey: 3, reflected: false),
        ]), physicalBackbufferSize: SIMD2(1280, 720))
        let passes = frame.operations.map(\.pass.rawValue)
        let car = try #require(passes.firstIndex(of: "car/reflection/mesh0"))
        let shadow = try #require(passes.firstIndex(of: "shadow/reflection/mesh0"))
        let scene = try #require(passes.firstIndex(of: "scene"))
        #expect(car < shadow && shadow < scene)
        #expect(!passes.contains("grid/reflection/mesh0"))
        #expect(!passes.contains("hidden/reflection/mesh0"))
        let reflection = try #require(frame.resources.first { $0.id == R.reflection })
        #expect(SIMD2(reflection.width, reflection.height) == SIMD2(1280, 720))
        #expect(frame.draws["car/reflection/mesh0"]?.target == R.reflection)
        #expect(frame.draws["grid/mesh0"]?.reads.contains(R.reflection) == true)
        _ = try WPERenderGraphCompiler.compile(resources: frame.resources, operations: frame.operations)
    }

    @Test func noReaderMeansNoReflectionPass() {
        let frame = WPEParitySceneFrameBuilder.build(F.scene([Self.model("car", sortKey: 0)]))
        #expect(!frame.resources.contains { $0.id == R.reflection })
        #expect(!frame.operations.contains { $0.pass.rawValue.contains("/reflection/") })
    }
}
