/// Emits WPE's RenderScene (140183550) up to the end of the object loop: scene clear, image layers and their effect
/// chains, and the MSAA resolve. Bloom, mip-mapped/HDR copies, ccsimple, fade and present are not part of it.
public enum WPEParitySceneFrameBuilder {
    /// The scene stays logical: Mac callers supply the physical backbuffer separately, and
    /// `pixelScale` converts raw authored FBO fit values.
    public static func build(_ scene: WPEParitySceneDescription,
                             physicalBackbufferSize: SIMD2<Int>? = nil,
                             physicalCanvasSize: @escaping @Sendable (SIMD2<Int>) -> SIMD2<Int> = { $0 },
                             pixelScale: Double = 1) -> WPEParitySceneFrame {
        var emitter = WPEParitySceneEmitter(scene, physicalBackbufferSize: physicalBackbufferSize,
                                            physicalCanvasSize: physicalCanvasSize, pixelScale: pixelScale)
        emitter.renderScene()
        // A composite pair is registered up front, but WPE creates only min(2, bit4 + n) (1401ea500.c:113-126).
        let used = emitter.scriptClearResources.union(emitter.operations.flatMap(\.kind.resources) + emitter.particleBlocks.flatMap {
            [$0.color, $0.snapshotSource, Resource.fullFrameBuffer] + [$0.depth].compactMap(\.self)
        })
        // Whole-texture copies (a particle snapshot's too), resolves and swaps need equal extents on both sides.
        let pinned = Set(emitter.operations.flatMap(\.kind.extentBound) + emitter.particleBlocks.map(\.snapshotSource))
        var logicalSizes: [WPEResourceID: SIMD2<Int>] = [:]
        let resources = emitter.resources.values.filter { used.contains($0.id) }.map { resource in
            guard let factor = emitter.offscreenScales[resource.id], !pinned.contains(resource.id) else { return resource }
            let scaled = resource.offscreenScaled(by: factor)
            if scaled != resource {
                logicalSizes[resource.id] = SIMD2(resource.width, resource.height)
            }
            return scaled
        }
        return WPEParitySceneFrame(operations: emitter.operations, resources: resources.sorted { $0.id < $1.id },
                                   draws: emitter.draws, samplers: emitter.samplers, diagnostics: scene.diagnostics,
                                   owners: emitter.owners, particleBlocks: emitter.particleBlocks,
                                   logicalSizes: logicalSizes, volumetricGroups: emitter.volumetricGroups)
    }
}

private typealias Resource = WPEParitySceneResource

private struct WPEParitySceneDestination {
    let color: WPEResourceID
    let depth: WPEResourceID?
    let alphaMax: Bool
    /// The layer whose composite `color` is; nil for the scene.
    let compositeOwnerID: String?
    /// Last ancestor that actually replaced V/P; fullscreen composites inherit their caller's camera.
    let cameraOwnerID: String?
    /// Top level writes RGB only; a parent composite gets RGBA once any ancestor counted R+0x1c9.
    var writeMask: WPEParitySceneWriteMask {
        alphaMax ? .rgba : .rgb
    }

    /// A material pass's `alphawriting` overrides the destination's mask.
    func writeMask(_ state: WPEParitySceneMaterialState) -> WPEParitySceneWriteMask {
        switch state.alphaWriting {
        case .inherit: writeMask
        case .enabled: .rgba
        case .disabled: .rgb
        }
    }
}

private struct WPEParitySceneEmitter {
    let scene: WPEParitySceneDescription
    let physicalBackbufferSize: SIMD2<Int>
    let physicalCanvasSize: @Sendable (SIMD2<Int>) -> SIMD2<Int>
    let roots: [WPEParitySceneObject]
    let childrenByParent: [String: [WPEParitySceneObject]]
    let sceneColor: WPEResourceID
    let sceneDepth: WPEResourceID
    /// 1401ea500.c:110-112: HDR frames (Main+0x128 bit13) give the layer composites a half-float format.
    let compositeFormat: String
    var operations: [WPERenderOperation] = []
    var resources: [WPEResourceID: WPELogicalResource] = [:]
    var draws: [WPEPassIdentity: WPEParitySceneDraw] = [:]
    var samplers: [WPEResourceID: WPEParitySceneSampler] = [:]
    var owners: [WPEPassIdentity: String] = [:]
    var particleBlocks: [WPEParityParticleBlock] = []
    var scriptClearResources: Set<WPEResourceID> = []
    /// The factor the offscreen scale tier applies to each registered resource it may shrink.
    var offscreenScales: [WPEResourceID: Double] = [:]
    private var sceneDepthResolved = false
    private var sceneDepthWritten = false
    private var boundDepth: WPEResourceID?
    private var volumetricsDepth = Resource.fullDepthBuffer
    private var prepassed: Set<WPEPassIdentity> = []
    private var ssaoRan = false
    private var reflectionRendered = false
    private var volumetricsPending = false
    private var volumetricsGroups = 0
    private var volumetricsMembers: [String] = []
    var volumetricGroups: [WPEPassIdentity: [String]] = [:]
    /// The object being rendered; children nest inside their parent's.
    private var owner: String?
    /// Each `_rt_imageLayerComposite_<id>_a` the scene has and the layer it belongs to, so a draw of another layer
    /// may name it in its reads before the owner renders.
    private let layerComposites: [WPEResourceID: WPEParitySceneObject]

    init(_ logicalScene: WPEParitySceneDescription, physicalBackbufferSize: SIMD2<Int>?,
         physicalCanvasSize: @escaping @Sendable (SIMD2<Int>) -> SIMD2<Int>, pixelScale: Double) {
        // Each build starts from the logical description. Only FBO declaration copies become physical here;
        // object geometry, text and camera extents stay logical, including repeated relayout/replan builds.
        var scene = logicalScene
        for object in scene.objects.indices {
            for effect in scene.objects[object].effects.indices {
                for index in scene.objects[object].effects[effect].fbos.indices {
                    let fbo = scene.objects[object].effects[effect].fbos[index]
                    let layer = fbo.sizing?.layerSize ?? SIMD2(scene.objects[object].width, scene.objects[object].height)
                    scene.objects[object].effects[effect].fbos[index] = fbo.resized(
                        layerWidth: layer.x, layerHeight: layer.y,
                        physicalCanvasSize: physicalCanvasSize, pixelScale: pixelScale
                    )
                }
            }
        }
        self.scene = scene
        self.physicalCanvasSize = physicalCanvasSize
        self.physicalBackbufferSize = physicalBackbufferSize ?? physicalCanvasSize(SIMD2(scene.width, scene.height))
        let byID = Dictionary(scene.objects.map { ($0.id, $0) }) { first, _ in first }
        // 14018aac0.c:42-81 stable sort on obj+0x124.
        let ordered = scene.objects.enumerated()
            .sorted { ($0.element.sortKey, $0.offset) < ($1.element.sortKey, $1.offset) }
            .map(\.element)
        var roots: [WPEParitySceneObject] = []
        var children: [String: [WPEParitySceneObject]] = [:]
        for object in ordered {
            if let parent = object.parentID, byID[parent] != nil {
                children[parent, default: []].append(object)
            }
            // 1401dd9a0.c:14-45, 14018aac0.c:184: the scene loop skips only objects below a passthrough ancestor.
            var ancestor = object.parentID.flatMap { byID[$0] }
            var seen: Set<String> = []
            while let current = ancestor, !current.passthrough, seen.insert(current.id).inserted {
                ancestor = current.parentID.flatMap { byID[$0] }
            }
            if ancestor?.passthrough != true {
                roots.append(object)
            }
        }
        // 14018aac0.c:169-221: non-members first, then the member vector, whose fullscreen key −Inf sorts last.
        if scene.transparentSorting {
            let members = roots.filter(\.transparentMember)
            let rank = Dictionary(scene.transparentOrder.enumerated().map { ($1, $0) }) { first, _ in first }
            let sortedMembers = scene.transparentOrder.isEmpty
                ? members.filter { !$0.fullscreen } + members.filter(\.fullscreen)
                : members.enumerated().sorted {
                    (rank[$0.element.id] ?? .max, $0.offset) < (rank[$1.element.id] ?? .max, $1.offset)
                }.map(\.element)
            self.roots = roots.filter { !$0.transparentMember } + sortedMembers
        } else {
            self.roots = roots
        }
        childrenByParent = children
        var layerComposites: [WPEResourceID: WPEParitySceneObject] = [:]
        for object in scene.objects where object.hasLayerComposite(scene) {
            layerComposites[Resource.layerCompositeA(object.id)] = object
        }
        self.layerComposites = layerComposites

        let multisampled = scene.msaaSamples > 1
        sceneColor = multisampled ? Resource.multisampled : Resource.backbuffer
        sceneDepth = multisampled ? Resource.multisampledDepth : Resource.backbufferDepth
        let format = scene.backbufferFormat
        compositeFormat = format == "rgba16float" ? format : Resource.colorFormat
        let bootstrap = scene.clearEnabled ? nil : WPEClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        register(Resource.backbuffer, scene.width, scene.height, format: format, lifetime: .output, initialClear: bootstrap)
        register(Resource.backbufferDepth, scene.width, scene.height, format: Resource.depthFormat)
        register(Resource.fullFrameBuffer, scene.width, scene.height, format: format)
        if multisampled {
            register(Resource.multisampled, scene.width, scene.height, format: format, samples: scene.msaaSamples,
                     initialClear: bootstrap)
            register(Resource.multisampledDepth, scene.width, scene.height, format: Resource.depthFormat,
                     samples: scene.msaaSamples)
        }
        // Register swap resources even when only the other side is sampled in a material. Their contents and
        // logical-to-physical identity survive frames; execution, rather than elapsed frame count, exchanges them.
        for object in scene.objects {
            for effect in object.effects {
                for fbo in effect.fbos {
                    guard fbo.swapPartner != nil || fbo.scriptClearable else { continue }
                    if fbo.scriptClearable {
                        scriptClearResources.insert(Self.fboID(object, effect, fbo.name))
                    }
                    registerFBO(fbo, object: object, effect: effect, lifetime: .persistent)
                }
            }
        }
    }

    mutating func renderScene() {
        if scene.shadowAtlas {
            renderShadowCasters()
        }
        renderReflection()
        let pass: WPEPassIdentity = "scene"
        emit(pass, .setTargets(color: [WPETextureView(sceneColor)], depth: WPETextureView(sceneDepth)))
        if scene.clearEnabled {
            let color = scene.clearColor
            emit(pass, .clearColor(WPETextureView(sceneColor),
                                   WPEClearColor(red: color.x, green: color.y, blue: color.z, alpha: 1)))
            emit(pass, .clearDepth(WPETextureView(sceneDepth), depth: 0))
        }
        renderSSAO(occluders: ssaoOccluders())
        let top = WPEParitySceneDestination(color: sceneColor, depth: sceneDepth, alphaMax: false,
                                            compositeOwnerID: nil, cameraOwnerID: nil)
        let softBlends = roots.contains { $0.visible && readsSceneDepth($0) }
        var lights = scene.volumetricsQuality == 0 ? [] : scene.volumetricLights.sorted { $0.sortKey < $1.sortKey }[...]
        for object in roots {
            while let light = lights.first, light.sortKey < object.sortKey {
                renderVolumetrics(light, sceneDepthReaders: softBlends)
                lights.removeFirst()
            }
            if volumetricsPending, object.visible {
                composeVolumetrics()
            }
            if softBlends, scene.transparentSorting ? object.transparentMember : object.visible && readsSceneDepth(object) {
                resolveSceneDepth()
            }
            render(object, into: top, ancestors: [])
        }
        for light in lights {
            renderVolumetrics(light, sceneDepthReaders: softBlends)
        }
        if volumetricsPending {
            composeVolumetrics()
        }
        if softBlends {
            resolveSceneDepth()
        }
        if sceneColor != Resource.backbuffer {
            emit("scene.resolve", .resolve(source: sceneColor, destination: Resource.backbuffer))
        }
    }

    private func readsSceneDepth(_ object: WPEParitySceneObject) -> Bool {
        func reads(_ material: WPEParitySceneMaterialSource?) -> Bool {
            material.flatMap { object.materialFrameReads[$0.materialPath] }?.contains(Resource.fullDepthBuffer) == true
        }
        return switch object.kind {
        case let .particle(particle): particle.draws.contains(where: \.readsSceneDepth)
        case let .model(model): model.meshes.contains { reads($0.material) }
        default: reads(object.material)
        }
    }

    private func ssaoOccluders() -> [(object: WPEParitySceneObject, mesh: Int, model: WPEParitySceneModelMesh)] {
        guard scene.ssaoQuality > 1 else { return [] }
        let excluded: Set<WPEResourceID> = [Resource.fullFrameBuffer, Resource.fullDepthBuffer, "_rt_MipMappedFrameBuffer"]
        return roots.filter(\.visible).flatMap { object in
            guard case let .model(model) = object.kind else { return [] as [(WPEParitySceneObject, Int, WPEParitySceneModelMesh)] }
            return model.meshes.enumerated().compactMap { index, mesh in
                guard let material = mesh.material, mesh.blend.permitsDepthWrite, mesh.materialState.depthWrite,
                      excluded.isDisjoint(with: object.materialFrameReads[material.materialPath] ?? []) else { return nil }
                return (object, index, mesh)
            }
        }
    }

    private mutating func renderSSAO(occluders: [(object: WPEParitySceneObject, mesh: Int, model: WPEParitySceneModelMesh)]) {
        guard !occluders.isEmpty else { return }
        let quality = scene.ssaoQuality
        let normals = quality > 3
        if normals {
            register(Resource.ssaoNormals, scene.width, scene.height, format: Resource.ssaoNormalsFormat,
                     samples: scene.msaaSamples)
            bind("ssao.normals", Resource.ssaoNormals, depth: sceneDepth)
            emit("ssao.normals", .clearColor(WPETextureView(Resource.ssaoNormals),
                                             WPEClearColor(red: 0, green: 0, blue: 0, alpha: 0)))
        }
        for (object, index, mesh) in occluders {
            owner = object.id
            defer { owner = nil }
            let identity = WPEParitySceneModel.depthPass(objectID: object.id, mesh: index)
            let target = normals ? Resource.ssaoNormals : sceneColor
            var combos = ["CAMERADEPTH": mesh.blend == .alphaToCoverage ? 2 : 1]
            if normals {
                combos["CAMERADEPTHNORMALS"] = 1
            }
            combos.merge(mesh.material?.combos ?? [:]) { _, new in new }
            bind(identity, target, depth: sceneDepth)
            draw(WPEParitySceneDraw(pass: identity, objectID: object.id, shader: mesh.shader,
                                    source: .init(materialPath: "materials/util/shadowcaster.json", combos: combos,
                                                  shader: mesh.shader),
                                    reads: [], target: target, blend: mesh.blend, writeMask: normals ? .rgba : .none,
                                    geometry: .modelMesh, depthTest: true, depthWrite: true,
                                    cullsBackFaces: mesh.materialState.cullsBackFaces))
            prepassed.insert(WPEParitySceneModel.pass(objectID: object.id, mesh: index))
        }
        resolveSceneDepth()
        let grid = Resource.ssaoGrid(viewport: physicalBackbufferSize, quality: quality)
        for id in [Resource.ssaoRaw, Resource.ssao] {
            register(id, grid.size.x, grid.size.y, format: Resource.ssaoFormat, physical: true)
        }
        let material = "materials/util/ssao.json"
        let rawReads = [Resource.fullDepthBuffer] + (normals ? [Resource.ssaoNormals] : [])
        bind("ssao.raw", Resource.ssaoRaw, depth: nil)
        draw(WPEParitySceneDraw(pass: "ssao.raw", objectID: "", shader: "ssao",
                                source: .init(materialPath: material, combos: ["SSAOQUALITY": Int(quality)],
                                              textures: Dictionary(uniqueKeysWithValues: rawReads.enumerated().map {
                                                  ($0.offset, $0.element.rawValue)
                                              })),
                                reads: rawReads, target: Resource.ssaoRaw, blend: .normal, writeMask: .rgba,
                                geometry: .fullscreenQuad))
        bind("ssao.blur", Resource.ssao, depth: nil)
        draw(WPEParitySceneDraw(pass: "ssao.blur", objectID: "", shader: "ssao",
                                source: .init(materialPath: material, combos: ["SSAOBLUR": 1],
                                              textures: [0: Resource.ssaoRaw.rawValue]),
                                reads: [Resource.ssaoRaw], target: Resource.ssao, blend: .normal, writeMask: .rgba,
                                geometry: .fullscreenQuad))
        ssaoRan = true
    }

    private mutating func resolveSceneDepth() {
        guard !sceneDepthResolved else { return }
        sceneDepthResolved = true
        sceneDepthWritten = false
        register(Resource.fullDepthBuffer, scene.width, scene.height, format: Resource.depthFormat)
        emit("scene.depth", sceneDepth == Resource.backbufferDepth
            ? .copy(source: sceneDepth, destination: Resource.fullDepthBuffer)
            : .resolve(source: sceneDepth, destination: Resource.fullDepthBuffer))
    }

    private mutating func renderVolumetrics(_ light: WPEParitySceneVolumetricLight, sceneDepthReaders: Bool) {
        let quality = scene.volumetricsQuality
        let size = WPEParityVolumetrics.bufferSize(viewport: physicalBackbufferSize, quality: quality)
        let buffer = Resource.volumetricsLightBuffer
        register(buffer, size.x, size.y, format: WPEParityVolumetrics.lightBufferFormat, physical: true)
        if WPEParityVolumetrics.blur(quality: quality) != .none {
            register(Resource.volumetricsLightBufferB, size.x, size.y, format: WPEParityVolumetrics.lightBufferFormat,
                     physical: true)
        }
        if !volumetricsPending {
            if !sceneDepthResolved {
                volumetricGroups["scene.depth"] = []
            }
            resolveSceneDepth()
            if sceneDepthWritten {
                sceneDepthWritten = false
                volumetricsDepth = sceneDepthReaders ? WPEResourceID("_rt_volumetricsBack") : Resource.fullDepthBuffer
                register(volumetricsDepth, physicalBackbufferSize.x, physicalBackbufferSize.y, format: Resource.depthFormat,
                         physical: true)
                let identity = WPEPassIdentity("volumetrics/group\(volumetricsGroups)/depth")
                volumetricGroups[identity] = []
                emit(identity, sceneDepth == Resource.backbufferDepth
                    ? .copy(source: sceneDepth, destination: volumetricsDepth)
                    : .resolve(source: sceneDepth, destination: volumetricsDepth))
            }
        }
        volumetricsMembers.append(light.id)
        let depth = volumetricsDepth
        samplers[depth] = WPEParitySceneSampler(filter: .point, address: .clamp)
        var reads = [depth]
        var textures = [1: depth.rawValue]
        if light.castsShadow {
            reads.insert(Resource.shadowAtlas, at: 0)
            textures[0] = Resource.shadowAtlas.rawValue
        }
        if let cookie = light.cookie {
            textures[2] = cookie
        }
        if let shape = light.shape {
            let single = Resource.volumetricsSingle
            register(single, size.x, size.y, format: Resource.depthFormat, physical: true)
            emit(light.backPass, .setTargets(color: [], depth: WPETextureView(single)))
            emit(light.backPass, .clearDepth(WPETextureView(single), depth: 0))
            draw(WPEParitySceneDraw(pass: light.backPass, objectID: "", shader: "volumetricsback",
                                    source: .init(materialPath: "materials/util/volumetrics_back.json"), reads: [],
                                    target: single, blend: .normal, writeMask: .rgb,
                                    geometry: .lightVolume(shape, back: true), depthTest: true, depthWrite: true))
            reads.append(single)
            textures[3] = single.rawValue
        }
        bind(light.fullscreenPass, buffer, depth: nil)
        if !volumetricsPending {
            volumetricsPending = true
            emit(light.fullscreenPass, .clearColor(WPETextureView(buffer), WPEClearColor(red: 0, green: 0, blue: 0, alpha: 0)))
        }
        guard let shape = light.shape else {
            return draw(WPEParitySceneDraw(pass: light.fullscreenPass, objectID: "", shader: "volumetricsdirectional",
                                           source: .init(materialPath: "materials/util/volumetrics_directional.json",
                                                         combos: light.combos, textures: textures),
                                           reads: reads, target: buffer, blend: .additive, writeMask: .rgb,
                                           geometry: .fullscreenQuad))
        }
        draw(WPEParitySceneDraw(pass: light.fullscreenPass, objectID: "", shader: "volumetricsfront",
                                source: .init(materialPath: "materials/util/volumetrics_fullscreen.json",
                                              combos: light.combos, textures: textures),
                                reads: reads, target: buffer, blend: .additive, writeMask: .rgb, geometry: .fullscreenQuad))
        bind(light.frontPass, buffer, depth: nil)
        draw(WPEParitySceneDraw(pass: light.frontPass, objectID: "", shader: "volumetricsfront",
                                source: .init(materialPath: "materials/util/volumetrics_front.json",
                                              combos: light.combos, textures: textures),
                                reads: reads, target: buffer, blend: .additive, writeMask: .rgb,
                                geometry: .lightVolume(shape, back: false), cullsBackFaces: true))
    }

    private mutating func composeVolumetrics() {
        volumetricsPending = false
        let quality = scene.volumetricsQuality
        let (buffer, other, depth) = (Resource.volumetricsLightBuffer, Resource.volumetricsLightBufferB, volumetricsDepth)
        let prefix = "volumetrics/group\(volumetricsGroups)"
        volumetricsGroups += 1
        let members = volumetricsMembers
        volumetricsMembers = []
        let depthCopy = WPEPassIdentity("\(prefix)/depth")
        if volumetricGroups[depthCopy] != nil {
            volumetricGroups[depthCopy] = members
        }
        if volumetricGroups["scene.depth"] == [] {
            volumetricGroups["scene.depth"] = members
        }
        var result = buffer
        func blur(_ name: String, _ material: String, from source: [WPEResourceID], into target: WPEResourceID) {
            let identity = WPEPassIdentity("\(prefix)/\(name)")
            volumetricGroups[identity] = members
            bind(identity, target, depth: nil)
            draw(WPEParitySceneDraw(pass: identity, objectID: "", shader: "blur_k3",
                                    source: .init(materialPath: "materials/util/\(material).json",
                                                  textures: Dictionary(uniqueKeysWithValues: source.enumerated().map {
                                                      ($0.offset, $0.element.rawValue)
                                                  })),
                                    reads: source, target: target, blend: .normal, writeMask: .rgb,
                                    geometry: .fullscreenQuad))
        }
        switch WPEParityVolumetrics.blur(quality: quality) {
        case .separable:
            blur("blur_h", "volumetrics_blur_h", from: [buffer], into: other)
            blur("blur_v", "volumetrics_blur_v", from: [other], into: buffer)
        case .depthAware:
            blur("blur", "volumetrics_blur_depthaware", from: [buffer, depth], into: other)
            result = other
        case .none:
            break
        }
        let identity = WPEPassIdentity("\(prefix)/combine")
        volumetricGroups[identity] = members
        bind(identity, sceneColor, depth: sceneDepth)
        draw(WPEParitySceneDraw(pass: identity, objectID: "", shader: "volumetricscombine",
                                source: .init(materialPath: "materials/util/volumetrics_combine.json",
                                              combos: ["DEPTHAWARE": quality > 1 ? 1 : 0],
                                              textures: [0: result.rawValue, 1: depth.rawValue]),
                                reads: [result, depth], target: sceneColor, blend: .translucent, writeMask: .rgb,
                                geometry: .fullscreenQuad))
    }

    private mutating func renderShadowCasters() {
        let atlas = WPETextureView(Resource.shadowAtlas)
        register(Resource.shadowAtlas, 2, 2, format: Resource.depthFormat, lifetime: .imported)
        emit("shadow", .setTargets(color: [], depth: atlas))
        emit("shadow", .clearDepth(atlas, depth: 0))
        for object in roots where object.visible {
            guard case let .model(model) = object.kind, model.castsShadow else { continue }
            owner = object.id
            defer { owner = nil }
            for (index, mesh) in model.meshes.enumerated() {
                guard let caster = mesh.shadowCaster else { continue }
                let identity = WPEParitySceneModel.shadowPass(objectID: object.id, mesh: index)
                emit(identity, .setTargets(color: [], depth: atlas))
                draw(WPEParitySceneDraw(pass: identity, objectID: object.id, shader: caster.shader ?? "shadowcaster",
                                        source: caster, reads: [], target: Resource.shadowAtlas,
                                        blend: mesh.blend == .alphaToCoverage ? .alphaToCoverage : .normal,
                                        writeMask: .rgba, geometry: .modelMesh, depthTest: true, depthWrite: true))
            }
        }
    }

    private mutating func renderReflection() {
        func readsReflection(_ object: WPEParitySceneObject) -> Bool {
            object.materialFrameReads.values.contains { $0.contains(Resource.reflection) }
        }
        let models = roots.filter { object in
            if case .model = object.kind { object.visible } else { false }
        }
        guard models.contains(where: readsReflection) else { return }
        reflectionRendered = true
        let (color, depth) = (Resource.reflection, Resource.reflectionDepth)
        register(color, physicalBackbufferSize.x, physicalBackbufferSize.y, format: Resource.colorFormat, physical: true)
        register(depth, physicalBackbufferSize.x, physicalBackbufferSize.y, format: Resource.depthFormat, physical: true)
        let pass: WPEPassIdentity = "reflection"
        emit(pass, .setTargets(color: [WPETextureView(color)], depth: WPETextureView(depth)))
        let clear = scene.clearColor
        emit(pass, .clearColor(WPETextureView(color), WPEClearColor(red: clear.x, green: clear.y, blue: clear.z, alpha: 1)))
        emit(pass, .clearDepth(WPETextureView(depth), depth: 0))
        let destination = WPEParitySceneDestination(color: color, depth: depth, alphaMax: false, compositeOwnerID: nil,
                                                    cameraOwnerID: nil)
        for object in models where !readsReflection(object) {
            guard case let .model(model) = object.kind, model.reflected else { continue }
            owner = object.id
            renderModel(object, model, into: destination, pass: WPEParitySceneModel.reflectionPass)
        }
        owner = nil
    }

    /// 1401e8aa0. `ancestors` are the composites the enclosing layers draw their children into.
    private mutating func render(_ object: WPEParitySceneObject, into destination: WPEParitySceneDestination,
                                 ancestors: [WPEResourceID]) {
        // 1401e8aa0.c:90-100 with 1401ea2d0: a dependency target renders while hidden, without its scene draw.
        guard object.visible || object.dependencyTarget else { return }
        let enclosing = owner
        owner = object.dependencyTarget ? nil : object.id
        defer { owner = enclosing }
        let children = childrenByParent[object.id] ?? []
        // 1401ecb20.c:150-163, 1401eca70.c:10-17: inside a container a non-passthrough's children follow it
        // depth-first into the same target; at top level they are roots of the scene loop.
        defer {
            if !object.passthrough, destination.compositeOwnerID != nil {
                for child in children {
                    render(child, into: destination, ancestors: ancestors)
                }
            }
        }
        if case let .shape(shape) = object.kind {
            return renderShape(object, shape, into: destination)
        }
        if case let .particle(particle) = object.kind {
            return renderParticles(object, particle, into: destination)
        }
        // FUN_1402222a0: a model draws into the bound target with no composite and no effects.
        if case let .model(model) = object.kind {
            return renderModel(object, model, into: destination)
        }
        let effects = object.effects.filter(\.enabled)
        let lastPass = (effects.count - 1, effects.last?.passes.lastIndex { $0.kind == .draw } ?? -1)
        let n = effects.count + effects.reduce(0) { $0 + $1.passes.count(where: \.compose) }
        let ownBit4 = object.requiresLayerComposite || scene.forcesLayerComposite
        let bit4 = object.hasLayerComposite(scene)
        let clearsAlpha = if case let .text(text) = object.kind, n > 0, !text.object.opaqueBackground,
                             text.object.pathTextTarget(effectCount: text.effectCount) == nil {
            true
        } else {
            false
        }

        // 1401e8aa0.c:169-176; a copybackground composelayer and a text FBO's clearalpha sample the snapshot too.
        if ownBit4 || !children.isEmpty || (object.passthrough && object.copyBackground) || clearsAlpha {
            snapshot(WPEPassIdentity("\(object.id)/snapshot"))
        }
        // 1401e8aa0.c:186-257: without an effect or bit4 a passthrough still draws its children into composite 0.
        let composesChildren: Bool = if case .text = object.kind {
            false
        } else {
            n == 0 && !bit4 && object.passthrough && !object.fullscreen && !children.isEmpty
        }
        guard n > 0 || bit4 || composesChildren else {
            return renderWithoutComposite(object, children: children, into: destination, ancestors: ancestors)
        }

        let physical = compositePhysicalSize(object)
        let sampler = object.compositeSampler
        let composites = (0 ..< 2).map { index in
            bit4 && index == 0 ? Resource.layerCompositeA(object.id)
                : Resource.pooledComposite(width: physical.x, height: physical.y, sampler: sampler, index: index,
                                           ancestors: ancestors)
        }
        for composite in composites {
            registerComposite(composite, of: object)
        }
        // 1401e8aa0.c:476-487: the last reader always lands on composites[0].
        var current = bit4 ? n % 2 : max(n - 1, 0) % 2
        fillComposite(object, composites[current], clearCameraOwnerID: destination.cameraOwnerID)
        let childDestination = WPEParitySceneDestination(color: composites[current], depth: nil,
                                                         alphaMax: destination.alphaMax || !object.copyBackground,
                                                         compositeOwnerID: object.id,
                                                         cameraOwnerID: object.fullscreen ? destination.cameraOwnerID : object.id)
        // 140207b50.c:443-458: only a passthrough fills its composite with its children.
        for child in children where object.passthrough {
            render(child, into: childDestination, ancestors: ancestors + [composites[current]])
        }

        // 1401e7170.c:719-751: effect+0x144, the last draw pass, takes the layer mesh, blend and mask.
        let finalPass = bit4 ? nil : effects.last?.passes.lastIndex { $0.kind == .draw }
        var flips = 0
        for (effectIndex, effect) in effects.enumerated() {
            for fbo in effect.fbos {
                registerFBO(fbo, object: object, effect: effect)
            }
            let scoped = swapResources(object, effect)
            if !scoped.isEmpty {
                emit(WPEPassIdentity("\(object.id)/\(effect.id)/bindings.begin"),
                     .resourceScope(scope: .effect(objectID: object.id, effectID: effect.id), resources: scoped))
            }
            let readsFullFrame = effect.passes.contains(where: \.readsFullFrameBuffer)
            for (passIndex, pass) in effect.passes.enumerated() {
                let identity = WPEPassIdentity("\(object.id)/\(effect.id)/\(passIndex)")
                // 1401e8aa0.c:805-809: after N−1 flips the loop breaks; the rest of the last effect runs with the
                // layer's matrices and no composite target bound (:951-997, :1052-1075).
                let lastSegment = !bit4 && flips == n - 1
                func fbo(_ name: String) -> WPEResourceID {
                    Self.fboID(object, effect, name)
                }
                if case let .swap(first, second) = pass.kind {
                    emit(identity, .swapResources(first: fbo(first), second: fbo(second)))
                    continue
                }
                if case let .copy(source) = pass.kind {
                    emit(identity, .copy(source: source.map(fbo) ?? composites[current],
                                         destination: pass.target.map(fbo) ?? composites[current]))
                    continue
                }
                let target: WPEResourceID
                var depth: WPEResourceID?
                var blend = pass.blend
                var materialState = pass.materialState
                var alphaMax = false
                var compositeOwnerID: String?
                var mask = WPEParitySceneWriteMask.rgba
                var geometry = WPEParitySceneDraw.Geometry.fullscreenQuad
                if lastSegment {
                    compositeOwnerID = destination.compositeOwnerID
                }
                if let name = pass.target {
                    target = fbo(name)
                } else if lastSegment {
                    target = destination.color
                    depth = destination.depth
                    alphaMax = destination.alphaMax
                } else {
                    target = composites[current ^ 1]
                }
                if lastSegment, passIndex == finalPass {
                    blend = object.blend
                    // Image virtual +0x108 (140209160) copies only blend/depth from the albedo material;
                    // culling stays with this effect material. Text's 140258580 forces translucent instead.
                    if case .text = object.kind {
                        blend = .translucent
                        materialState.depthTest = object.materialState.depthTest
                    } else {
                        materialState.depthTest = object.materialState.depthTest
                        materialState.depthWrite = object.materialState.depthWrite
                    }
                    mask = destination.writeMask
                    if !object.fullscreen {
                        geometry = object.layerGeometry
                    }
                }
                bind(identity, target, depth: depth)
                if passIndex == 0, readsFullFrame {
                    snapshot(WPEPassIdentity("\(object.id)/\(effect.id)/snapshot"))
                }
                let reads = [composites[current]] + pass.binds.map(fbo)
                    + (pass.readsFullFrameBuffer ? [Resource.fullFrameBuffer] : []) + frameReads(pass.frameReads)
                draw(WPEParitySceneDraw(pass: identity, objectID: object.id, effectID: effect.id,
                                        passIndex: passIndex, shader: pass.shader, source: pass.source, reads: reads,
                                        target: target, blend: blend, alphaMax: alphaMax,
                                        compositeOwnerID: compositeOwnerID, writeMask: mask, geometry: geometry,
                                        depthTest: materialState.depthTest,
                                        depthWrite: materialState.depthWrite && blend.permitsDepthWrite,
                                        cullsBackFaces: materialState.cullsBackFaces,
                                        layerMatrices: lastSegment && !object.fullscreen && geometry == .fullscreenQuad,
                                        fullscreenLayer: lastSegment && object.fullscreen))
                if pass.compose, (effectIndex, passIndex) != lastPass {
                    current ^= 1
                    flips += 1
                }
            }
            if !scoped.isEmpty {
                emit(WPEPassIdentity("\(object.id)/\(effect.id)/bindings.end"),
                     .resourceScope(scope: .frame, resources: scoped))
            }
            current ^= 1
            flips += 1
        }

        guard bit4 || composesChildren, object.visible else { return }
        owner = object.id
        // Without bit4 the publish is the passthrough's +0xf0 (140208670.c:50-59): blend mode 0, depth off.
        let blendMode = bit4 ? object.colorBlendMode : 0
        let publishBlend: WPEParitySceneBlend = blendMode == 31 ? .additive : object.blend
        // 1401e8aa0.c:1078-1115; a puppet's is FUN_140208c80.
        puppetDraw(object, WPEParitySceneDraw(pass: WPEPassIdentity("\(object.id)/\(bit4 ? "passthrough4" : "publish")"),
                                              objectID: object.id, shader: "effectpassthrough_4",
                                              source: .layerPassthrough(colorBlendMode: blendMode,
                                                                        layerFog: object.materialFog,
                                                                        puppet: object.puppet,
                                                                        pathDeform: object.pathDeform),
                                              reads: [composites[current], Resource.fullFrameBuffer],
                                              target: destination.color,
                                              blend: publishBlend,
                                              alphaMax: destination.alphaMax,
                                              compositeOwnerID: destination.compositeOwnerID,
                                              writeMask: destination.writeMask,
                                              geometry: object.fullscreen ? .fullscreenQuad : object.layerGeometry,
                                              depthTest: bit4 && object.materialState.depthTest,
                                              depthWrite: bit4 && object.materialState.depthWrite
                                                  && publishBlend.permitsDepthWrite,
                                              fullscreenLayer: object.fullscreen, colorRole: .compositePublish),
                   depth: destination.depth)
    }

    /// 140207b50: albedo into the starting composite with ONE/ZERO and RGBA.
    private mutating func fillComposite(_ object: WPEParitySceneObject, _ composite: WPEResourceID,
                                        clearCameraOwnerID: String?) {
        if case let .text(text) = object.kind {
            return fillTextComposite(object, text, composite, clearCameraOwnerID: clearCameraOwnerID)
        }
        if object.fullscreen {
            // 1401e8aa0.c:720-736
            transfer(WPEPassIdentity("\(object.id)/fullscreen"), into: composite)
            return
        }
        let identity = WPEPassIdentity("\(object.id)/albedo")
        bind(identity, composite, depth: nil)
        if object.passthrough, !object.copyBackground {
            emit(identity, .clearColor(WPETextureView(composite), WPEClearColor(red: 0, green: 0, blue: 0, alpha: 0)))
            return
        }
        let (shader, source, reads) = albedoSource(object)
        let (width, height) = compositeExtent(object)
        draw(WPEParitySceneDraw(pass: identity, objectID: object.id, shader: shader, source: source, reads: reads,
                                target: composite, blend: .normal, writeMask: .rgba, geometry: .fullscreenQuad,
                                fillsComposite: true, colorRole: object.passthrough ? .none : .compositeFill,
                                logicalCompositeSize: SIMD2(width, height)))
    }

    /// No enabled effect and no bit4: the layer draws its albedo straight into the destination. A passthrough draws
    /// no albedo; a fullscreen one's children follow into the same destination, a childless one draws nothing (:185).
    private mutating func renderWithoutComposite(_ object: WPEParitySceneObject,
                                                 children: [WPEParitySceneObject],
                                                 into destination: WPEParitySceneDestination,
                                                 ancestors: [WPEResourceID]) {
        if case let .text(text) = object.kind {
            renderTextDirect(object, text, into: destination)
        } else if !object.fullscreen, !object.passthrough {
            let identity = WPEPassIdentity("\(object.id)/albedo")
            let (shader, albedo, reads) = albedoSource(object)
            // FUN_140208670: a puppet draws its mesh with the layer material plus the skinning combos.
            var source = albedo
            source?.combos.merge(object.puppet?.skinningCombos ?? [:]) { _, new in new }
            puppetDraw(object, WPEParitySceneDraw(pass: identity, objectID: object.id, shader: shader, source: source,
                                                  reads: reads, target: destination.color, blend: object.blend,
                                                  alphaMax: destination.alphaMax,
                                                  compositeOwnerID: destination.compositeOwnerID,
                                                  writeMask: destination.writeMask, geometry: object.layerGeometry,
                                                  depthTest: object.materialState.depthTest,
                                                  depthWrite: object.materialState.depthWrite
                                                      && object.blend.permitsDepthWrite,
                                                  cullsBackFaces: object.materialState.cullsBackFaces,
                                                  colorRole: .albedo),
                       depth: destination.depth)
        }
        for child in children where object.passthrough {
            render(child, into: destination, ancestors: ancestors)
        }
    }

    /// `layer` as is, or op by op over puppet+0x430 when the layer's skinned puppet has clip groups: FUN_140208670 for
    /// the direct draw, FUN_140208c80 for the bit4 one (140208c80.c:37-131). Segments draw as `layer` does; a clip
    /// draws its masks into `_rt_FullAlphaMask`, then the clipped parts with the layer material and CLIPPINGTARGET.
    private mutating func puppetDraw(_ object: WPEParitySceneObject, _ layer: WPEParitySceneDraw,
                                     depth: WPEResourceID?) {
        guard let puppet = object.puppet, puppet.skinned, !puppet.clipOperations.isEmpty else {
            bind(layer.pass, layer.target, depth: depth)
            return draw(layer)
        }
        let image = layer.reads[0]
        for operation in puppet.clipOperations {
            switch operation {
            case let .segment(index):
                let identity = WPEPassIdentity("\(object.id)/segment\(index)")
                bind(identity, layer.target, depth: depth)
                draw(layer.segment(identity, index))
            case let .clip(group, ancestors, index):
                let prefix = "\(object.id)/clip\(index)"
                let masks = ancestors + [WPEParityPuppetClipOperation.Mask(group: group, segment: index)]
                for (position, mask) in masks.enumerated() {
                    clipMask(WPEPassIdentity("\(prefix)/mask\(position)"), object, puppet, mask, image: image,
                             merged: position > 0, compositeOwnerID: layer.compositeOwnerID)
                }
                // 140209540.c:725-744, 140208670.c:114-126: puppet+0x428 samples slot 0 of the layer draw and the
                // mask in slot 8, with the blend of entry +0x40.
                var source = object.material
                source?.combos.merge(puppet.skinningCombos) { _, new in new }
                source?.combos.merge(["CLIPPINGUVS": 1, "CLIPPINGTARGET": 1]) { _, new in new }
                source?.textures[8] = Resource.fullAlphaMask.rawValue
                let identity = WPEPassIdentity("\(prefix)/target")
                bind(identity, layer.target, depth: depth)
                draw(layer.segment(identity, index + 1, shader: object.materialShader, source: source,
                                   reads: [image, Resource.fullAlphaMask],
                                   blend: puppet.clipGroups[group].flags & 1 != 0 ? .additive : .translucent))
            }
        }
    }

    /// FUN_14020d6a0: one group's mask, cleared to 1 when inverted (flag 2), sampling `image` in slot 0. Past the first
    /// it goes through the intermediate and is multiplied into `_rt_FullAlphaMask` with the identity matrices.
    private mutating func clipMask(_ identity: WPEPassIdentity, _ object: WPEParitySceneObject,
                                   _ puppet: WPEParityScenePuppet, _ mask: WPEParityPuppetClipOperation.Mask,
                                   image: WPEResourceID, merged: Bool, compositeOwnerID: String?) {
        let target = merged ? Resource.fullAlphaMaskIntermediate : Resource.fullAlphaMask
        for id in [Resource.fullAlphaMask, target] {
            register(id, scene.width, scene.height, format: "r8unorm")
        }
        let group = puppet.clipGroups[mask.group]
        let clear = group.flags & 2 != 0 ? 1.0 : 0
        bind(identity, target, depth: nil)
        emit(identity, .clearColor(WPETextureView(target),
                                   WPEClearColor(red: clear, green: clear, blue: clear, alpha: clear)))
        var textures = [1: group.maskTexture]
        textures[0] = puppet.albedoTexture
        let source = WPEParitySceneMaterialSource(materialPath: "materials/util/clippingmaskimage4.json",
                                                  combos: puppet.skinningCombos, textures: textures)
        draw(WPEParitySceneDraw(pass: identity, objectID: object.id, shader: "clippingmaskimage4", source: source,
                                reads: [image], target: target, blend: .translucent,
                                compositeOwnerID: compositeOwnerID, writeMask: .rgb,
                                geometry: .puppetSegment(mask.segment), colorRole: .mask,
                                clipMaskInverted: group.flags & 2 != 0))
        guard merged else { return }
        let merge = WPEPassIdentity("\(identity.rawValue)/merge")
        bind(merge, Resource.fullAlphaMask, depth: nil)
        draw(WPEParitySceneDraw(pass: merge, objectID: object.id, shader: "minimalalpha", source: .flatTexture,
                                reads: [target], target: Resource.fullAlphaMask, blend: .translucent, writeMask: .rgb,
                                geometry: .fullscreenQuad, multipliesDestination: true, colorRole: .mask))
    }

    private mutating func renderModel(_ object: WPEParitySceneObject, _ model: WPEParitySceneModel,
                                      into destination: WPEParitySceneDestination,
                                      pass: (String, Int) -> WPEPassIdentity = WPEParitySceneModel.pass) {
        let opaque: (WPEParitySceneModelMesh) -> Bool = { [.normal, .alphaToCoverage].contains($0.blend) }
        let meshes = Array(model.meshes.enumerated())
        for (index, mesh) in meshes.filter({ opaque($0.element) }) + meshes.filter({ !opaque($0.element) }) {
            let identity = pass(object.id, index)
            let state = mesh.materialState
            let reads = frameReads((mesh.material.flatMap { object.materialFrameReads[$0.materialPath] } ?? [])
                + [Resource.shadowAtlas]) + (ssaoRan ? [Resource.ssao] : [])
            let matchesPrepass = destination.compositeOwnerID == nil && prepassed.contains(identity)
            bind(identity, destination.color, depth: destination.depth)
            draw(WPEParitySceneDraw(pass: identity, objectID: object.id, shader: mesh.shader, source: mesh.material,
                                    reads: reads, target: destination.color, blend: mesh.blend,
                                    alphaMax: destination.alphaMax, compositeOwnerID: destination.compositeOwnerID,
                                    writeMask: destination.writeMask(state), geometry: .modelMesh,
                                    depthTest: state.depthTest || matchesPrepass,
                                    depthWrite: state.depthWrite && mesh.blend.permitsDepthWrite && !matchesPrepass,
                                    cullsBackFaces: state.cullsBackFaces, matchesPrepassDepth: matchesPrepass))
        }
    }

    /// 140258050: the opaquebackground quad, then each glyph list, straight into the destination. Without a mesh
    /// nothing draws.
    private mutating func renderTextDirect(_ object: WPEParitySceneObject, _ text: WPEParitySceneText,
                                           into destination: WPEParitySceneDestination) {
        guard let mesh = text.layout.mesh else { return }
        let depth = text.depthMaterials
        var passes: [(WPEPassIdentity, String, WPEParitySceneMaterialSource, WPEParitySceneDraw.Geometry)] = []
        if text.object.opaqueBackground {
            passes.append((text.backgroundPass, "flat", .textBackground(depth: depth),
                           .textBackground))
        }
        for atlas in mesh.drawnLists {
            passes.append((Self.glyphPass(object, atlas), "font", .textGlyphs(atlas, depth: depth, mode: mesh.glyphMode,
                                                                              combos: text.fieldParameters?.combos ?? [:]), .textGlyphs(atlas)))
        }
        for (identity, shader, source, geometry) in passes {
            bind(identity, destination.color, depth: destination.depth)
            draw(WPEParitySceneDraw(pass: identity, objectID: object.id, shader: shader, source: source, reads: [],
                                    target: destination.color, blend: object.blend, alphaMax: destination.alphaMax,
                                    compositeOwnerID: destination.compositeOwnerID,
                                    writeMask: destination.writeMask, geometry: geometry, depthTest: depth))
        }
    }

    /// 140257c30 then 140257d70: clearalpha over the snapshot (or an opaque Clear), then the glyph lists translucent.
    private mutating func fillTextComposite(_ object: WPEParitySceneObject, _ text: WPEParitySceneText,
                                            _ composite: WPEResourceID, clearCameraOwnerID: String?) {
        if let name = text.object.pathTextTarget(effectCount: text.effectCount) {
            return fillPathTextComposite(object, text, composite, target: WPEResourceID(name))
        }
        let opaque = text.object.opaqueBackground
        let fill = opaque ? text.backgroundPass : WPEPassIdentity("\(object.id)/clearalpha")
        bind(fill, composite, depth: nil)
        if opaque {
            let color = SIMD4<Double>(text.background)
            emit(fill, .clearColor(WPETextureView(composite),
                                   WPEClearColor(red: color.x, green: color.y, blue: color.z, alpha: color.w)))
        } else {
            draw(WPEParitySceneDraw(pass: fill, objectID: object.id, shader: "composelayer", source: .textClearAlpha,
                                    reads: [Resource.fullFrameBuffer], target: composite, blend: .normal,
                                    compositeOwnerID: clearCameraOwnerID, writeMask: .rgba, geometry: .layerMesh))
        }
        for atlas in text.layout.mesh?.drawnLists ?? [] {
            let identity = Self.glyphPass(object, atlas)
            bind(identity, composite, depth: nil)
            let (width, height) = compositeExtent(object)
            draw(WPEParitySceneDraw(pass: identity, objectID: object.id, shader: "font",
                                    source: .textGlyphs(atlas, depth: text.depthMaterials, mode: text.layout.mesh?.glyphMode ?? .bitmap,
                                                        combos: text.fieldParameters?.combos ?? [:]), reads: [],
                                    target: composite, blend: .translucent, writeMask: .rgba,
                                    geometry: .textGlyphs(atlas), fillsComposite: true,
                                    logicalCompositeSize: SIMD2(width, height)))
        }
    }

    private mutating func fillPathTextComposite(_ object: WPEParitySceneObject, _ text: WPEParitySceneText,
                                                _ composite: WPEResourceID, target: WPEResourceID) {
        let size = text.layout.fboSize
        register(target, size.x, size.y, format: compositeFormat)
        let clear = WPEPassIdentity("\(object.id)/pathtext")
        bind(clear, target, depth: nil)
        let background = text.object.opaqueBackground ? SIMD4(text.background.x, text.background.y, text.background.z, 1)
            : SIMD4<Float>.zero
        emit(clear, .clearColor(WPETextureView(target),
                                WPEClearColor(red: Double(background.x), green: Double(background.y),
                                              blue: Double(background.z), alpha: Double(background.w))))
        for atlas in text.layout.mesh?.drawnLists ?? [] {
            let identity = Self.glyphPass(object, atlas)
            bind(identity, target, depth: nil)
            draw(WPEParitySceneDraw(pass: identity, objectID: object.id, shader: "font",
                                    source: .textGlyphs(atlas, depth: text.depthMaterials, mode: text.layout.mesh?.glyphMode ?? .bitmap,
                                                        combos: text.fieldParameters?.combos ?? [:]), reads: [],
                                    target: target, blend: .translucent, writeMask: .rgba,
                                    geometry: .textGlyphs(atlas), fillsComposite: true, logicalCompositeSize: size))
        }
        let identity = WPEPassIdentity("\(object.id)/pathtext/composite")
        bind(identity, composite, depth: nil)
        var source = text.object.compositeMaterial(effectCount: text.effectCount)
        source.textures[0] = target.rawValue
        let (width, height) = compositeExtent(object)
        draw(WPEParitySceneDraw(pass: identity, objectID: object.id, shader: "passthrough", source: source,
                                reads: [target], target: composite, blend: .normal, writeMask: .rgba,
                                geometry: .fullscreenQuad, fillsComposite: true, colorRole: .compositeFill,
                                logicalCompositeSize: SIMD2(width, height)))
    }

    private static func glyphPass(_ object: WPEParitySceneObject,
                                  _ atlas: WPEParityGlyphAtlasInstance.Atlas) -> WPEPassIdentity {
        WPEPassIdentity("\(object.id)/glyphs\(atlas == .color ? "/color" : "")")
    }

    /// FUN_1402366f0: each renderer entry draws with its material pass's state; a REFRACT object copies
    /// `_rt_FullFrameBuffer` once per frame, before its first REFRACT draw.
    private mutating func renderParticles(_ object: WPEParitySceneObject, _ particle: WPEParitySceneParticle,
                                          into destination: WPEParitySceneDestination) {
        let start = operations.count
        defer {
            particleBlocks.append(WPEParityParticleBlock(objectID: object.id,
                                                         compositeOwnerID: destination.compositeOwnerID,
                                                         operations: start ..< operations.count,
                                                         color: destination.color, depth: destination.depth,
                                                         snapshotSource: destination.color))
        }
        var snapshotTaken = false
        for entry in particle.draws {
            let key = entry.key
            let identity = key.passIdentity
            if entry.readsFullFrameBuffer, !snapshotTaken {
                snapshot(WPEPassIdentity("\(object.id)/particle/snapshot"))
                snapshotTaken = true
            }
            bind(identity, destination.color, depth: destination.depth)
            let state = entry.materialState
            draw(WPEParitySceneDraw(pass: identity, objectID: object.id, shader: entry.shader, source: entry.source,
                                    reads: (entry.readsFullFrameBuffer ? [Resource.fullFrameBuffer] : [])
                                        + (entry.readsSceneDepth && sceneDepthResolved ? [Resource.fullDepthBuffer] : []),
                                    target: destination.color, blend: entry.blend, alphaMax: destination.alphaMax,
                                    compositeOwnerID: destination.compositeOwnerID,
                                    writeMask: destination.writeMask(state), geometry: .particles(key),
                                    depthTest: state.depthTest, depthWrite: state.depthWrite && entry.blend.permitsDepthWrite,
                                    cullsBackFaces: state.cullsBackFaces))
        }
    }

    /// A passthrough layer that copies the background draws composelayer (mesh+0x2e8) over the snapshot.
    private mutating func albedoSource(_ object: WPEParitySceneObject)
        -> (String, WPEParitySceneMaterialSource?, [WPEResourceID]) {
        if object.passthrough {
            return ("composelayer", .composeLayer, [Resource.fullFrameBuffer])
        }
        let image = Resource.layerImage(object.id)
        register(image, object.width, object.height, lifetime: .imported)
        let named = object.material.flatMap { object.materialFrameReads[$0.materialPath] } ?? []
        return (object.materialShader, object.material, [image] + frameReads(named + [Resource.shadowAtlas]))
    }

    /// FUN_14025faf0: no albedo, composite or children. The passes of the last effect draw into the bound target
    /// with the layer matrices, every one with DIRECTDRAW=1 (14025ff50); `previous` is never bound (1401ebf60.c:146).
    private mutating func renderShape(_ object: WPEParitySceneObject, _: WPEParitySceneShape,
                                      into destination: WPEParitySceneDestination) {
        guard let effect = object.effects.last(where: \.enabled) else { return }
        for fbo in effect.fbos {
            registerFBO(fbo, object: object, effect: effect)
        }
        let scoped = swapResources(object, effect)
        if !scoped.isEmpty {
            emit(WPEPassIdentity("\(object.id)/\(effect.id)/bindings.begin"),
                 .resourceScope(scope: .effect(objectID: object.id, effectID: effect.id), resources: scoped))
        }
        // 1401ebf60.c:178-183, 345: effect+0x144, the last draw pass, draws the shape mesh additive (140260790).
        let finalPass = effect.passes.lastIndex { $0.kind == .draw }
        let readsFullFrame = effect.passes.contains(where: \.readsFullFrameBuffer)
        for (passIndex, pass) in effect.passes.enumerated() {
            let identity = WPEPassIdentity("\(object.id)/\(effect.id)/\(passIndex)")
            func fbo(_ name: String) -> WPEResourceID {
                Self.fboID(object, effect, name)
            }
            if case let .swap(first, second) = pass.kind {
                emit(identity, .swapResources(first: fbo(first), second: fbo(second)))
                continue
            }
            if case let .copy(source) = pass.kind {
                if let source, let target = pass.target {
                    emit(identity, .copy(source: fbo(source), destination: fbo(target)))
                }
                continue
            }
            let final = passIndex == finalPass
            let blend: WPEParitySceneBlend = final ? .additive : pass.blend
            let target = pass.target.map(fbo) ?? destination.color
            bind(identity, target, depth: pass.target == nil ? destination.depth : nil)
            if passIndex == 0, readsFullFrame {
                snapshot(WPEPassIdentity("\(object.id)/\(effect.id)/snapshot"))
            }
            var source = pass.source
            source?.combos["DIRECTDRAW"] = 1
            let reads = pass.binds.map(fbo) + (pass.readsFullFrameBuffer ? [Resource.fullFrameBuffer] : [])
                + frameReads(pass.frameReads)
            draw(WPEParitySceneDraw(pass: identity, objectID: object.id, effectID: effect.id, passIndex: passIndex,
                                    shader: pass.shader, source: source, reads: reads, target: target,
                                    blend: blend,
                                    alphaMax: pass.target == nil && destination.alphaMax,
                                    compositeOwnerID: destination.compositeOwnerID,
                                    writeMask: final ? destination.writeMask : .rgba,
                                    geometry: final ? .shapeQuad : .fullscreenQuad,
                                    // Shape virtual +0x108 (140260790) changes only blend, never depth or cull.
                                    depthTest: pass.materialState.depthTest,
                                    depthWrite: pass.materialState.depthWrite && blend.permitsDepthWrite,
                                    cullsBackFaces: pass.materialState.cullsBackFaces, layerMatrices: !final))
        }
        if !scoped.isEmpty {
            emit(WPEPassIdentity("\(object.id)/\(effect.id)/bindings.end"),
                 .resourceScope(scope: .frame, resources: scoped))
        }
    }

    private func swapResources(_ object: WPEParitySceneObject, _ effect: WPEParitySceneEffect) -> [WPEResourceID] {
        Set(effect.passes.flatMap { pass -> [WPEResourceID] in
            guard case let .swap(first, second) = pass.kind else { return [] }
            return [Self.fboID(object, effect, first), Self.fboID(object, effect, second)]
        }).sorted()
    }

    /// 1401ea500.c:102-116
    private func compositeExtent(_ object: WPEParitySceneObject) -> (Int, Int) {
        (max(4, object.fullscreen ? scene.width : object.width), max(4, object.fullscreen ? scene.height : object.height))
    }

    private mutating func registerComposite(_ composite: WPEResourceID, of object: WPEParitySceneObject) {
        let size = compositePhysicalSize(object)
        let pooled = composite != Resource.layerCompositeA(object.id) && object.compositeSampler.filter != .point
        register(composite, size.x, size.y, format: compositeFormat, physical: true,
                 offscreenScale: pooled && scene.offscreenScaleTier >= 3 ? 0.75 : 1)
        samplers[composite] = object.compositeSampler
    }

    private func compositePhysicalSize(_ object: WPEParitySceneObject) -> SIMD2<Int> {
        // A fullscreen composite receives CopyResource from the scene, so it must also share the scaler-input
        // floor of the physical backbuffer. Ordinary thin layer RTs use the canvas conversion's smaller floor.
        if object.fullscreen {
            return physicalBackbufferSize
        }
        let (width, height) = compositeExtent(object)
        return physicalCanvasSize(SIMD2(width, height))
    }

    private mutating func registerFBO(_ fbo: WPEParitySceneFBO, object: WPEParitySceneObject,
                                      effect: WPEParitySceneEffect, lifetime: WPEResourceLifetime = .pooled) {
        let id = Self.fboID(object, effect, fbo.name)
        register(id, fbo.width, fbo.height, format: fbo.format, lifetime: lifetime, initialClear: fbo.initialClear,
                 physical: true, offscreenScale: fbo.offscreenScale(tier: scene.offscreenScaleTier))
        samplers[id] = WPEParitySceneSampler(filter: .linear, address: fbo.repeats ? .wrap : .clamp)
    }

    /// Layer composites, known engine snapshots and the shadow atlas when the frame draws it. Post declares the mipmapped resource after actual shader
    /// preparation requests it; an active read without that declaration still fails downstream readiness.
    private mutating func frameReads(_ names: [WPEResourceID]) -> [WPEResourceID] {
        var seen = Set<WPEResourceID>()
        return names.filter { name in
            guard seen.insert(name).inserted else { return false }
            if let owner = layerComposites[name] {
                registerComposite(name, of: owner)
                return true
            }
            return name == Resource.fullFrameBuffer || name.rawValue == "_rt_MipMappedFrameBuffer"
                || (scene.shadowAtlas && name == Resource.shadowAtlas)
                || (sceneDepthResolved && name == Resource.fullDepthBuffer)
                || (reflectionRendered && name == Resource.reflection)
        }
    }

    private static func fboID(_ object: WPEParitySceneObject, _ effect: WPEParitySceneEffect,
                              _ name: String) -> WPEResourceID {
        Resource.resolvedFBO(object: object, effect: effect, name: name)
    }

    private mutating func snapshot(_ identity: WPEPassIdentity) {
        transfer(identity, into: Resource.fullFrameBuffer)
    }

    /// CopyResource cannot change the sample count, so a multisampled scene is resolved instead.
    private mutating func transfer(_ identity: WPEPassIdentity, into destination: WPEResourceID) {
        emit(identity, sceneColor == Resource.backbuffer
            ? .copy(source: sceneColor, destination: destination)
            : .resolve(source: sceneColor, destination: destination))
    }

    private mutating func bind(_ identity: WPEPassIdentity, _ color: WPEResourceID, depth: WPEResourceID?) {
        emit(identity, .setTargets(color: [WPETextureView(color)], depth: depth.map { WPETextureView($0) }))
    }

    private mutating func draw(_ draw: WPEParitySceneDraw) {
        draws[draw.pass] = draw
        if draw.depthWrite, boundDepth == sceneDepth {
            sceneDepthWritten = true
        }
        let opaque = draw.blend == .normal && draw.writeMask == .rgba && !draw.alphaMax && !draw.multipliesDestination
        emit(draw.pass, .draw(WPEDrawOperation(reads: draw.reads.map { WPETextureView($0) },
                                               readsDestination: !opaque,
                                               // Neither a 2x2 mesh nor normal blending proves that arbitrary
                                               // shader code covers every pixel (discard, displaced VS, depth).
                                               overwritesTargets: false,
                                               depthTest: draw.depthTest, depthWrite: draw.depthWrite,
                                               state: WPEDrawStateKey(draw))))
    }

    private mutating func emit(_ identity: WPEPassIdentity, _ kind: WPERenderOperation.Kind) {
        operations.append(WPERenderOperation(pass: identity, kind))
        if case let .setTargets(_, depth) = kind {
            boundDepth = depth?.resource
        }
        if let owner {
            owners[identity] = owner
        }
    }

    /// Every named RT in WPE's pool, including FFB, sc.* and effect FBOs, keeps its contents across frames.
    private mutating func register(_ id: WPEResourceID, _ width: Int, _ height: Int,
                                   format: String = Resource.colorFormat, samples: Int = 1,
                                   lifetime: WPEResourceLifetime = .pooled, initialClear: WPEClearColor? = nil,
                                   physical: Bool = false, offscreenScale: Double = 1) {
        guard resources[id] == nil else { return }
        if offscreenScale != 1 {
            offscreenScales[id] = offscreenScale
        }
        let size: SIMD2<Int> = if lifetime == .imported || physical {
            SIMD2(width, height)
        } else {
            switch id {
            case Resource.backbuffer, Resource.backbufferDepth, Resource.fullFrameBuffer,
                 Resource.multisampled, Resource.multisampledDepth, Resource.fullDepthBuffer, Resource.ssaoNormals,
                 Resource.fullAlphaMask, Resource.fullAlphaMaskIntermediate:
                physicalBackbufferSize
            default:
                physicalCanvasSize(SIMD2(width, height))
            }
        }
        resources[id] = WPELogicalResource(id: id, width: size.x, height: size.y, format: format,
                                           sampleCount: samples, lifetime: lifetime, initialClear: initialClear)
    }
}

private extension WPEParitySceneObject {
    var layerGeometry: WPEParitySceneDraw.Geometry {
        pathDeform != nil ? .pathMesh : puppet == nil ? .layerMesh : .puppetMesh
    }

    /// FUN_140099980 with the layer's flags.
    var compositeSampler: WPEParitySceneSampler {
        WPEParitySceneSampler(filter: noInterpolation ? .point : .linear, address: clampUVs ? .clamp : .wrap)
    }

    /// Bit4 of an image or text layer, which then owns `_rt_imageLayerComposite_<id>_a`.
    func hasLayerComposite(_ scene: WPEParitySceneDescription) -> Bool {
        switch kind {
        case .image: requiresLayerComposite || scene.forcesLayerComposite || dependencyTarget || pathDeform != nil
        case let .text(text):
            requiresLayerComposite || scene.forcesLayerComposite || dependencyTarget
                || text.object.composesThroughPassthrough
        case .model, .particle, .shape: false
        }
    }
}

private extension WPEParitySceneDraw {
    /// This draw restricted to one puppet clip segment.
    func segment(_ pass: WPEPassIdentity, _ index: Int, shader: String? = nil,
                 source: WPEParitySceneMaterialSource? = nil, reads: [WPEResourceID]? = nil,
                 blend: WPEParitySceneBlend? = nil) -> WPEParitySceneDraw {
        WPEParitySceneDraw(pass: pass, objectID: objectID, effectID: effectID, passIndex: passIndex,
                           shader: shader ?? self.shader, source: source ?? self.source, reads: reads ?? self.reads,
                           target: target, blend: blend ?? self.blend, alphaMax: alphaMax,
                           compositeOwnerID: compositeOwnerID, writeMask: writeMask, geometry: .puppetSegment(index),
                           depthTest: depthTest, depthWrite: depthWrite, cullsBackFaces: cullsBackFaces,
                           colorRole: colorRole, clipMaskInverted: clipMaskInverted,
                           logicalCompositeSize: logicalCompositeSize)
    }
}

private extension WPEParityTextMesh {
    /// WPE creates a mesh only for a list that has glyphs (1401b0410.c:707-729).
    var drawnLists: [WPEParityGlyphAtlasInstance.Atlas] {
        (mono.glyphKeys.isEmpty ? [] : [.mono]) + (color.glyphKeys.isEmpty ? [] : [.color])
    }
}

private extension WPERenderOperation.Kind {
    var resources: [WPEResourceID] {
        switch self {
        case let .setTargets(color, depth): (color + [depth].compactMap(\.self)).map(\.resource)
        case let .clearColor(view, _), let .clearDepth(view, _): [view.resource]
        case let .draw(draw): draw.reads.map(\.resource)
        case let .copy(source, destination), let .resolve(source, destination): [source, destination]
        case let .swapResources(first, second): [first, second]
        case let .resourceScope(_, resources): resources
        case let .generateMips(id): [id]
        }
    }

    var extentBound: [WPEResourceID] {
        switch self {
        case let .copy(source, destination), let .resolve(source, destination): [source, destination]
        case let .swapResources(first, second): [first, second]
        default: []
        }
    }
}

public extension WPEParitySceneResource {
    /// The single FBO identity resolver for draws and script functions. A foreign local name resolves to the
    /// first enabled declaring effect, while shared and pool/unique identities retain their existing rules.
    static func resolvedFBO(object: WPEParitySceneObject, effect: WPEParitySceneEffect,
                            name: String) -> WPEResourceID {
        func declaration(_ candidate: WPEParitySceneEffect) -> WPEParitySceneFBO? {
            candidate.fbos.first { $0.name.utf8.elementsEqual(name.utf8) }
        }
        let owner = declaration(effect) != nil ? effect
            : object.effects.first { $0.enabled && declaration($0) != nil } ?? effect
        guard let fbo = declaration(owner) else {
            return effectFBO(objectID: object.id, effectID: owner.id, name: name)
        }
        return fbo.shared ? sharedFBO(name) : effectFBO(fbo, effectID: owner.id, fullscreen: object.fullscreen)
    }
}
