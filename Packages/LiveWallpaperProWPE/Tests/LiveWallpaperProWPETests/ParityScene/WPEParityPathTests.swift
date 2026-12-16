import Foundation
@testable import LiveWallpaperProWPE
import simd
import Testing

private func close(_ lhs: SIMD3<Float>, _ rhs: SIMD3<Float>, _ tolerance: Float = 1e-3) -> Bool {
    simd_length(lhs - rhs) <= tolerance
}

private func close(_ lhs: Float, _ rhs: Float, _ tolerance: Float = 1e-3) -> Bool {
    abs(lhs - rhs) <= tolerance
}

private func point(_ id: UInt64, _ position: SIMD3<Float>, mode: WPEParityPath.Mode = .automatic,
                   incoming: SIMD3<Float> = .zero, outgoing: SIMD3<Float> = .zero) -> WPEParityPath.Point {
    WPEParityPath.Point(id: id, mode: mode, position: position, incoming: incoming, outgoing: outgoing)
}

private let line = WPEParityPath(points: [point(1, .zero), point(2, SIMD3(200, 0, 0))], closed: false, quality: 1)

@Suite("Path handles")
struct WPEParityPathHandleTests {
    @Test func sharpMirroredAndFreeHandles() {
        let path = WPEParityPath(points: [
            point(1, .zero, mode: .sharp, incoming: SIMD3(1, 2, 3), outgoing: SIMD3(4, 5, 6)),
            point(2, SIMD3(100, 0, 0), mode: .mirrored, incoming: SIMD3(9, 9, 9), outgoing: SIMD3(10, 20, 0)),
            point(3, SIMD3(200, 0, 0), mode: .free, incoming: SIMD3(-7, 1, 0), outgoing: SIMD3(3, 4, 0)),
        ], closed: false, quality: 1)
        let handles = path.resolvedPoints
        #expect(handles[0].incoming == .zero && handles[0].outgoing == .zero)
        #expect(handles[1].incoming == SIMD3(-10, -20, 0) && handles[1].outgoing == SIMD3(10, 20, 0))
        #expect(handles[2].incoming == SIMD3(-7, 1, 0) && handles[2].outgoing == SIMD3(3, 4, 0))
    }

    @Test func automaticHandlesReflectAtOpenEnds() {
        let path = WPEParityPath(points: [point(1, .zero), point(2, SIMD3(100, 0, 0)), point(3, SIMD3(100, 100, 0))],
                                 closed: false, quality: 1)
        let handles = path.resolvedPoints
        let half = Float(0.5).squareRoot()
        let magnitude = 100 / ((half + 1) * 1.5)
        #expect(close(handles[1].outgoing, SIMD3(half, half, 0) * magnitude))
        #expect(close(handles[1].incoming, -SIMD3(half, half, 0) * magnitude))
        #expect(close(handles[0].outgoing, SIMD3(half, -half, 0) * magnitude))
        #expect(close(handles[0].incoming, -SIMD3(half, -half, 0) * magnitude))
        #expect(close(handles[2].outgoing, SIMD3(-half, half, 0) * magnitude))
        #expect(close(handles[2].incoming, SIMD3(half, -half, 0) * magnitude))
    }

    @Test func automaticHandlesOfTwoPointsFollowTheChord() {
        let handles = line.resolvedPoints
        #expect(close(handles[0].outgoing, SIMD3(200.0 / 3, 0, 0)))
        #expect(close(handles[0].incoming, SIMD3(-200.0 / 3, 0, 0)))
        #expect(close(handles[1].incoming, SIMD3(-200.0 / 3, 0, 0)))
    }

    @Test func mirroredPointWithoutOutgoingTakesTheNegatedIncoming() {
        let path = WPEParityPath(json: ["points": [
            ["id": 1, "mode": 1, "position": "0 0 0", "incoming": "-5 0 0"],
            ["id": 2, "mode": 9, "position": "10 0 0", "incoming": "1 2 3"],
        ] as [[String: Any]]] as [String: Any])
        #expect(path.points[0].outgoing == SIMD3(5, 0, 0))
        #expect(path.points[0].incoming == SIMD3(-5, 0, 0))
        #expect(path.points[1].mode == .automatic)
    }
}

@Suite("Path JSON")
struct WPEParityPathJSONTests {
    @Test func missingAndDuplicateIDsTakeTheNextFreeID() {
        let path = WPEParityPath(json: ["closed": true, "points": [
            ["id": 2, "position": "0 0 0"],
            ["position": "1 0 0"],
            ["id": 2, "position": "2 0 0"],
            ["id": 4, "incoming": "1 0 0"],
            ["id": 5, "position": "3 0 0"],
        ] as [[String: Any]]] as [String: Any])
        #expect(path.closed)
        #expect(path.points.map(\.id) == [2, 1, 3, 5])
        #expect(path.points.map(\.position.x) == [0, 1, 2, 3])
    }

    @Test func noPointArrayGivesTheDefaultSegment() {
        let path = WPEParityPath(json: ["closed": false] as [String: Any])
        #expect(path.points.map(\.position) == [.zero, SIMD3(200, 0, 0)])
        #expect(path.points.map(\.id) == [1, 2])
        #expect(path.quality == 1)
    }

    @Test func aNonObjectPathHasNoPoints() {
        let path = WPEParityPath(json: "points")
        #expect(path.points.isEmpty)
        #expect(path.length == 0)
    }
}

@Suite("Path subdivision and sampling")
struct WPEParityPathSamplingTests {
    @Test func subdivisionDepthKeepsTheSampleBudget() {
        #expect(WPEParityPath.subdivisionDepth(segments: 1) == 10)
        #expect(WPEParityPath.subdivisionDepth(segments: 64) == 9)
        #expect(WPEParityPath.subdivisionDepth(segments: 21845) == 1)
        #expect(WPEParityPath.subdivisionDepth(segments: 21846) == 0)
    }

    @Test func aStraightSegmentNeedsOnlyItsEnds() {
        #expect(line.samples.map(\.position) == [.zero, SIMD3(200, 0, 0)])
        #expect(line.samples.map(\.distance) == [0, 200])
        #expect(line.length == 200)
    }

    @Test func higherQualityAddsSamples() {
        let points = [point(1, .zero), point(2, SIMD3(30, 0, 0)), point(3, SIMD3(30, 30, 0)),
                      point(4, SIMD3(0, 30, 0))]
        let counts = (0 ... 2).map { WPEParityPath(points: points, closed: true, quality: $0).samples.count }
        #expect(counts[0] < counts[1] && counts[1] < counts[2], "\(counts)")
        #expect(WPEParityPath(points: points, closed: true, quality: 7).samples.count == counts[2])
        let path = WPEParityPath(points: points, closed: true, quality: 1)
        #expect(close(path.samples.last?.position ?? .one, .zero))
        #expect(path.samples.allSatisfy { close(simd_length($0.tangent), 1) })
        #expect(zip(path.samples, path.samples.dropFirst()).allSatisfy { $0.distance <= $1.distance })
    }

    @Test func openPathsClampAndClosedPathsWrap() {
        #expect(line.sample(at: 0.25, wrap: true).position == SIMD3(50, 0, 0))
        #expect(line.sample(at: 0.25, wrap: true).tangent == SIMD3(1, 0, 0))
        #expect(line.sample(at: 1.5, wrap: true).position == SIMD3(200, 0, 0))
        #expect(line.sample(at: -1, wrap: false).position == .zero)
        #expect(line.sample(at: .nan, wrap: false).position == .zero)
        let points = [point(1, .zero), point(2, SIMD3(300, 0, 0)), point(3, SIMD3(300, 300, 0))]
        let loop = WPEParityPath(points: points, closed: true, quality: 1)
        #expect(close(loop.sample(at: 1.25, wrap: true).position, loop.sample(at: 0.25, wrap: true).position))
        #expect(close(loop.sample(at: 1.25, wrap: false).position, loop.sample(at: 1, wrap: false).position))
        let empty = WPEParityPath(points: [], closed: false, quality: 1)
        #expect(empty.sample(at: 0.5, wrap: true) == (position: SIMD3<Float>.zero, tangent: SIMD3<Float>(1, 0, 0)))
    }

    @Test func closestPointStaysInsideTheRange() {
        #expect(line.closestPoint(to: SIMD3(50, 30, 0)) == 0.25)
        #expect(line.closestPoint(to: SIMD3(50, 30, 0), start: 1, end: 0.5) == 0.5)
        #expect(line.closestPoint(to: SIMD3(500, 0, 0)) == 1)
        #expect(WPEParityPath(points: [], closed: false, quality: 1).closestPoint(to: .zero) == nil)
    }

    @Test func followMatrixPlacesAndTurnsTheChild() {
        let path = WPEParityPath(points: [point(1, .zero), point(2, SIMD3(0, 200, 0))], closed: false, quality: 1)
        let child = path.followMatrix(progress: 0.5, align: true) * SIMD4<Float>(10, 0, 0, 1)
        #expect(close(SIMD3(child.x, child.y, child.z), SIMD3(0, 110, 0)))
        let plain = path.followMatrix(progress: 0.5, align: false) * SIMD4<Float>(10, 0, 0, 1)
        #expect(close(SIMD3(plain.x, plain.y, plain.z), SIMD3(10, 100, 0)))
    }
}

@Suite("Path deformation")
struct WPEParityPathDeformTests {
    private func deform(_ path: WPEParityPath = line, mode: Int32 = 0, progress: Float = 0, alignStart: Bool = true,
                        alignEnd: Bool = true, width: Float = 20, length: Float = 100,
                        feather: Float = 0, layerSize: SIMD2<Float> = SIMD2(64, 32)) -> WPEParityPathDeform {
        WPEParityPathDeform(path: path, mode: mode, progress: progress, alignStart: alignStart, alignEnd: alignEnd,
                            width: width, length: length, feather: feather, layerSize: layerSize)
    }

    @Test func rangeFollowsTheAlignFlags() {
        func range(_ progress: Float, _ start: Bool, _ end: Bool, path: WPEParityPath = line) -> [Float] {
            let value = path.range(progress: progress, length: 50, alignStart: start, alignEnd: end)
            return [value.start, value.end]
        }
        #expect(range(0, true, true) == [0, 50])
        #expect(range(1, true, true) == [150, 200])
        #expect(range(0.5, true, true) == [75, 125])
        #expect(range(0, false, true) == [-50, 0])
        #expect(range(1, true, false) == [200, 250])
        #expect(range(2, true, true) == [150, 200])
        let loop = WPEParityPath(points: line.points, closed: true, quality: 1)
        #expect(range(0.5, true, true, path: loop) == [loop.length / 2 - 50, loop.length / 2])
        #expect(range(1, true, true, path: loop) == [-50, 0])
    }

    @Test func modesChooseTheDrawnSpan() throws {
        let grow = try #require(deform(mode: 1, progress: 0.5).mesh())
        #expect(grow.vertices.map(\.pathDistance.x) == [0, 0, 100, 100])
        let reveal = try #require(deform(mode: 2, progress: 0.5).mesh())
        #expect(reveal.vertices.map(\.pathDistance.x) == [0, 0, 200, 200])
        #expect(deform(width: -1, layerSize: .zero).mesh() == nil)
        #expect(deform(width: -1).mesh()?.vertices.first?.position == SIMD3(0, 16, 0))
        #expect(deform(width: 0, length: 0).mesh()?.vertices.first?.position == SIMD3(0, 16, 0))
    }

    @Test func meshLaysTheLayerAcrossThePath() throws {
        let mesh = try #require(deform().mesh())
        #expect(mesh.vertices.map(\.position) == [SIMD3(0, 10, 0), SIMD3(0, -10, 0), SIMD3(100, 10, 0),
                                                  SIMD3(100, -10, 0)])
        #expect(mesh.vertices.map(\.texcoord) == [SIMD2(0, 0), SIMD2(0, 1), SIMD2(1, 0), SIMD2(1, 1)])
        #expect(mesh.vertices.allSatisfy { $0.normal == SIMD3(0, 0, 1) && $0.tangent == SIMD4(1, 0, 0, 1) })
        #expect(mesh.indices == [0, 1, 2, 2, 1, 3])
    }

    @Test func aHeadBeforeThePathStartAddsTheZeroSection() throws {
        let mesh = try #require(deform(progress: 0.25, alignStart: false, alignEnd: false).mesh())
        #expect(mesh.vertices.map(\.pathDistance.x) == [-25, -25, 0, 0, 75, 75])
        #expect(mesh.vertices.map(\.texcoord.x) == [0, 0, 0.25, 0.25, 1, 1])
        #expect(mesh.indices == [0, 1, 2, 2, 1, 3, 2, 3, 4, 4, 3, 5])
    }

    @Test func aWrappedClosedPathCountsFromTheStartOfTheSpan() throws {
        let loop = WPEParityPath(points: [point(1, .zero), point(2, SIMD3(300, 0, 0)), point(3, SIMD3(300, 300, 0))],
                                 closed: true, quality: 0)
        let mesh = try #require(deform(loop, progress: 1).mesh())
        let distances = mesh.vertices.map(\.pathDistance.x)
        #expect(distances.first == 0)
        #expect(close(distances.last ?? 0, 100))
        #expect(zip(distances, distances.dropFirst()).allSatisfy { $0 <= $1 })
        #expect(mesh.vertices.count > 4)
    }

    @Test func ribbonFacesTheEye() throws {
        let ribbon = WPEParityPathDeform.Ribbon(model: matrix_identity_float4x4, eye: SIMD3(0, -1000, 0))
        var facing = deform()
        #expect(facing.mesh(ribbon: ribbon)?.vertices[0].position == SIMD3(0, 10, 0))
        facing.orientation = 1
        let mesh = try #require(facing.mesh(ribbon: ribbon))
        #expect(close(mesh.vertices[0].position, SIMD3(0, 0, 10)))
        #expect(close(mesh.vertices[0].normal, SIMD3(0, -1, 0)))
        let mirrored = WPEParityPathDeform.Ribbon(model: simd_float4x4(diagonal: SIMD4(-1, 1, 1, 1)),
                                                  eye: SIMD3(0, -1000, 0))
        #expect(try #require(facing.mesh(ribbon: mirrored)).vertices[0].tangent.w == -1)
    }

    @Test func revealUsesTheFeatherOnlyInModeTwo() {
        #expect(deform(mode: 2, progress: 0.5, feather: 50).reveal == SIMD2(125, 50))
        #expect(deform(mode: 2, progress: 1, feather: 50).reveal == SIMD2(200, 0))
        #expect(deform(mode: 2, progress: 0.5, feather: -5).reveal == SIMD2(100, 0))
        #expect(deform(mode: 0, progress: 0.5, feather: 50).reveal == SIMD2(-1, 0))
    }

    @Test func layerDrawsUseThePathMeshAndThePublishTakesTheCombo() throws {
        var object = ParitySceneFixtures.layer(colorBlendMode: 1, effects: [ParitySceneFixtures.effect("fx")])
        object.pathDeform = deform(mode: 2, progress: 0.5, feather: 50)
        object.pathDeform?.uvScale = SIMD2(0.5, 0.25)
        let frame = WPEParitySceneFrameBuilder.build(ParitySceneFixtures.scene([object]))
        let publish = try #require(frame.draws.values.first { $0.colorRole == .compositePublish })
        object.colorBlendMode = 0
        let direct = WPEParitySceneFrameBuilder.build(ParitySceneFixtures.scene([object]))
        #expect(!direct.draws.values.contains { $0.effectID == "fx" && $0.geometry == .pathMesh })
        #expect(direct.draws.values.contains { $0.colorRole == .compositePublish && $0.geometry == .pathMesh })
        #expect(publish.geometry == .pathMesh)
        #expect(publish.source?.combos["PATHDEFORMATION"] == 1)
        #expect(publish.source?.constants["pathdeformationreveal"] == [125, 50])
        #expect(publish.source?.constants["pathdeformationuvscale"] == [0.5, 0.25])
        #expect(frame.draws["L/albedo"]?.source?.combos["PATHDEFORMATION"] == nil)
    }

    @Test func aDeformedLayerPublishesThroughItsCompositeWithoutEffects() {
        var object = ParitySceneFixtures.layer()
        object.pathDeform = deform()
        let frame = WPEParitySceneFrameBuilder.build(ParitySceneFixtures.scene([object]))
        #expect(frame.draws.values.contains { $0.colorRole == .compositePublish && $0.geometry == .pathMesh })
    }
}

@Suite("Path objects in scenes")
struct WPEParityPathSceneTests {
    private static let sceneJSON = """
    {"camera":{"eye":"0 0 0","center":"0 0 -1","up":"0 1 0"},
     "general":{"orthogonalprojection":{"width":256,"height":256}},
     "objects":[
       {"id":5,"name":"Path","origin":"20 30 0",
        "path":{"closed":false,"points":[{"id":1,"position":"0 0 0"},{"id":2,"position":"0 200 0"}]}},
       {"id":6,"parent":5,"origin":"10 0 0","pathfollow":true,"pathprogress":0.5,"pathalign":true}]}
    """

    @Test func parserKeepsThePathObject() throws {
        let document = try ParityCameraFixture.document(json: Self.sceneJSON)
        let object = try #require(document.pathObjects.first)
        #expect(object.id == "5")
        #expect(object.path.points.map(\.position) == [.zero, SIMD3(0, 200, 0)])
        #expect(object.path.quality == 1)
        #expect(WPEParityScriptLayerKind.classify(id: "5", object: document.resolvedObjectsJSON[0],
                                                  document: document) == .path)
    }

    @Test func pathFollowSitsBetweenThePathAndTheChild() throws {
        let document = try ParityCameraFixture.document(json: Self.sceneJSON)
        var layers = WPEParityLayerTransformSet(document: document, renderTargetSize: SIMD2(256, 256))
        let origin = layers.world("6").columns.3
        #expect(close(SIMD3(origin.x, origin.y, origin.z), SIMD3(20, 140, 0)))
        var state = WPEParitySceneState(document: document, hdr: false)
        state.setScriptField("pathprogress", of: "6", to: .vector(SIMD4(0, 0, 0, 0)), invalidating: .none)
        let progressed = layers.applyFields(state: state)
        #expect(progressed)
        let moved = layers.world("6").columns.3
        #expect(close(SIMD3(moved.x, moved.y, moved.z), SIMD3(20, 40, 0)))
        state.setScriptField("path", of: "5", to: .string(#"{"points":[{"position":"0 0 0"},{"position":"300 0 0"}]}"#),
                             invalidating: .none)
        state.setScriptField("pathprogress", of: "6", to: .vector(SIMD4(1, 0, 0, 0)), invalidating: .none)
        let replacedPath = layers.applyFields(state: state)
        #expect(replacedPath)
        let replaced = layers.world("6").columns.3
        #expect(close(SIMD3(replaced.x, replaced.y, replaced.z), SIMD3(330, 30, 0)))
    }

    @Test func scriptDeformFieldsAndTheSourcePathReachTheLiveDeformation() throws {
        let document = try ParityCameraFixture.document(json: Self.sceneJSON)
        let source = try #require(document.pathObjects.first).path
        var layers = WPEParityLayerTransformSet(
            document: document, renderTargetSize: SIMD2(256, 256),
            pathDeforms: ["6": WPEParityPathDeform(path: source, source: "5", layerSize: SIMD2(64, 32))]
        )
        var state = WPEParitySceneState(document: document, hdr: false)
        state.setScriptField("pathdeformprogress", of: "6", to: .vector(SIMD4(0.25, 0, 0, 0)), invalidating: .none)
        state.setScriptField("pathdeformmode", of: "6", to: .integer(2), invalidating: .none)
        state.setScriptField("pathdeformalignstart", of: "6", to: .vector(.zero), invalidating: .none)
        state.setScriptField("pathdeformwidth", of: "6", to: .vector(SIMD4(12, 0, 0, 0)), invalidating: .none)
        let changed = layers.applyFields(state: state)
        #expect(changed)
        let deform = try #require(layers.pathDeforms["6"])
        #expect(deform.progress == 0.25 && deform.mode == 2 && !deform.alignStart && deform.alignEnd && deform.width == 12)
        state.setScriptField("path", of: "5", to: .string(#"{"points":[{"position":"0 0 0"},{"position":"300 0 0"}]}"#),
                             invalidating: .none)
        let replaced = layers.applyFields(state: state)
        #expect(replaced)
        #expect(layers.pathDeforms["6"]?.path == layers.paths["5"])
        #expect(layers.pathDeforms["6"]?.path.length == 300)
    }

    @Test func pathDeformScriptFieldsReadTheConstructorDefaults() throws {
        let image = WPEParityScriptProperty.layer(.image)
        for name in ["pathdeformprogress", "pathdeformalignstart", "pathdeformalignend"] {
            let descriptor = try #require(image.first { $0.name == name })
            #expect(WPEParityScriptEngine.fallback(descriptor, objectID: "6", document: nil) == .vector(SIMD4(1, 0, 0, 0)),
                    "\(name)")
        }
    }

    @Test func scriptReadsThePathMergedIntoItsAuthoredJSONByID() throws {
        let json = """
        {"camera":{"eye":"0 0 0","center":"0 0 -1","up":"0 1 0"},
         "general":{"orthogonalprojection":{"width":256,"height":256}},
         "objects":[{"id":5,"name":"Path","path":{"closed":false,"extra":7,"points":[
          {"id":1,"position":"0 0 0","tag":"a","incoming":"1 1 1"},
          {"position":"200 0.5 0","mode":2,"outgoing":"1 0 0","tag":"b"}]}}]}
        """
        let document = try ParityCameraFixture.document(json: json)
        let descriptor = try #require(WPEParityScriptProperty.layer(.path).first { $0.name == "path" })
        guard case let .string(text)? = WPEParityScriptEngine.fallback(descriptor, objectID: "5", document: document)
        else { Issue.record("path reads no JSON text"); return }
        let root = try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        #expect(root["closed"] as? Bool == false)
        #expect(root["extra"] as? Int == 7)
        let points = try #require(root["points"] as? [[String: Any]])
        #expect(points.count == 2)
        #expect(points[0]["id"] as? Int == 1 && points[0]["tag"] as? String == "a")
        #expect(points[0]["position"] as? String == "0 0 0" && points[0]["mode"] as? Int == 0)
        #expect(points[0]["incoming"] == nil && points[0]["outgoing"] == nil)
        #expect(points[1]["id"] as? Int == 2 && points[1]["tag"] == nil)
        #expect(points[1]["position"] as? String == "200 0.5 0" && points[1]["mode"] as? Int == 2)
        #expect(points[1]["incoming"] as? String == "0 0 0" && points[1]["outgoing"] as? String == "1 0 0")
    }

    @Test func scriptTablesExposeThePathMembers() {
        let image = WPEParityScriptProperty.layer(.image)
        let names: [String: WPEParityScriptProperty.ValueType] = [
            "pathdeform": .flagBool, "pathdeformmode": .int, "pathdeformorientation": .int,
            "pathdeformprogress": .float, "pathdeformalignstart": .flagBool, "pathdeformalignend": .flagBool,
            "pathdeformwidth": .float, "pathdeformlength": .float, "pathdeformfeather": .float,
            "pathfollow": .flagBool, "pathprogress": .float, "pathalign": .flagBool,
        ]
        for (name, type) in names {
            #expect(image.first { $0.name == name }?.type == type, "\(name)")
        }
        let path = WPEParityScriptProperty.layer(.path)
        #expect(path.first { $0.name == "pathquality" }?.type == .int)
        #expect(path.first { $0.name == "path" }?.type == .string)
        #expect(path.contains { $0.name == "visible" })
    }
}
