import LiveWallpaperProWPE
import Testing

private typealias F = ParitySceneFixtures
private typealias D = ParitySceneDocuments

struct ParityScenePuppetClipContractTests {
    private let parts = (0 ..< 3).map { WPEPuppetMeshPart(id: UInt32($0), start: $0 * 3, count: 3) }

    @Test func clipTargetInheritsDirectOrCompositePublishColorRole() throws {
        for composite in [false, true] {
            for clipped in [false, true] {
                var object = F.layer(effects: composite ? [F.effect("fx")] : [])
                object.material = .init(materialPath: "materials/shared.json")
                object.puppetForcesComposite = composite
                object.puppet = WPEParityScenePuppet(vertices: [], indices: [0, 1, 2, 3, 4, 5],
                                                     boneCount: 1, skinned: true, parts: Array(parts.prefix(2)),
                                                     clipGroups: clipped ? [.init(clipped: [1], mask: [0], flags: 3,
                                                                                  maskTexture: "mask")] : [])
                let frame = WPEParitySceneFrameBuilder.build(F.scene([object]))
                let pass = clipped ? "L/clip1/target" : composite ? "L/passthrough4" : "L/albedo"
                let target = try #require(frame.draws[WPEPassIdentity(pass)])
                #expect(target.colorRole == (composite ? .compositePublish : .albedo))
                #expect(target.colorRole.usesLayerColor == !composite)
                if composite {
                    #expect(frame.draws["L/albedo"]?.colorRole == .compositeFill)
                }
                if clipped {
                    #expect(target.blend == .additive)
                    #expect(frame.draws["L/clip1/mask0"]?.colorRole == .mask)
                    #expect(frame.draws["L/clip1/mask0"]?.clipMaskInverted == true)
                    #expect(frame.operations.contains { operation in
                        if case let .clearColor(view, color) = operation.kind,
                           view.resource == WPEParitySceneResource.fullAlphaMask {
                            return color == WPEClearColor(red: 1, green: 1, blue: 1, alpha: 1)
                        }
                        return false
                    })
                }
            }
        }
    }
}

struct ParitySceneFrameStructureTests {
    @Test func fullFrameCopyOnlyWhenAnEffectReadsIt() {
        let scene = F.scene([F.layer(effects: [F.effect("e1"), F.effect("e2")])])
        let lines = F.lines(scene)
        #expect(!lines.contains("copy backbuffer->_rt_FullFrameBuffer"))
        #expect(lines.last == "draw e2 [\(F.bc0)] translucent rgb mesh")
    }

    @Test func multisampledSceneDrawsIntoMSAATargetAndResolves() {
        let objects = [F.layer(effects: [F.effect("e1", readsFullFrameBuffer: true)])]
        let ms = "_rt_FullFrameBufferMultiSampled"
        let lines = F.lines(F.scene(objects, msaaSamples: 4))
        #expect(lines == [
            "bind \(ms)|\(ms)Depth",
            "clear \(ms) 0.1,0.2,0.3,1.0",
            "clearDepth \(ms)Depth 0.0",
            "bind \(F.bc0)",
            "draw genericimage2 [L/image] normal rgba quad",
            "bind \(ms)|\(ms)Depth",
            "resolve \(ms)->_rt_FullFrameBuffer",
            "draw e1 [\(F.bc0),_rt_FullFrameBuffer] translucent rgb mesh",
            "resolve \(ms)->backbuffer",
        ])
        let single = F.lines(F.scene(objects))
        #expect(!single.contains { $0.contains(ms) || $0.hasPrefix("resolve") })
    }

    @Test func transparentSortingDrawsMembersAfterOrdinaryRootsAndFullscreenMembersLast() {
        var t = F.layer("T", sortKey: 0)
        t.transparentMember = true
        let o = F.layer("O", sortKey: 1)
        // A fullscreen layer without effects draws nothing; its effect pass is its draw.
        var f = F.layer("F", sortKey: 2, effects: [F.effect("fe")])
        f.fullscreen = true
        f.transparentMember = true
        var u = F.layer("U", sortKey: 3)
        u.transparentMember = true
        for (sorting, expected) in [(true, ["O", "T", "U", "F"]), (false, ["T", "O", "F", "U"])] {
            let frame = WPEParitySceneFrameBuilder.build(F.scene([t, o, f, u], transparentSorting: sorting))
            let order = frame.operations.compactMap { operation -> String? in
                guard case .draw = operation.kind else { return nil }
                return frame.draws[operation.pass]?.objectID
            }
            #expect(order == expected, "transparentSorting \(sorting)")
        }
    }
}

struct ParitySceneLayerCompositeTests {
    @Test func ledSourceAndGlobalFlagForceBit4() {
        var led = F.layer(effects: [F.effect("e1")])
        led.ledSource = true
        #expect(F.lines(F.scene([led])).last?.hasPrefix("draw effectpassthrough_4") == true)
        var scene = F.scene([F.layer(effects: [F.effect("e1")])])
        #expect(F.lines(scene).last?.hasPrefix("draw effectpassthrough_4") == false)
        scene.forcesLayerComposite = true
        #expect(F.lines(scene).last?.hasPrefix("draw effectpassthrough_4") == true)
    }

    @Test func effectFBOTargetsDoNotFlip() {
        let blur = WPEParitySceneEffect(id: "blur", passes: [
            WPEParityScenePass(shader: "down", target: "half"),
            WPEParityScenePass(shader: "up", binds: ["half"]),
        ], fbos: [WPEParitySceneFBO(name: "half", width: 256, height: 128)])
        let frame = WPEParitySceneFrameBuilder.build(F.scene([F.layer(effects: [blur])]))
        #expect(Array(F.lines(frame).dropFirst(3)) == [
            "bind \(F.bc0)",
            "draw genericimage2 [L/image] normal rgba quad",
            "bind half_256_128_1",
            "draw down [\(F.bc0)] normal rgba quad",
            F.sceneBind,
            "draw up [\(F.bc0),half_256_128_1] translucent rgb mesh",
        ])
        #expect(frame.resources.first { $0.id == "half_256_128_1" }?.lifetime == .pooled)
    }
}

struct ParitySceneCompositionTests {
    @Test func passthroughWithCopyBackgroundDrawsComposeLayerOverSnapshot() {
        let lines = F.lines(F.scene([F.layer(passthrough: true, copyBackground: true, effects: [F.effect("e1")])]))
        #expect(Array(lines.dropFirst(3)) == [
            "copy backbuffer->_rt_FullFrameBuffer",
            "bind \(F.bc0)",
            "draw composelayer [_rt_FullFrameBuffer] normal rgba quad",
            F.sceneBind,
            "draw e1 [\(F.bc0)] translucent rgb mesh",
        ])
    }

    @Test func childDrawsIntoParentCompositeWithAlphaMax() {
        func scene(copyBackground: Bool) -> WPEParitySceneDescription {
            F.scene([
                F.layer("C", sortKey: 0, parentID: "P"),
                F.layer("P", sortKey: 1, passthrough: true, copyBackground: copyBackground,
                        effects: [F.effect("pe")]),
            ])
        }
        #expect(Array(F.lines(scene(copyBackground: false)).dropFirst(3)) == [
            "copy backbuffer->_rt_FullFrameBuffer",
            "bind \(F.bc0)",
            "clear \(F.bc0) 0.0,0.0,0.0,0.0",
            "bind \(F.bc0)",
            "draw genericimage2 [C/image] translucent+max rgba mesh",
            F.sceneBind,
            "draw pe [\(F.bc0)] translucent rgb mesh",
        ])
        #expect(Array(F.lines(scene(copyBackground: true)).dropFirst(3)) == [
            "copy backbuffer->_rt_FullFrameBuffer",
            "bind \(F.bc0)",
            "draw composelayer [_rt_FullFrameBuffer] normal rgba quad",
            "bind \(F.bc0)",
            "draw genericimage2 [C/image] translucent rgb mesh",
            F.sceneBind,
            "draw pe [\(F.bc0)] translucent rgb mesh",
        ])
    }

    @Test func nestedChildWithEffectsUsesItsOwnPooledPair() {
        let scene = F.scene([
            F.layer("P", passthrough: true, copyBackground: false, effects: [F.effect("pe")]),
            F.layer("C", parentID: "P", effects: [F.effect("ce")]),
        ])
        let frame = WPEParitySceneFrameBuilder.build(scene)
        // P draws its child into bc0, so C's bc0 takes the ancestor count as a suffix.
        #expect(frame.draws["C/albedo"]?.target == "sc.512.256.bc01")
        #expect(frame.draws["C/ce/0"]?.reads == ["sc.512.256.bc01"])
        #expect(frame.draws["C/ce/0"]?.target == WPEResourceID(F.bc0))
        #expect(frame.draws["C/ce/0"]?.alphaMax == true)
        #expect(frame.draws["C/ce/0"]?.writeMask == .rgba)
    }

    @Test func childOfANonPassthroughParentDrawsInTheSceneLoopByItsOwnSortKey() {
        let frame = WPEParitySceneFrameBuilder.build(F.scene([
            F.layer("P", sortKey: 0, effects: [F.effect("pe")]),
            F.layer("X", sortKey: 1),
            F.layer("C", sortKey: 2, parentID: "P"),
        ]))
        #expect(frame.draws["C/albedo"]?.target == "backbuffer")
        #expect(frame.draws["C/albedo"]?.compositeOwnerID == nil)
        #expect(Self.drawOrder(frame) == ["P/albedo", "P/pe/0", "X/albedo", "C/albedo"])
    }

    private static func drawOrder(_ frame: WPEParitySceneFrame) -> [String] {
        frame.operations.compactMap { operation in
            guard case .draw = operation.kind else { return nil }
            return operation.pass.rawValue
        }
    }
}

struct ParitySceneCompileTests {
    @Test func authoredFullscreenEffectKeepsHistoryUntilShaderCoverageIsProven() throws {
        let effect = WPEParitySceneEffect(id: "e", passes: [
            WPEParityScenePass(shader: "authored-discard-or-displaced-vs", target: "history"),
            WPEParityScenePass(shader: "present", binds: ["history"]),
        ], fbos: [WPEParitySceneFBO(name: "history", width: 512, height: 256)])
        let frame = WPEParitySceneFrameBuilder.build(F.scene([F.layer(effects: [effect])]))
        let first = try #require(frame.draws["L/e/0"])
        #expect(first.geometry == .fullscreenQuad && first.blend == .normal && first.writeMask == .rgba)
        let graph = try WPERenderGraphCompiler.compile(resources: frame.resources, operations: frame.operations)
        #expect(graph.encoders.first { $0.attachment(first.target) != nil }?.attachment(first.target)?.load == .load)
        #expect(graph.storage[first.target] == .dedicated)
    }

    @Test func reportSequenceACompilesWithPooledTargets() throws {
        let scene = F.scene([F.layer(effects: [F.effect("e1"), F.effect("e2", readsFullFrameBuffer: true)])])
        let frame = WPEParitySceneFrameBuilder.build(scene)
        let graph = try WPERenderGraphCompiler.compile(resources: frame.resources, operations: frame.operations)
        for id in [WPEParitySceneResource.fullFrameBuffer, WPEResourceID(F.bc0), WPEResourceID(F.bc1)] {
            #expect(graph.resources[id]?.lifetime == .pooled, "\(id)")
        }
        ParityGraphStream.expectPooledStorage(graph)
        #expect(graph.storage[WPEResourceID(F.bc0)] == .dedicated)
        #expect(graph.storage[WPEResourceID(F.bc1)] == .dedicated)
        #expect(graph.storage[WPEParitySceneResource.backbuffer] == .dedicated)
    }
}

struct ParitySceneDocumentConversionTests {
    @Test func modelDrawsItsOpaqueSubMeshesFirstStraightIntoTheDestination() {
        let first = WPEParitySceneMaterialSource(materialPath: "materials/models/a.json")
        let second = WPEParitySceneMaterialSource(materialPath: "materials/models/b.json")
        let meshes = [
            WPEParitySceneModelMesh(material: first, shader: "generic4", blend: .translucent),
            WPEParitySceneModelMesh(material: second, shader: "chroma4", blend: .normal,
                                    materialState: WPEParitySceneMaterialState(alphaWriting: .enabled)),
        ]
        let model = WPEParitySceneObject(id: "M", kind: .model(WPEParitySceneModel(meshes: meshes)), width: 512,
                                         height: 256, colorBlendMode: 5, effects: [F.effect("e1")])
        let frame = WPEParitySceneFrameBuilder.build(F.scene([model]))
        #expect(F.lines(frame) == [F.sceneBind] + F.sceneClear + [
            F.sceneBind, "draw chroma4 [] normal rgba model",
            F.sceneBind, "draw generic4 [] translucent rgb model",
        ])
        #expect(frame.draws["M/mesh0"]?.source == first)
        #expect(frame.draws["M/mesh1"]?.source == second)
        #expect(frame.draws["M/mesh0"]?.depthWrite == false)
        #expect(frame.draws["M/mesh1"]?.depthWrite == true)
    }
}
