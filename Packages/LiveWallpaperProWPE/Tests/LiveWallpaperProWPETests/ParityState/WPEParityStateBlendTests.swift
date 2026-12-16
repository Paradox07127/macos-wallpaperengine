@testable import LiveWallpaperProWPE
import Testing

@Suite("WPE parity D3D11 blend states")
struct WPEParityStateBlendTests {
    private func rt(
        _ enable: Bool,
        _ src: D3D11Blend, _ dst: D3D11Blend, _ op: D3D11BlendOp,
        _ srcA: D3D11Blend, _ dstA: D3D11Blend, _ opA: D3D11BlendOp,
        mask: UInt8
    ) -> WPEParityRenderTargetBlendDesc {
        WPEParityRenderTargetBlendDesc(
            blendEnable: enable,
            srcBlend: src, destBlend: dst, blendOp: op,
            srcBlendAlpha: srcA, destBlendAlpha: dstA, blendOpAlpha: opA,
            renderTargetWriteMask: D3D11ColorWriteMask(rawValue: mask)
        )
    }

    private func desc(a2c: Bool = false, _ rt0: WPEParityRenderTargetBlendDesc) -> WPEParityBlendState {
        WPEParityBlendState(alphaToCoverageEnable: a2c, independentBlendEnable: false, renderTarget0: rt0)
    }

    @Test("Observed blend descriptors")
    func observed() {
        #expect(WPEParityBlendState.wpe(.normal)
            == desc(rt(false, .one, .zero, .add, .one, .zero, .add, mask: 0x7)))
        #expect(WPEParityBlendState.wpe(.normal, modifiers: .writeAlpha)
            == desc(rt(false, .one, .zero, .add, .one, .zero, .add, mask: 0xF)))
        #expect(WPEParityBlendState.wpe(.translucent)
            == desc(rt(true, .srcAlpha, .invSrcAlpha, .add, .srcAlpha, .invSrcAlpha, .add, mask: 0x7)))
        #expect(WPEParityBlendState.wpe(.translucent, modifiers: .writeAlpha)
            == desc(rt(true, .srcAlpha, .invSrcAlpha, .add, .srcAlpha, .invSrcAlpha, .add, mask: 0xF)))
        #expect(WPEParityBlendState.wpe(.additive)
            == desc(rt(true, .srcAlpha, .one, .add, .srcAlpha, .one, .add, mask: 0x7)))
    }

    @Test("Alpha-to-coverage keeps mode 0 factors with blending off")
    func alphaToCoverage() {
        #expect(WPEParityBlendState.wpe(.alphaToCoverage)
            == desc(a2c: true, rt(false, .one, .zero, .add, .one, .zero, .add, mask: 0x7)))
    }

    @Test("Every blend mode has the engine's factors and operations")
    func modes() {
        let expected: [(WPEParityBlendMode, WPEParityRenderTargetBlendDesc)] = [
            (.screen, rt(true, .one, .invSrcColor, .add, .srcAlpha, .invSrcAlpha, .add, mask: 0x7)),
            (.multiply, rt(true, .destColor, .invSrcAlpha, .add, .srcAlpha, .invSrcAlpha, .add, mask: 0x7)),
            (.subtractive, rt(true, .srcAlpha, .one, .revSubtract, .srcAlpha, .invSrcAlpha, .add, mask: 0x7)),
            (.exclusion, rt(true, .invDestColor, .invSrcColor, .add, .srcAlpha, .invSrcAlpha, .add, mask: 0x7)),
            (.lighten, rt(true, .one, .one, .max, .srcAlpha, .invSrcAlpha, .add, mask: 0x7)),
            (.darken, rt(true, .one, .one, .min, .srcAlpha, .invSrcAlpha, .add, mask: 0x7)),
            (.modulate2x, rt(true, .destColor, .srcColor, .add, .srcAlpha, .invSrcAlpha, .add, mask: 0x7)),
            (.negativeTint, rt(true, .invDestColor, .invSrcAlpha, .add, .srcAlpha, .invSrcAlpha, .add, mask: 0x7)),
            (.inverseMultiply, rt(true, .zero, .invSrcColor, .add, .srcAlpha, .invSrcAlpha, .add, mask: 0x7)),
            (.modulatedAdditive, rt(true, .destColor, .one, .add, .srcAlpha, .invSrcAlpha, .add, mask: 0x7)),
            (.translucentRGBA, rt(true, .srcAlpha, .invSrcAlpha, .add, .one, .invSrcAlpha, .add, mask: 0x7)),
            (.alphaOnly, rt(false, .one, .zero, .add, .one, .zero, .add, mask: 0x8)),
        ]
        for (mode, target) in expected {
            #expect(WPEParityBlendState.wpe(mode) == desc(target), "\(mode)")
        }
    }

    @Test("Premultiplied only replaces the colour factors of modes below 4 and the alpha-only mode")
    func premultipliedScope() {
        #expect(WPEParityBlendState.wpe(.screen, modifiers: .premultiplied)
            == desc(rt(true, .one, .invSrcColor, .add, .one, .one, .add, mask: 0x7)))
        #expect(WPEParityBlendState.wpe(.alphaOnly, modifiers: .premultiplied)
            == desc(rt(false, .one, .invSrcAlpha, .add, .one, .one, .add, mask: 0x8)))
    }

    @Test("0x800 clears the write mask after every other modifier")
    func writeNothing() {
        #expect(WPEParityBlendState.wpe(.translucent, modifiers: [.writeAlpha, .writeNothing])
            == desc(rt(true, .srcAlpha, .invSrcAlpha, .add, .srcAlpha, .invSrcAlpha, .add, mask: 0)))
    }

    @Test("Material blending names map case-sensitively to the engine modes")
    func materialNames() {
        let names: [(String?, WPEParityBlendMode)] = [
            ("normal", .normal), ("translucent", .translucent), ("additive", .additive),
            ("alphatocoverage", .alphaToCoverage), ("screen", .screen), ("multiply", .multiply),
            ("subtractive", .subtractive), ("exclusion", .exclusion), ("lighten", .lighten), ("darken", .darken),
            ("modulate2x", .modulate2x), ("negativetint", .negativeTint), ("inversemultiply", .inverseMultiply),
            ("modulatedadditive", .modulatedAdditive), ("translucentrgba", .normal), ("Translucent", .normal),
            (nil, .normal),
        ]
        for (name, mode) in names {
            #expect(WPEParityProgramMaterial.blendMode(name) == mode, "\(name ?? "nil")")
        }
    }

    private func sceneDraw(_ blend: WPEParitySceneBlend, writeMask: WPEParitySceneWriteMask = .rgb,
                           alphaMax: Bool = false, multipliesDestination: Bool = false) -> WPEParitySceneDraw {
        WPEParitySceneDraw(pass: WPEPassIdentity("draw"), objectID: "layer", shader: "flat", reads: [],
                           target: WPEResourceID("_rt_composite"), blend: blend, alphaMax: alphaMax,
                           writeMask: writeMask, geometry: .fullscreenQuad,
                           multipliesDestination: multipliesDestination)
    }

    @Test("Scene draws keep every material blending name through to the runtime blend state")
    func sceneMaterialNames() {
        let expected: [(String, WPEParitySceneBlend, WPEParityBlendState)] = [
            ("normal", .normal, desc(rt(false, .one, .zero, .add, .one, .zero, .add, mask: 0x7))),
            ("translucent", .translucent,
             desc(rt(true, .srcAlpha, .invSrcAlpha, .add, .srcAlpha, .invSrcAlpha, .add, mask: 0x7))),
            ("additive", .additive, desc(rt(true, .srcAlpha, .one, .add, .srcAlpha, .one, .add, mask: 0x7))),
            ("alphatocoverage", .alphaToCoverage,
             desc(a2c: true, rt(false, .one, .zero, .add, .one, .zero, .add, mask: 0x7))),
            ("screen", .screen, desc(rt(true, .one, .invSrcColor, .add, .srcAlpha, .invSrcAlpha, .add, mask: 0x7))),
            ("multiply", .multiply,
             desc(rt(true, .destColor, .invSrcAlpha, .add, .srcAlpha, .invSrcAlpha, .add, mask: 0x7))),
            ("subtractive", .subtractive,
             desc(rt(true, .srcAlpha, .one, .revSubtract, .srcAlpha, .invSrcAlpha, .add, mask: 0x7))),
            ("exclusion", .exclusion,
             desc(rt(true, .invDestColor, .invSrcColor, .add, .srcAlpha, .invSrcAlpha, .add, mask: 0x7))),
            ("lighten", .lighten, desc(rt(true, .one, .one, .max, .srcAlpha, .invSrcAlpha, .add, mask: 0x7))),
            ("darken", .darken, desc(rt(true, .one, .one, .min, .srcAlpha, .invSrcAlpha, .add, mask: 0x7))),
            ("modulate2x", .modulate2x,
             desc(rt(true, .destColor, .srcColor, .add, .srcAlpha, .invSrcAlpha, .add, mask: 0x7))),
            ("negativetint", .negativeTint,
             desc(rt(true, .invDestColor, .invSrcAlpha, .add, .srcAlpha, .invSrcAlpha, .add, mask: 0x7))),
            ("inversemultiply", .inverseMultiply,
             desc(rt(true, .zero, .invSrcColor, .add, .srcAlpha, .invSrcAlpha, .add, mask: 0x7))),
            ("modulatedadditive", .modulatedAdditive,
             desc(rt(true, .destColor, .one, .add, .srcAlpha, .invSrcAlpha, .add, mask: 0x7))),
            ("translucentrgba", .normal, desc(rt(false, .one, .zero, .add, .one, .zero, .add, mask: 0x7))),
            ("alphaonly", .normal, desc(rt(false, .one, .zero, .add, .one, .zero, .add, mask: 0x7))),
        ]
        for (name, blend, state) in expected {
            let scene = WPEParitySceneBlend(material: name)
            #expect(scene == blend, "\(name)")
            #expect(sceneDraw(scene).blendState == state, "\(name)")
        }
    }

    @Test("Scene material blending names differing only in case fall back to normal")
    func sceneMaterialNamesAreCaseSensitive() {
        for name in ["Translucent", "ADDITIVE", "AlphaToCoverage", "Screen", "Multiply", "modulate2X",
                     "NegativeTint", "InverseMultiply", "ModulatedAdditive"] {
            #expect(WPEParitySceneBlend(material: name) == .normal, "\(name)")
        }
    }

    @Test("Every engine blend mode survives the round trip through the scene blend")
    func sceneBlendRoundTrip() {
        for mode in WPEParityBlendMode.allCases {
            #expect(WPEParitySceneBlend(mode).mode == mode, "\(mode)")
        }
    }

    @Test("Scene draw write mask, alpha MAX and destination multiply apply on top of the new modes")
    func sceneDrawModifiers() {
        #expect(sceneDraw(.screen, writeMask: .rgba, alphaMax: true, multipliesDestination: true).blendState
            == desc(rt(true, .destColor, .invSrcColor, .add, .one, .one, .max, mask: 0xF)))
        #expect(sceneDraw(.lighten, alphaMax: true).blendState
            == desc(rt(true, .one, .one, .max, .one, .one, .max, mask: 0xF)))
        #expect(sceneDraw(.subtractive, writeMask: .rgba).blendState
            == desc(rt(true, .srcAlpha, .one, .revSubtract, .srcAlpha, .invSrcAlpha, .add, mask: 0xF)))
        #expect(sceneDraw(.modulatedAdditive, multipliesDestination: true).blendState
            == desc(rt(true, .destColor, .one, .add, .one, .one, .add, mask: 0x7)))
    }

    @Test("Premultiplied: ONE / INV_SRC_ALPHA, alpha ONE / ONE")
    func premultiplied() {
        #expect(WPEParityBlendState.wpe(.translucent, modifiers: .premultiplied)
            == desc(rt(true, .one, .invSrcAlpha, .add, .one, .one, .add, mask: 0x7)))
    }

    @Test("0x20 writes alpha and blends it with MAX over ONE / ONE")
    func alphaMax() {
        #expect(WPEParityBlendState.wpe(.translucent, modifiers: .alphaMax)
            == desc(rt(true, .srcAlpha, .invSrcAlpha, .add, .one, .one, .max, mask: 0xF)))
    }

    @Test("0x40 and 0x80 change the colour op and set alpha ONE / ONE")
    func minMax() {
        #expect(WPEParityBlendState.wpe(.additive, modifiers: .max)
            == desc(rt(true, .srcAlpha, .one, .max, .one, .one, .add, mask: 0x7)))
        #expect(WPEParityBlendState.wpe(.additive, modifiers: .min)
            == desc(rt(true, .srcAlpha, .one, .min, .one, .one, .add, mask: 0x7)))
    }

    @Test("Multiply sets RGB source DEST_COLOR and alpha ONE / ONE")
    func multiply() {
        #expect(WPEParityBlendState.wpe(.translucent, modifiers: .multiply)
            == desc(rt(true, .destColor, .invSrcAlpha, .add, .one, .one, .add, mask: 0x7)))
    }

    @Test("Original sequential modifier writes retain MIN, DEST_COLOR and alpha MAX when combined")
    func combinedModifiers() {
        #expect(WPEParityBlendState.wpe(.translucent, modifiers: [.premultiplied, .alphaMax, .max, .min, .multiply])
            == desc(rt(true, .destColor, .invSrcAlpha, .min, .one, .one, .max, mask: 0xF)))
    }

    @Test("A2C material mode survives model and particle frame production without claiming full coverage")
    func materialDepthAndCoverage() throws {
        #expect(WPEParitySceneBlend(material: "alphatocoverage") == .alphaToCoverage)
        for (mode, writesDepth, authoredDepth) in [(WPEParityBlendMode.normal, true, true),
                                                   (.alphaToCoverage, true, true), (.alphaToCoverage, false, false),
                                                   (.translucent, false, true)] {
            let blend = WPEParitySceneBlend(mode)
            let state = WPEParitySceneMaterialState(depthWrite: authoredDepth)
            let model = WPEParitySceneModel(meshes: [.init(material: nil, shader: "flat", blend: blend, materialState: state)])
            let particleKey = WPEParityParticleDrawKey(objectID: "particle", path: [], renderer: 0)
            let particle = WPEParitySceneParticle(draws: [.init(
                key: particleKey, shader: "flat", source: .flatTexture,
                blend: blend, materialState: state
            )])
            let frame = WPEParitySceneFrameBuilder.build(.init(width: 4, height: 4, msaaSamples: 4, objects: [
                .init(id: "model", kind: .model(model), width: 4, height: 4),
                .init(id: "particle", kind: .particle(particle), width: 4, height: 4),
            ]))
            for pass in [WPEParitySceneModel.pass(objectID: "model", mesh: 0), particleKey.passIdentity] {
                let draw = try #require(frame.draws[pass])
                #expect(draw.blend == blend)
                #expect(draw.depthTest)
                #expect(draw.depthWrite == writesDepth)
                if mode == .alphaToCoverage {
                    let operation = try #require(frame.operations.first { operation in
                        guard operation.pass == pass else { return false }
                        if case .draw = operation.kind {
                            return true
                        }
                        return false
                    })
                    guard case let .draw(coverage) = operation.kind else {
                        Issue.record("Expected the model or particle draw operation")
                        return
                    }
                    #expect(coverage.readsDestination)
                    #expect(!coverage.overwritesTargets)
                }
            }
        }
    }

    @Test("Modifier and enum raw values match the engine and d3d11.h")
    func rawValues() {
        #expect(WPEParityBlendModifiers.writeAlpha.rawValue == 0x10)
        #expect(WPEParityBlendModifiers.alphaMax.rawValue == 0x20)
        #expect(WPEParityBlendModifiers.max.rawValue == 0x40)
        #expect(WPEParityBlendModifiers.min.rawValue == 0x80)
        #expect(WPEParityBlendModifiers.premultiplied.rawValue == 0x100)
        #expect(WPEParityBlendModifiers.multiply.rawValue == 0x200)
        #expect(WPEParityBlendModifiers.writeNothing.rawValue == 0x800)
        #expect(WPEParityBlendMode.allCases.map(\.rawValue) == Array(0 ... 15))
        #expect(D3D11Blend.invSrcAlpha.rawValue == 6)
        #expect(D3D11Blend.destColor.rawValue == 9)
        #expect(D3D11BlendOp.max.rawValue == 5)
    }
}
