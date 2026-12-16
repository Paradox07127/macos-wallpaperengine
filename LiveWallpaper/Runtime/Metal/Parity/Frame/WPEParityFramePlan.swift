#if !LITE_BUILD
import CoreGraphics
import Foundation
import LiveWallpaperProWPE
import os

/// Why a draw operation of the frame is not encoded.
enum WPEParityFrameSkip: Error, Hashable, Sendable, CustomStringConvertible {
    case noMaterial
    case program(String)
    case noShader(String)
    case pipeline(String)
    case texture(String)
    /// The `.tex` holds a video stream this renderer does not play: no TEXI flag 0x20, or no payload behind it.
    case videoTexture(String)

    var category: String {
        switch self {
        case .noMaterial: "no material file"
        case .program: "program unresolved"
        case .noShader: "no compiled shader"
        case .pipeline: "pipeline failed"
        case .texture: "texture unresolved"
        case .videoTexture: "video texture"
        }
    }

    var description: String {
        switch self {
        case .noMaterial: category
        case let .program(detail), let .noShader(detail), let .pipeline(detail), let .texture(detail),
             let .videoTexture(detail):
            "\(category): \(detail)"
        }
    }
}

/// The frames of one set of enabled effects, with the WPE program and binding of each draw.
struct WPEParityFrameLayout {
    /// The actual postprocess branch composed into these frames, independent of later State writes.
    let post: WPEParityPostProcessConfig

    var requiredPresentationPass: String? {
        post.hdrEnabled ? (post.bloomEnabled ? "combine_hdr" : "combine_srgb") : nil
    }

    /// Frame `n` uses `frames[n % frames.count]`; the composer emits the same frame for every `n`, so it holds one.
    let frames: [WPEParityFrame]
    /// Keyed by draw operation index; a draw without a program is in `skipped`.
    let programs: [Int: WPEParityProgram]
    /// One table per entry of `frames`, keyed like `programs`.
    let bindings: [[Int: WPEParityProgramBinding]]
    let skipped: [Int: WPEParityFrameSkip]
    /// A projection of canonical State shapes onto this frame's existing draw operations, never another model owner.
    var modelDataShapes: [Int: WPEParitySceneModelData.Shape] = [:]
    let volumetricLights: [WPEParitySceneVolumetricLight]
}

/// What fixes a draw's program: a scene draw's material, or a post-process draw's material file and shader. Effect
/// sets change which draws a frame has, never the program of one.
enum WPEParityProgramKey: Hashable {
    case scene(objectID: String, effectID: String?, source: WPEParitySceneMaterialSource?)
    case post(material: String, shader: String)

    init(_ draw: WPEParityFrameDraw) {
        switch draw {
        case let .scene(draw): self = .scene(objectID: draw.objectID, effectID: draw.effectID, source: draw.source)
        case let .post(draw): self = .post(material: draw.material, shader: draw.shader)
        }
    }
}

/// A scene document turned into its parity frame and the WPE program of each draw; holds no Metal objects.
struct WPEParityFramePlan {
    let document: WPESceneDocument
    let scene: WPEParityProgramScene
    /// The frames of the effects the document enables.
    let layout: WPEParityFrameLayout
    /// Unscaled client extent used by the camera, scripts and layer geometry.
    let width: Int
    let height: Int
    let physicalBackbufferSize: SIMD2<Int>
    private let pixelScale: Double
    private let physicalCanvasSize: @Sendable (SIMD2<Int>) -> SIMD2<Int>
    /// The user alignment the camera crops the canvas with.
    let alignment: WPEParityCameraAlignment
    /// Object and material state as loaded, hidden objects included.
    let state: WPEParitySceneState
    let materialConstants: [WPEParityScriptEngine.ConstantKey: WPEParityScriptEngine.MaterialConstant]
    let post: WPEParityPostProcessConfig
    var requiredPresentationPass: String? {
        layout.requiredPresentationPass
    }

    /// Both HDR combine paths write linear RGB; ccsimple and fade preserve that domain.
    var colorTransfer: WPEPresentColorTransfer {
        post.hdrEnabled ? .linear : .authored
    }

    /// The program of every draw any effect set has, disabled effects included, as WPE loads them.
    let programCache: [WPEParityProgramKey: Result<WPEParityProgram, WPEParityFrameSkip>]
    let particleMaterials: [WPEParityParticleMaterialProbe]
    #if DEBUG
    /// Calls of `layout(effects:texts:mipMappedFrameBufferRequested:)`, shared by every copy of this plan.
    let layoutCalls = OSAllocatedUnfairLock(initialState: 0)
    #endif

    var frames: [WPEParityFrame] {
        layout.frames
    }

    var programs: [Int: WPEParityProgram] {
        layout.programs
    }

    var bindings: [[Int: WPEParityProgramBinding]] {
        layout.bindings
    }

    var skipped: [Int: WPEParityFrameSkip] {
        layout.skipped
    }

    /// Every program `programCache` resolved, each once.
    var loadPrograms: [WPEParityProgram] {
        var seen: Set<WPEHLSLProgram> = []
        let materialPrograms = particleMaterials.compactMap { probe -> WPEParityProgram? in
            if case let .ready(program, _) = probe.material {
                return program
            }
            return nil
        }
        let programs = programCache.values.compactMap { result -> WPEParityProgram? in
            guard case let .success(program) = result else { return nil }
            return program
        }
        return (programs + materialPrograms).filter { seen.insert($0.hlsl).inserted }
    }

    init(document: WPESceneDocument, assets: WPEParityProgramAssets, settings: WPEParityProgramSettings,
         width: Int, height: Int, alignment: WPEParityCameraAlignment = .noCrop,
         physicalBackbufferSize: SIMD2<Int>? = nil, pixelScale: Double = 1,
         preparedScene: WPEParityProgramScene? = nil) throws {
        let physicalBackbufferSize = physicalBackbufferSize ?? SIMD2(width, height)
        let physicalCanvasSize: @Sendable (SIMD2<Int>) -> SIMD2<Int> = { size in
            guard pixelScale != 1 else { return size }
            let scaled = WPEMetalFXSpatialUpscaler.scaledCanvasSize(
                CGSize(width: size.x, height: size.y), pixelScale: pixelScale, minimumEdge: 1
            )
            return SIMD2(Int(scaled.width), Int(scaled.height))
        }
        let scene = preparedScene ?? WPEParityProgramScene(document: document, assets: assets, settings: settings)
        if let failure = scene.textPreparationFailure {
            throw failure
        }
        particleMaterials = WPEParityParticleScene.materialProbes(document: document, assets: assets,
                                                                  engineFlags: scene.engineFlags)
        var post = scene.postProcess
        (post.backbufferWidth, post.backbufferHeight) = (physicalBackbufferSize.x, physicalBackbufferSize.y)
        var cache: [WPEParityProgramKey: Result<WPEParityProgram, WPEParityFrameSkip>] = [:]
        var loadedState = WPEParitySceneState(scene: scene, document: document)
        let authored = Dictionary(zip(loadedState.effects, loadedState.effectVisibility)) { first, _ in first }
        layout = try Self.layout(Self.loaded(scene.scene(effectVisible: { authored[.init(objectID: $0, effectID: $1)] ?? true },
                                                         logicalViewport: SIMD2(width, height))), post: post, scene: scene,
                                 physicalBackbufferSize: physicalBackbufferSize,
                                 physicalCanvasSize: physicalCanvasSize, pixelScale: pixelScale,
                                 cache: &cache)
        var constantBindings = layout.bindings.flatMap(\.values)
        // Every effect on, then every effect off, draws each material any effect set does.
        for enabled in [true, false] {
            let frame = try WPEParityFrameComposer.compose(
                scene: Self.loaded(scene.scene(effectVisible: { _, _ in enabled },
                                               logicalViewport: SIMD2(width, height))),
                post: post,
                physicalBackbufferSize: physicalBackbufferSize,
                physicalCanvasSize: physicalCanvasSize, pixelScale: pixelScale
            )
            _ = Self.programs(frame, scene: scene, cache: &cache)
            constantBindings += WPEParityProgramBuilder.bindings(frame: frame, scene: scene).values
        }
        // A childless passthrough draws nothing until a script parents a layer onto it, and programs compile only
        // here: give each one a passthrough placeholder child so the program publishing its composite resolves.
        var parented = Self.loaded(scene.scene(logicalViewport: SIMD2(width, height)))
        let parentIDs = Set(parented.objects.compactMap(\.parentID))
        let placeholders = parented.objects.filter { $0.passthrough && !parentIDs.contains($0.id) }.map { object in
            var child = object
            (child.id, child.parentID) = (object.id + "/child", object.id)
            return child
        }
        if !placeholders.isEmpty {
            parented.objects += placeholders
            let frame = try WPEParityFrameComposer.compose(
                scene: parented, post: post, physicalBackbufferSize: physicalBackbufferSize,
                physicalCanvasSize: physicalCanvasSize, pixelScale: pixelScale
            )
            _ = Self.programs(frame, scene: scene, cache: &cache)
            constantBindings += WPEParityProgramBuilder.bindings(frame: frame, scene: scene).values
        }

        // Main prepares utility materials from fixed quality/HDR switches, independently of live bloom.
        // Resolve both reachable branches in the existing cache; no texture or second artifact store is made.
        for frame in try WPEParityFrameComposer.compose(
            scene: Self.loaded(scene.scene(logicalViewport: SIMD2(width, height))), posts: Self.postVariants(post),
            physicalBackbufferSize: physicalBackbufferSize,
            physicalCanvasSize: physicalCanvasSize, pixelScale: pixelScale
        ) {
            _ = Self.programs(frame, scene: scene, cache: &cache)
            constantBindings += WPEParityProgramBuilder.bindings(frame: frame, scene: scene).values
        }
        var cookiesFlipped = Self.loaded(scene.scene(logicalViewport: SIMD2(width, height)))
        cookiesFlipped.volumetricLights = scene.volumetricLights { $0.combos["COOKIE"] != 1 }
        if cookiesFlipped.volumetricLights != scene.scene.volumetricLights {
            let frame = try WPEParityFrameComposer.compose(
                scene: cookiesFlipped, post: post, physicalBackbufferSize: physicalBackbufferSize,
                physicalCanvasSize: physicalCanvasSize, pixelScale: pixelScale
            )
            _ = Self.programs(frame, scene: scene, cache: &cache)
        }

        // Empty text and later colour/depth/background changes still use programs compiled once at load.
        for object in scene.scene.objects {
            guard case let .text(text) = object.kind else { continue }
            for depth in [false, true] {
                var variants: [(WPEParitySceneMaterialSource, WPEParitySceneDraw.Geometry)] = [
                    (.textGlyphs(.mono, depth: depth), .textGlyphs(.mono)),
                    (.textGlyphs(.color, depth: depth), .textGlyphs(.color)),
                    (.textBackground(depth: depth), .textBackground),
                ]
                // Only actual loaded field requests enter this finite warm set. The existing loadPrograms
                // view deduplicates HLSL across objects; ordinary bitmap text adds no MSDF compile work.
                if text.object.usesGlyphEffects {
                    // Current field admission uses the primary face. Unknown/empty and COLOR-capable
                    // primaries preserve both lists; a resolved non-COLOR primary needs only mono fields.
                    let lists: [WPEParityGlyphAtlasInstance.Atlas] = text.layout.mesh?.fieldPrimaryFaceIsColor == false
                        ? [.mono] : [.mono, .color]
                    for bits in 0 ..< 8 {
                        var combos: [String: Int] = [:]
                        for (index, name) in ["OUTLINE_ENABLED", "BLUR_ENABLED", "DROP_SHADOW_ENABLED"].enumerated()
                            where bits & (1 << index) != 0 {
                            combos[name] = 1
                        }
                        for list in lists {
                            variants.append((.textGlyphs(list, depth: depth, mode: .distanceField, combos: combos),
                                             .textGlyphs(list)))
                        }
                    }
                }
                for (source, geometry) in variants {
                    let draw = WPEParityFrameDraw.scene(WPEParitySceneDraw(
                        pass: WPEPassIdentity("\(object.id)/text-prewarm"), objectID: object.id,
                        shader: geometry == .textBackground ? "flat" : "font", source: source, reads: [],
                        target: WPEParitySceneResource.backbuffer, blend: .translucent, writeMask: .rgba,
                        geometry: geometry, depthTest: depth
                    ))
                    guard let description = WPEParityProgramBuilder.description(of: draw, scene: scene) else { continue }
                    do {
                        cache[WPEParityProgramKey(draw)] = try .success(
                            WPEParityProgramResolver.resolve(description, sources: scene.assets)
                        )
                    } catch {
                        cache[WPEParityProgramKey(draw)] = .failure(.program("\(description.material.shader): \(error)"))
                    }
                }
            }
        }
        var metadata: [WPEParityScriptEngine.ConstantKey: WPEParityScriptEngine.MaterialConstant] = [:]
        loadedState.setScriptField("bloom", of: "", to: .vector(SIMD4(post.sceneBloomEnabled ? 1 : 0, 0, 0, 0)),
                                   invalidating: .none)
        for (name, value) in [("bloomstrength", post.bloomSettings.strength),
                              ("bloomthreshold", post.bloomSettings.threshold),
                              ("bloomhdrstrength", post.bloomSettings.hdrStrength),
                              ("bloomhdrthreshold", post.bloomSettings.hdrThreshold),
                              ("bloomhdrfeather", post.bloomSettings.hdrFeather),
                              ("bloomhdrscatter", post.bloomSettings.hdrScatter)] {
            loadedState.setScriptField(name, of: "", to: .vector(SIMD4(value, 0, 0, 0)), invalidating: .bloom)
        }
        loadedState.setScriptField("bloomhdriterations", of: "",
                                   to: .integer(Int32(truncatingIfNeeded: post.bloomSettings.hdrIterations)), invalidating: .bloom)
        loadedState.setScriptField("bloomtint", of: "", to: .vector(SIMD4(post.bloomSettings.tint, 0)), invalidating: .bloom)
        let parallax = document.paritySeeds.cameraParallax
        loadedState.setScriptField("cameraparallax", of: "", to: .vector(SIMD4(parallax.enabled ? 1 : 0, 0, 0, 0)),
                                   invalidating: .none)
        for (name, value) in [("cameraparallaxamount", parallax.amount), ("cameraparallaxdelay", parallax.delay),
                              ("cameraparallaxmouseinfluence", parallax.mouseInfluence)] {
            loadedState.setScriptField(name, of: "", to: .vector(SIMD4(Float(value), 0, 0, 0)), invalidating: .none)
        }
        let shake = document.paritySeeds.cameraShake
        let shakeEnabled = document.paritySeeds.cameraShakeEnabled
        loadedState.setScriptField("camerashake", of: "", to: .vector(SIMD4(shakeEnabled ? 1 : 0, 0, 0, 0)), invalidating: .none)
        for (name, value) in [("camerashakespeed", shake.speed), ("camerashakeamplitude", shake.amplitude),
                              ("camerashakeroughness", shake.roughness)] {
            loadedState.setScriptField(name, of: "", to: .vector(SIMD4(value, 0, 0, 0)), invalidating: .none)
        }
        let overrideFOV = document.paritySeeds.perspectiveOverrideFOV
        loadedState.setScriptField("perspectiveoverridefov", of: "", to: .vector(SIMD4(overrideFOV, 0, 0, 0)), invalidating: .none)
        let projection = document.paritySeeds.perspective
        for (name, value) in [("fov", projection.fov), ("nearz", projection.near), ("farz", projection.far)] {
            loadedState.setScriptField(name, of: "", to: .vector(SIMD4(value, 0, 0, 0)), invalidating: .none)
        }
        let forces = document.paritySeeds.forces
        for (name, value) in [("gravitydirection", SIMD4(forces.gravityDirection, 0)),
                              ("gravitystrength", SIMD4(forces.gravityStrength, 0, 0, 0)),
                              ("windenabled", SIMD4(forces.windEnabled ? 1 : 0, 0, 0, 0)),
                              ("winddirection", SIMD4(forces.windDirection, 0)),
                              ("windstrength", SIMD4(forces.windStrength, 0, 0, 0))] {
            loadedState.setScriptField(name, of: "", to: .vector(value), invalidating: .none)
        }
        for binding in constantBindings {
            guard let pass = binding.materialPass else { continue }
            for (stage, constants) in binding.materialConstants {
                for uniform in constants {
                    var vector = SIMD4<Float>.zero
                    switch binding.constants[stage]?[uniform.name] {
                    case let .float(value)?: vector.x = value
                    case let .vector(values)?:
                        for lane in 0 ..< min(4, values.count) {
                            vector[lane] = values[lane]
                        }
                    default: continue
                    }
                    metadata[.init(pass: pass, name: uniform.material)] = .init(
                        value: vector, components: uniform.components, angle: uniform.angle
                    )
                    loadedState.seedConstant(uniform.material, of: pass,
                                             value: .init(value: vector, count: uniform.components))
                }
            }
        }
        materialConstants = metadata

        self.document = document
        self.scene = scene
        self.width = width
        self.height = height
        self.physicalBackbufferSize = physicalBackbufferSize
        self.pixelScale = pixelScale
        self.physicalCanvasSize = physicalCanvasSize
        self.alignment = alignment
        self.post = post
        programCache = cache
        state = loadedState
    }

    /// The native quality switch, current scene flag and actual common-membership gate (180a41..180a75).
    func postConfig(state: WPEParitySceneState, mipMappedFrameBufferRequested: Bool = false)
        -> WPEParityPostProcessConfig {
        var current = post
        if case let .vector(flag)? = state.scriptField("bloom", of: "") {
            current.sceneBloomEnabled = flag.x != 0
        }
        if case let .integer(iterations)? = state.scriptField("bloomhdriterations", of: "") {
            current.bloomSettings.hdrIterations = Int(iterations)
        }
        current.objectTableNonEmpty = !state.commonOrder.isEmpty
        current.sceneMipMappedFrameBufferEnabled = mipMappedFrameBufferRequested
        return current
    }

    /// The layout of the effects and live postprocess branch `state` shows.
    func layout(effects state: WPEParitySceneState, texts: [String: WPEParitySceneText] = [:],
                mipMappedFrameBufferRequested: Bool = false) throws
        -> WPEParityFrameLayout {
        #if DEBUG
        layoutCalls.withLock { $0 += 1 }
        #endif
        var cache = programCache
        let post = postConfig(state: state, mipMappedFrameBufferRequested: mipMappedFrameBufferRequested)
        let visible = Dictionary(zip(state.effects, state.effectVisibility)) { first, _ in first }
        var description = scene.scene(effectVisible: {
            visible[.init(objectID: $0, effectID: $1)] ?? true
        }, textSizes: texts.mapValues { $0.layout.fboSize }, logicalViewport: SIMD2(width, height))
        description.volumetricLights = scene.volumetricLights(state: state)
        // A destroyed template still lends its loaded description to the clones it already made.
        let loadedObjects = description.objects
        description.objects.removeAll { !state.isAlive($0.id) }
        var templates: [String: String] = [:]
        var createdColors: [String: SIMD4<Float>] = [:]
        for id in state.commonOrder {
            if let image = state.object(id)?.createdImage, let index = state.index(of: id),
               var object = scene.createdImageObject(id: id, image: image) {
                object.visible = state.isVisible(id)
                description.objects.append(object)
                createdColors[id] = state.layerColor(at: index)
                continue
            }
            guard let templateID = state.object(id)?.templateID,
                  var object = loadedObjects.first(where: { $0.id == templateID }) else { continue }
            object.id = id
            object.visible = state.isVisible(id)
            // A clone draws only the effects its State adopted (1401e7170 per config entry).
            object.effects = object.effects.compactMap { effect in
                var effect = effect
                guard let enabled = visible[.init(objectID: id, effectID: effect.id)] else { return nil }
                effect.enabled = enabled
                return effect
            }
            description.objects.append(object)
            templates[id] = templateID
        }
        var scene = scene
        scene.adoptCreatedLayers(templates, colors: createdColors)
        for id in state.commonOrder {
            guard let token = state.object(id)?.modelDataToken, let model = state.modelData(token) else { continue }
            let previous = description.objects.first { $0.id == id }
            let meshes = model.shapes.map { shape in
                (shape.prepared as? WPEParityModelDataMetalShape)?.mesh
                    ?? WPEParitySceneModelMesh(material: nil, shader: "", blend: .normal)
            }
            let frameReads = model.shapes.reduce(into: [String: [WPEResourceID]]()) { result, shape in
                guard let prepared = shape.prepared as? WPEParityModelDataMetalShape,
                      let path = prepared.mesh.material?.materialPath else { return }
                result[path] = prepared.frameReads
            }
            let object = WPEParitySceneObject(
                id: id, kind: .model(.init(meshes: meshes)), sortKey: previous?.sortKey ?? 0,
                visible: state.isVisible(id), width: previous?.width ?? 1, height: previous?.height ?? 1,
                parentID: previous?.parentID, materialFrameReads: frameReads
            )
            if let index = description.objects.firstIndex(where: { $0.id == id }) {
                description.objects[index] = object
            } else {
                description.objects.append(object)
            }
        }
        // Script parents: groups are not scene objects, so the nearest object ancestor owns the child.
        let objectIDs = Set(description.objects.map(\.id))
        for index in description.objects.indices {
            let id = description.objects[index].id
            guard state.index(of: id) != nil else { continue }
            var seen: Set<String> = [id]
            var parent = state.parentID(of: id)
            while let current = parent, !objectIDs.contains(current), seen.insert(current).inserted {
                parent = state.parentID(of: current)
            }
            description.objects[index].parentID = parent.flatMap { objectIDs.contains($0) ? $0 : nil }
        }
        description.transparentOrder = state.transparentOrder
        let commonRanks = Dictionary(uniqueKeysWithValues: state.commonOrder.enumerated().map { ($0.element, $0.offset) })
        for index in description.objects.indices {
            if let rank = commonRanks[description.objects[index].id] {
                description.objects[index].sortKey = rank
            }
            let previous = description.objects[index]
            guard let text = texts[previous.id] else { continue }
            var updated = WPEParitySceneObject.text(text, sortKey: previous.sortKey, visible: previous.visible,
                                                    parentID: previous.parentID, effects: previous.effects)
            updated.dependencyTarget = previous.dependencyTarget
            updated.materialFrameReads = previous.materialFrameReads
            description.objects[index] = updated
        }
        var layout = try Self.layout(Self.loaded(description),
                                     post: post, scene: scene, physicalBackbufferSize: physicalBackbufferSize,
                                     physicalCanvasSize: physicalCanvasSize, pixelScale: pixelScale, cache: &cache)
        for (operation, draw) in layout.frames[0].draws {
            guard case let .scene(draw) = draw, draw.geometry == .modelMesh,
                  let token = state.object(draw.objectID)?.modelDataToken, let model = state.modelData(token),
                  let index = WPEParitySceneModel.meshIndex(draw.pass, objectID: draw.objectID),
                  model.shapes.indices.contains(index) else { continue }
            layout.modelDataShapes[operation] = model.shapes[index]
        }
        return layout
    }

    /// New admitted model layers join the existing transform tree. Their own live fields remain in State.
    /// The product create transaction only admits configuration whose parent/placement metadata it prepared.
    func modelDataTransforms(state: WPEParitySceneState, existing: WPEParityLayerTransformSet)
        -> WPEParityLayerTransformSet {
        var transforms = Array(existing.layers.values)
        let loaded = Set(transforms.map(\.id))
        for id in state.commonOrder where !loaded.contains(id) {
            guard let object = state.object(id) else { continue }
            if let templateID = object.templateID, var transform = existing.layers[templateID] {
                // Size, alignment, parallax depth and perspective come from the template.
                (transform.id, transform.origin) = (id, object.origin)
                (transform.angles, transform.scale) = (object.angles, object.scale)
                transforms.append(transform)
                continue
            }
            if let image = object.createdImage {
                guard let description = scene.createdImageObject(id: id, image: image) else { continue }
                transforms.append(WPEParityLayerTransform(
                    id: id, origin: object.origin, angles: object.angles, scale: object.scale,
                    size: SIMD2(Float(description.width), Float(description.height)), perspective: image.perspective
                ))
                continue
            }
            guard object.modelDataToken != nil else { continue }
            var transform = WPEParityLayerTransform(id: id, origin: object.origin, angles: object.angles,
                                                    scale: object.scale)
            if case let .vector(perspective)? = state.scriptField("perspective", of: id) {
                transform.perspective = perspective.x != 0
            }
            transforms.append(transform)
        }
        for index in transforms.indices where state.index(of: transforms[index].id) != nil {
            let id = transforms[index].id
            (transforms[index].parentID, transforms[index].attachment) = (state.parentID(of: id), state.attachment(of: id))
        }
        return WPEParityLayerTransformSet(camera: existing.camera, layers: transforms,
                                          puppetModels: scene.puppetModels, paths: existing.paths,
                                          pathDeforms: existing.pathDeforms)
    }

    /// Resolve a function's own declaration through the same physical sizing and identity rules as draws.
    /// This uses immutable plan metadata, so a host callback does not re-borrow the live SceneState inout.
    func materialFunctionResources(_ key: WPEParitySceneState.EffectKey, names: [String],
                                   texts: [String: WPEParitySceneText]) -> [WPEResourceID]? {
        let description = scene.scene(textSizes: texts.mapValues { $0.layout.fboSize },
                                      logicalViewport: SIMD2(width, height))
        guard var object = description.objects.first(where: { $0.id == key.objectID }),
              let index = object.effects.firstIndex(where: { $0.id == key.effectID }) else { return nil }
        for fbo in object.effects[index].fbos.indices {
            let declaration = object.effects[index].fbos[fbo]
            let size = declaration.sizing?.layerSize ?? SIMD2(object.width, object.height)
            object.effects[index].fbos[fbo] = declaration.resized(layerWidth: size.x, layerHeight: size.y,
                                                                  physicalCanvasSize: physicalCanvasSize,
                                                                  pixelScale: pixelScale)
        }
        let effect = object.effects[index]
        return names.map { WPEParitySceneResource.resolvedFBO(object: object, effect: effect, name: $0) }
    }

    /// Resolve requests before draw readiness: an undeclared target must not make its own reader disappear.
    /// All resident effect sets participate; optimized-out slots and failed programs request nothing.
    func requestsMipMappedFrameBuffer(
        in probes: [(frame: WPEParityFrame, programs: [Int: WPEParityProgram], skipped: [Int: WPEParityFrameSkip])],
        artifacts: [WPEHLSLProgram: Result<WPEParityShaderArtifact, WPEParityFrameSkip>]
    ) -> Bool {
        struct CheckedDraw: Hashable {
            let draw: WPEParitySceneDraw
            let imported: Int
        }
        let mip = WPEResourceID("_rt_MipMappedFrameBuffer")
        // A scene draw's binding depends only on the draw and its frame's imported resources: check each pair once.
        var importedSets: [Set<WPEResourceID>: Int] = [:]
        var checked: Set<CheckedDraw> = []
        for probe in probes {
            let imported = Set(probe.frame.resources.filter { $0.lifetime == .imported }.map(\.id))
            let importedID = importedSets[imported] ?? importedSets.count
            importedSets[imported] = importedID
            let unchecked = probe.programs.compactMap { index, program -> (Int, WPEParityShaderArtifact)? in
                guard case let .scene(draw)? = probe.frame.draws[index],
                      case let .success(artifact)? = artifacts[program.hlsl],
                      checked.insert(CheckedDraw(draw: draw, imported: importedID)).inserted else { return nil }
                return (index, artifact)
            }
            guard !unchecked.isEmpty else { continue }
            let bindings = WPEParityProgramBuilder.bindings(frame: probe.frame, scene: scene,
                                                            drawIndices: Set(unchecked.map(\.0)))
            for (index, artifact) in unchecked {
                guard let binding = bindings[index] else { continue }
                let resources = artifact.vertex.reflection.resources + artifact.fragment.reflection.resources
                if resources.contains(where: {
                    $0.kind == .texture && binding.textures[Int32($0.register)] == .resource(mip)
                }) {
                    return true
                }
            }
        }
        return false
    }

    /// Frame 0 of effect sets that between them put every effect pass in each place it can draw to: every effect
    /// on, every effect off, and for each position `m`, only effect `m` of each layer, with and without the layers
    /// that have children dropping theirs.
    func probeFrames() throws -> [(frame: WPEParityFrame, programs: [Int: WPEParityProgram], skipped: [Int: WPEParityFrameSkip])] {
        let parents = Set(scene.scene.objects.compactMap(\.parentID))
        let depth = scene.scene.objects.map(\.effects.count).max() ?? 0
        let positions = Dictionary(scene.scene.objects.map { object in
            (object.id, Dictionary(object.effects.enumerated().map { ($1.id, $0) }) { first, _ in first })
        }) { first, _ in first }
        var sets: [(String, String) -> Bool] = [{ _, _ in true }, { _, _ in false }]
        for position in 0 ..< depth {
            sets.append { positions[$0]?[$1] == position }
            sets.append { !parents.contains($0) && positions[$0]?[$1] == position }
        }
        var cache = programCache
        var seen: Set<[WPEPassIdentity]> = []
        var enabledSets: Set<[Bool]> = []
        let variants = Self.postVariants(post)
        var probes: [(frame: WPEParityFrame, programs: [Int: WPEParityProgram], skipped: [Int: WPEParityFrameSkip])] = []
        for visible in sets {
            // A set enabling the same effects as an earlier one composes the same frames, which `seen` would drop.
            let enabled = scene.scene.objects.flatMap { object in object.effects.map { visible(object.id, $0.id) } }
            guard enabledSets.insert(enabled).inserted else { continue }
            let description = Self.loaded(scene.scene(effectVisible: visible, logicalViewport: SIMD2(width, height)))
            for frame in try WPEParityFrameComposer.compose(
                scene: description, posts: variants, physicalBackbufferSize: physicalBackbufferSize,
                physicalCanvasSize: physicalCanvasSize, pixelScale: pixelScale
            ) {
                guard seen.insert(frame.operations.map(\.pass)).inserted else { continue }
                let resolved = Self.programs(frame, scene: scene, cache: &cache)
                probes.append((frame, resolved.programs, resolved.skipped))
            }
        }
        return probes
    }

    private static func postVariants(_ post: WPEParityPostProcessConfig) -> [WPEParityPostProcessConfig] {
        guard post.userBloomEnabled else { return [post] }
        var enabled = post, disabled = post
        enabled.sceneBloomEnabled = true
        enabled.objectTableNonEmpty = true
        if enabled.hdrEnabled {
            // The largest layout contains every downsample, linear/cubic upsample and terminal program needed
            // by smaller active N. Reuse this existing probe rather than repeatedly composing the whole scene.
            enabled.bloomSettings.hdrIterations = enabled.hdrBloomCapacity
        }
        disabled.sceneBloomEnabled = false
        return [enabled, disabled]
    }

    /// WPE loads hidden objects too; the renderer skips their operations while they stay hidden.
    private static func loaded(_ scene: WPEParitySceneDescription) -> WPEParitySceneDescription {
        var description = scene
        for index in description.objects.indices {
            description.objects[index].visible = true
        }
        return description
    }

    private static func layout(_ description: WPEParitySceneDescription, post: WPEParityPostProcessConfig,
                               scene: WPEParityProgramScene,
                               physicalBackbufferSize: SIMD2<Int>,
                               physicalCanvasSize: @escaping @Sendable (SIMD2<Int>) -> SIMD2<Int>,
                               pixelScale: Double,
                               cache: inout [WPEParityProgramKey: Result<WPEParityProgram, WPEParityFrameSkip>])
        throws -> WPEParityFrameLayout {
        let frame = try WPEParityFrameComposer.compose(
            scene: description, post: post, physicalBackbufferSize: physicalBackbufferSize,
            physicalCanvasSize: physicalCanvasSize, pixelScale: pixelScale
        )
        let (programs, skipped) = Self.programs(frame, scene: scene, cache: &cache)
        return WPEParityFrameLayout(post: post, frames: [frame], programs: programs,
                                    bindings: [WPEParityProgramBuilder.bindings(frame: frame, scene: scene, description: description)],
                                    skipped: skipped, volumetricLights: description.volumetricLights)
    }

    private static func programs(_ frame: WPEParityFrame, scene: WPEParityProgramScene,
                                 cache: inout [WPEParityProgramKey: Result<WPEParityProgram, WPEParityFrameSkip>])
        -> (programs: [Int: WPEParityProgram], skipped: [Int: WPEParityFrameSkip]) {
        var programs: [Int: WPEParityProgram] = [:]
        var skipped: [Int: WPEParityFrameSkip] = [:]
        for (index, draw) in frame.draws {
            let key = WPEParityProgramKey(draw)
            let result = cache[key] ?? {
                guard let description = WPEParityProgramBuilder.description(of: draw, scene: scene) else {
                    return .failure(.noMaterial)
                }
                do {
                    return try .success(WPEParityProgramResolver.resolve(description, sources: scene.assets))
                } catch {
                    return .failure(.program("\(description.material.shader): \(error)"))
                }
            }()
            cache[key] = result
            switch result {
            case let .success(program): programs[index] = program
            case let .failure(skip): skipped[index] = skip
            }
        }
        return (programs, skipped)
    }
}
#endif
