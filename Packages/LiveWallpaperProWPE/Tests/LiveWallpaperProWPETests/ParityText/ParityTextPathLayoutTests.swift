import Foundation
@testable import LiveWallpaperProWPE
import simd
import Testing

private func point(_ id: UInt64, _ x: Float, _ y: Float, mode: WPEParityPath.Mode = .automatic) -> WPEParityPath.Point {
    WPEParityPath.Point(id: id, mode: mode, position: SIMD3(x, y, 0))
}

private func close(_ lhs: SIMD2<Float>?, _ rhs: SIMD2<Float>, _ tolerance: Float = 1e-3) -> Bool {
    lhs.map { simd_length($0 - rhs) <= tolerance } ?? false
}

private let line = WPEParityPath(points: [point(1, 0, 0), point(2, 200, 0)], closed: false, quality: 1)
private let square = WPEParityPath(points: [point(1, 0, 0, mode: .sharp), point(2, 100, 0, mode: .sharp),
                                            point(3, 100, 100, mode: .sharp), point(4, 0, 100, mode: .sharp)],
                                   closed: true, quality: 1)

private func records(_ glyphs: [(Float, Float)], lineY: Float = 0) -> WPEParityTextPathRecords {
    let glyphs = glyphs.map { WPEParityTextPathGlyph(x0: $0.0, x1: $0.1, lineY: lineY) }
    return WPEParityTextPathRecords(glyphs: glyphs, textMin: glyphs.map(\.x0).reduce(0, min),
                                    textMax: glyphs.map(\.x1).reduce(0, max), baselineOffset: 0)
}

private func textObject(_ fields: [String: WPESceneJSONValue]) -> WPEParityTextObject {
    WPEParityTextObject(json: .object(["id": .string("7"), "text": .string("AB"),
                                       "font": .string("systemfont_calibri")].merging(fields) { _, new in new }))
}

private func pathText(mode: Double, path: WPEParityPath = line) -> WPEParityTextObject {
    var object = textObject(["pathdeform": .bool(true), "pathdeformsource": .number(3),
                             "pathdeformmode": .number(mode), "pathdeformprogress": .number(0)])
    object.path = path
    return object
}

@Suite("Path text placement")
struct ParityTextPathPlacementTests {
    @Test func openPathPlacesGlyphCentresAlongTheRange() {
        let glyphs = records([(0, 10), (10, 20)])
        let start = WPEParityTextPathLayout.placements(glyphs, input: .init(path: line, mode: 1, progress: 0))
        #expect(close(start[0]?.position, SIMD2(5, 0)) && close(start[1]?.position, SIMD2(15, 0)))
        #expect(close(start[0]?.rotation, SIMD2(1, 0)))
        let end = WPEParityTextPathLayout.placements(glyphs, input: .init(path: line, mode: 1, progress: 1))
        #expect(close(end[0]?.position, SIMD2(185, 0)) && close(end[1]?.position, SIMD2(195, 0)))
    }

    @Test func lineOffsetMovesAlongThePathNormal() {
        let placed = WPEParityTextPathLayout.placements(records([(0, 10)], lineY: -40),
                                                        input: WPEParityTextPathInput(path: line, mode: 1, progress: 0))
        #expect(close(placed[0]?.position, SIMD2(5, -40)))
    }

    @Test func closedPathWrapsAndRotatesOnlyWhenAligned() {
        let glyphs = records([(0, 10), (10, 20)])
        let aligned = WPEParityTextPathLayout.placements(glyphs, input: .init(path: square, mode: 1, progress: 0.5))
        #expect(close(aligned[0]?.position, SIMD2(100, 85)) && close(aligned[1]?.position, SIMD2(100, 95)))
        #expect(close(aligned[0]?.rotation, SIMD2(0, 1)))
        let flat = WPEParityTextPathLayout.placements(glyphs, input: WPEParityTextPathInput(
            path: square, mode: 1, progress: 0.5, align: false
        ))
        #expect(close(flat[0]?.rotation, SIMD2(1, 0)) && close(flat[0]?.position, SIMD2(100, 85)))
        let wrapped = WPEParityTextPathLayout.placements(glyphs, input: .init(path: square, mode: 1, progress: 0))
        #expect(close(wrapped[0]?.position, SIMD2(0, 15)) && close(wrapped[1]?.position, SIMD2(0, 5)))
    }

    @Test func wholeTextHidesOnlyOnOpenPathsPastAnUnalignedEnd() {
        let glyphs = records([(0, 10)])
        let hidden = [
            WPEParityTextPathInput(path: line, mode: 1, progress: 0, alignStart: false),
            WPEParityTextPathInput(path: line, mode: 1, progress: 1, alignEnd: false),
            WPEParityTextPathInput(path: WPEParityPath(points: [point(1, 5, 5), point(2, 5, 5)], closed: false,
                                                       quality: 1), mode: 1, progress: 0.5),
        ]
        for input in hidden {
            #expect(WPEParityTextPathLayout.placements(glyphs, input: input) == [nil])
        }
        let closed = WPEParityTextPathInput(path: square, mode: 1, progress: 0, alignStart: false)
        #expect(WPEParityTextPathLayout.placements(glyphs, input: closed)[0] != nil)
    }

    @Test func glyphsPastAnOpenPathEndOrWithoutSpanHide() {
        let glyphs = records([(0, 10), (10, 20), (5, 4)])
        let placed = WPEParityTextPathLayout.placements(glyphs, input: WPEParityTextPathInput(
            path: line, mode: 1, progress: 0.05, alignStart: false
        ))
        #expect(placed[0] == nil)
        #expect(close(placed[1]?.position, SIMD2(5, 0)))
        #expect(placed[2] == nil)
    }

    @Test func boundingBoxGrowsByTheRadiusThenByPaddingBeyondIt() {
        #expect(WPEParityTextPathLayout.boundingBox(line, radius: 10, padding: .zero) == SIMD4(-10, -10, 210, 10))
        #expect(WPEParityTextPathLayout.boundingBox(line, radius: 10, padding: SIMD2(32, 4))
            == SIMD4(-32, -10, 232, 10))
    }
}

@Suite("Path text layer")
struct ParityTextPathLayerTests {
    private let fonts = WPEParityFontLibrary(assets: WPEParityProgramAssets(sources: [.lookup(URL(fileURLWithPath: "/")) { _ in nil }]))

    @Test func modesThreeAndFourMapToCentredAndHangingBaselines() throws {
        #expect(pathText(mode: 3).pathTextMode == 1)
        #expect(pathText(mode: 4).pathTextMode == 2)
        #expect(pathText(mode: 2).pathTextMode == 0)
        var unresolved = pathText(mode: 3)
        unresolved.path = nil
        #expect(unresolved.pathTextMode == 0)
        let centred = try #require(WPEParityTextLayoutEngine.layout(pathText(mode: 3).layoutInput(effectCount: 0),
                                                                    fonts: fonts).mesh?.path)
        let hanging = try #require(WPEParityTextLayoutEngine.layout(pathText(mode: 4).layoutInput(effectCount: 0),
                                                                    fonts: fonts).mesh?.path)
        #expect(hanging.baselineOffset < 0)
        #expect(abs(centred.baselineOffset * 2 - hanging.baselineOffset) < 1e-3)
    }

    @Test func layerIsTheCeiledBoxCentredOnItsMiddleAndTheTargetStopsAt8192() throws {
        let text = pathText(mode: 3)
        let layout = try WPEParityTextLayoutEngine.layout(text.layoutInput(effectCount: 0), fonts: fonts)
        let mesh = try #require(layout.mesh)
        #expect(layout.fboSize.y > 2)
        #expect((199 ... 201).contains(layout.fboSize.x - layout.fboSize.y))
        #expect(close(layout.blockOffset, SIMD2(100, 0)))
        #expect(mesh.maxX - mesh.minX == Float(layout.fboSize.x) && mesh.minX == -mesh.maxX)
        #expect(mesh.top - mesh.bottom == Float(layout.fboSize.y))

        let long = pathText(mode: 3, path: WPEParityPath(points: [point(1, 0, 0), point(2, 20000, 0)], closed: false,
                                                         quality: 1))
        let clamped = try WPEParityTextLayoutEngine.layout(long.layoutInput(effectCount: 0), fonts: fonts)
        #expect(clamped.fboSize.x == 8192)
        #expect(try #require(clamped.mesh).maxX * 2 > 20000)
    }

    @Test func placedGlyphQuadsRotateWithThePath() throws {
        var text = pathText(mode: 3, path: square)
        text.pathDeformProgress = 0.6
        let mesh = try #require(WPEParityTextLayoutEngine.layout(text.layoutInput(effectCount: 0), fonts: fonts).mesh)
        let quad = mesh.mono.vertices.prefix(4)
        #expect(quad.count == 4)
        let top = SIMD2(quad[1].x - quad[0].x, quad[1].y - quad[0].y)
        #expect(abs(top.x) < 1e-3 && top.y > 0)
        text.pathDeformAlign = false
        let flat = try #require(WPEParityTextLayoutEngine.layout(text.layoutInput(effectCount: 0), fonts: fonts).mesh)
        #expect(flat.mono.vertices[1].x > flat.mono.vertices[0].x && abs(flat.mono.vertices[1].y - flat.mono.vertices[0].y) < 1e-3)
        #expect(text.needsRebuild(from: pathText(mode: 3, path: square)))
    }

    @Test func pathTextKeepsItsPaddingOutOfTheLayerAndInsideTheBox() {
        let input = pathText(mode: 3).layoutInput(effectCount: 1)
        #expect(!input.appliesPadding)
        #expect(input.path?.padding == SIMD2(32, 32))
        var wide = pathText(mode: 3)
        wide.padding = SIMD2(900, 4)
        #expect(wide.layoutInput(effectCount: 1).path?.padding == SIMD2(512, 4))
        #expect(pathText(mode: 3).layoutInput(effectCount: 0).path?.padding == .zero)
    }

    @Test func offscreenTargetNeedsPathdeformAPathAndAComposite() {
        #expect(pathText(mode: 3).pathTextTarget(effectCount: 1) == "_rt_PathText_7")
        #expect(pathText(mode: 0).pathTextTarget(effectCount: 1) == "_rt_PathText_7")
        #expect(pathText(mode: 3).pathTextTarget(effectCount: 0) == nil)
        #expect(pathText(mode: 0).pathTextTarget(effectCount: 0) == "_rt_PathText_7")
        var blended = pathText(mode: 3)
        blended.colorBlendMode = 2
        #expect(blended.pathTextTarget(effectCount: 0) == "_rt_PathText_7")
        var off = pathText(mode: 3)
        off.pathDeform = false
        #expect(off.pathTextTarget(effectCount: 1) == nil)
        var unresolved = pathText(mode: 3)
        unresolved.path = nil
        #expect(unresolved.pathTextTarget(effectCount: 1) == nil)
    }

    @Test func compositeUnpremultipliesThePathTargetAndOtherwiseClearsAlpha() {
        let path = pathText(mode: 3).compositeMaterial(effectCount: 1)
        #expect(path.materialPath == "materials/util/passthrough.json")
        #expect(path.combos == ["UNPREMULTIPLY": 1])
        #expect(pathText(mode: 3).compositeMaterial(effectCount: 0) == .textClearAlpha)
        #expect(textObject([:]).compositeMaterial(effectCount: 1) == .textClearAlpha)
    }

    @Test func textLayersNeverTakeThePathDeformationCombo() throws {
        let text = pathText(mode: 3)
        let layout = try WPEParityTextLayoutEngine.layout(text.layoutInput(effectCount: 1), fonts: fonts)
        let scene = WPEParitySceneText(object: text, effectCount: 1, layout: layout, atlasKey: "", hdr: false,
                                       orthographic: true)
        let object = WPEParitySceneObject.text(scene)
        #expect(object.pathDeform == nil)
        #expect(object.material?.combos["PATHDEFORMATION"] == nil)
        #expect(scene.padding == .zero)
    }

    @Test func authoredFieldsAndSourcePathReachTheObject() throws {
        let points: [[String: Any]] = [["id": 1, "position": "0 0 0"], ["id": 2, "position": "300 0 0"]]
        let json: [String: Any] = [
            "camera": ["center": "0 0 0"],
            "general": ["orthogonalprojection": ["width": 1920, "height": 1080]],
            "objects": [
                ["id": 3, "name": "p", "path": ["points": points]],
                ["id": 7, "text": "AB", "pathdeform": true, "pathdeformsource": 3, "pathdeformmode": 4,
                 "pathdeformprogress": 0.25, "pathdeformalignstart": false, "pathdeformalign": false],
            ],
        ]
        let document = try WPESceneDocumentParser.parse(data: JSONSerialization.data(withJSONObject: json))
        let text = try #require(WPEParityTextObject.textObjects(in: document).first)
        #expect(text.pathDeform && text.pathDeformSource == "3" && text.pathDeformMode == 4)
        #expect(text.pathDeformProgress == 0.25 && !text.pathDeformAlignStart && text.pathDeformAlignEnd)
        #expect(!text.pathDeformAlign)
        #expect(text.path?.length == 300)
        #expect(textObject([:]).pathDeformAlign)
    }

    @Test func scriptSeesTheTextPathAlignFlag() {
        let property = WPEParityScriptProperty.layer(.text).first { $0.name == "pathdeformalign" }
        #expect(property?.type == .flagBool)
        #expect(property?.invalidation == .textLayout)
    }
}
