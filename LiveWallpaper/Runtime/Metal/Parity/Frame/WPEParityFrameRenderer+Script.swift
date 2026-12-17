#if !LITE_BUILD
import Foundation
import LiveWallpaperProWPE
import Metal
import simd

extension WPEParityFrameRenderer {
    /// Writes a user-property change between frames; changed text layers are re-laid now. `changedJSON` holds the
    /// changed project properties, `mergedJSON` all of them (1401731d0.c:143-840).
    func applyUserProperties(_ update: WPEParityUserPropertyUpdate, changedJSON: String = "{}",
                             mergedJSON: String = "{}") throws {
        try replaceConditionalProperties(changed: Self.propertySnapshot(changedJSON),
                                         merged: Self.propertySnapshot(mergedJSON))
        update.apply(to: &instance.state)
        let updatedBloom = bloomSettingsFromState(update.bloom)
        if updatedBloom != instance.bloom {
            instance.bloom = updatedBloom
            repackBloom()
        }
        if !update.texts.isEmpty {
            discardSupersededFailedTexts()
        }
        for text in update.texts {
            textRequests.append(.init(text))
            for (name, value) in WPEParityTextFields.seed(text) {
                instance.state.setScriptField(name, of: text.id, to: value, invalidating: .textLayout)
            }
        }
        instance.script?.applyUserProperties(changedJSON: changedJSON, mergedJSON: mergedJSON, state: &instance.state)
    }

    static func propertySnapshot(_ json: String) throws -> WPESceneJSONValue {
        let raw = try JSONSerialization.jsonObject(with: Data(json.utf8))
        guard let value = WPESceneJSONValue(jsonValue: raw), case .object = value else {
            throw WPEParityFrameRenderError.invalidUserProperties
        }
        return value
    }

    /// Prepare all immutable texture replacements and their existing readers before adopting them. Native
    /// reload destroys its old resources before its placeholder fallback; matching that failure path is still
    /// open. A failed Mac preparation currently leaves the valid cohort intact and rejects the product commit.
    func replaceConditionalProperties(changed: WPESceneJSONValue, merged: WPESceneJSONValue) throws {
        let prepared = try planner.preparingConditionalProperties(changed: changed, merged: merged)
        var candidate = prepared.planner
        guard !prepared.affectedOperations.isEmpty else {
            planner = candidate
            return
        }
        let current = graphs.layout
        let affectedNames = Set(Self.drawNames(current.frames[0]).compactMap { index, name in
            prepared.affectedOperations.contains(index) ? name : nil
        })
        let reuse = Layout(planned: current.planned, effects: current.effects,
                           draws: current.draws.filter { !prepared.affectedOperations.contains($0.key) },
                           skipped: current.skipped, fade: current.fade)
        let planned = try plan.layout(effects: instance.state, texts: candidate.texts,
                                      mipMappedFrameBufferRequested: mipMappedFrameBufferRequested)
        let layout = try Self.makeLayout(planned, effects: instance.state.effectVisibility, artifacts: artifacts,
                                         planner: &candidate, encoder: drawEncoder,
                                         state: instance.state, reusing: reuse)
        for (index, name) in Self.drawNames(planned.frames[0])
            where affectedNames.contains(name) && planned.programs[index] != nil && layout.draws[index] == nil {
            throw layout.skipped[index] ?? WPEParityFrameSkip.noMaterial
        }
        try installGraphs(layout, cachePrevious: false)
        planner = candidate
        packedConstants.removeAll()
        fadeConstants.removeAll()
        repackBloom()
    }

    /// Runs `script`'s init against the loaded state; its events and update then run inside every frame.
    func attachScript(_ script: WPEParitySceneScript) throws {
        instance.script = script
        script.engine.videoTextureHandler = scriptVideoCommand
        wireScriptHandlers(script.engine)
        try script.start(state: &instance.state)
    }

    func wireScriptHandlers(_ engine: WPEParityScriptEngine) {
        engine.materialFunctionHandler = scriptMaterialFunction
        engine.transformMatrixHandler = scriptTransformMatrix
        engine.worldMatrixHandler = scriptWorldMatrix
        engine.textureAnimationHandler = scriptTextureAnimation
        engine.animationLayerHandler = scriptAnimationLayer
        engine.puppetHandler = scriptPuppet
        engine.particleSystemHandler = scriptParticleSystem
        engine.pathHandler = { [weak self] id, item, command, value, visible, cameraVisible, daytime in
            self?.instance.cameraQueues[id]?.command(command, item: item, value: value, visible: visible,
                                                     cameraVisible: cameraVisible, daytime: daytime)
        }
        engine.propertyAnimationLookup = { [animations = instance.animations] in
            animations.animation(objectID: $0, pass: $1, name: $2)
        }
        engine.modelDataAdmissionHandler = scriptModelDataAdmission
        engine.perspectiveCanvasHandler = { [weak self] _ in
            guard let self, plan.scene.engineFlags.orthographicProjection else { return nil }
            return try? instance.camera.perspectiveCanvas()
        }
    }

    var scriptModelDataProvider: WPEParityScriptModelDataProvider {
        WPEParityModelDataLayerAdmission.provider(plan: plan, device: device, admitShape: scriptModelDataAdmission)
    }

    /// Immutable loader inputs survive renderer resize without keeping its old graph or resource owner alive.
    var scriptModelDataAdmission:
        (WPEParitySceneModelData.Shape, WPEParityModelDataMutation) throws -> (any WPEParityModelDataPreparedShape)? {
        let plan = plan
        let artifacts = artifacts
        let device = device
        return { shape, mutation in
            try WPEParityModelDataMetalShape.prepare(shape, mutation: mutation, plan: plan,
                                                     artifacts: artifacts, device: device)
        }
    }

    /// Loads a `general.precache` material as a ModelData program so a later createModelData finds its shader.
    nonisolated(nonsending) func precacheMaterial(
        _ path: String, shaders: WPEParityFrameShaderSource
    ) async throws {
        guard plan.scene.modelDataMesh(materialPath: path) != nil else {
            throw WPEParityModelDataFailure.native(1)
        }
        let program = try WPEParityModelDataMetalShape.program(materialPath: path, plan: plan)
        if case .success? = artifacts[program.hlsl] {
            return
        }
        let artifact = try await shaders.artifact(for: program)
        artifacts[program.hlsl] = .success(artifact)
    }

    /// Compiles the programs a script-created image layer of `model` draws with, as a candidate layout plans them.
    nonisolated(nonsending) func precacheCreatedImage(
        _ model: String, shaders: WPEParityFrameShaderSource
    ) async throws {
        let image = WPEParitySceneState.CreatedImage(model: model, size: nil, perspective: false)
        guard let description = plan.scene.createdImageObject(id: "", image: image) else {
            throw WPEParityModelDataFailure.safety("image model \(model) is unavailable")
        }
        var candidate = instance.state
        let id = try String(candidate.appendImageLayer(image, id: nil, transparent: description.transparentMember,
                                                       fullscreen: description.fullscreen) { _ in })
        let planned = try plan.layout(effects: candidate, texts: planner.texts)
        for (index, program) in planned.programs where planned.frames[0].owners[index] == id {
            if case .success? = artifacts[program.hlsl] {
                continue
            }
            artifacts[program.hlsl] = try await .success(shaders.artifact(for: program))
        }
    }

    /// Warm leaf images and childless sound layers use the common post-update removal path; a removed sound
    /// stops through `takeSoundVisibility`. Other class destructors and dependent owners stay rejected.
    var scriptLayerRemovalAdmission: (String, UInt32?) -> Bool {
        // The engine continues through renderer replacement. Capture immutable loaded-class metadata,
        // without keeping the old renderer/Metal owners alive or consulting a dead weak renderer.
        let objects = plan.scene.scene.objects
        let parents = plan.document.objectParentByID
        let videoIDs = objects.filter { videos.hasOwner($0.id) }.map(\.id)
        let loadedIDs = plan.state.loadedIDs
        let soundIDs = Set(plan.document.soundObjects.map(\.id))
        return { id, modelDataToken in
            // Created image clones own no class resource beyond their template's shared images.
            if modelDataToken != nil || !loadedIDs.contains(id) {
                return true
            }
            // Sounds are not scene objects (no draw), so they can never be a dependency target.
            if soundIDs.contains(id) {
                return !parents.values.contains(id)
            }
            guard let object = objects.first(where: { $0.id == id }), case .image = object.kind,
                  object.puppet == nil, !videoIDs.contains(id), !parents.values.contains(id),
                  !object.dependencyTarget else { return false }
            return true
        }
    }

    func attachMedia(_ mailbox: WPESceneMediaEventMailbox?, generation: Int) {
        instance.media = mailbox
        instance.mediaGeneration = generation
    }

    /// The same accepted input supplies both textures and script properties/events before animation and update.
    func consumeMediaInputs() {
        guard let media = instance.media else { return }
        for input in media.drainParityInputs(generation: instance.mediaGeneration) {
            if let textures = input.textures {
                instance.mediaTextures = textures
                mediaCrops.removeAll()
            }
            #if DEBUG
            instance.mediaDiagnostics = input.diagnostics
            #endif
            instance.script?.applyMedia(properties: input.systemProperties, events: input.events, state: &instance.state)
        }
    }

    /// Like the native cache name, round(aspect × 10) tells crops of one image apart.
    struct MediaCrop: Hashable {
        let image: ObjectIdentifier
        let tenths: Int
    }

    /// The snapshot image centre-cropped to the slot `aspect` (width / height); whole for keepaspect (nil).
    func croppedMediaTexture(_ kind: WPEMediaSystemTexture, aspect: Float?) -> MTLTexture? {
        guard let image = instance.mediaTextures?.texture(for: kind) else { return nil }
        guard let aspect else { return image }
        let key = MediaCrop(image: ObjectIdentifier(image), tenths: Int((aspect * 10).rounded()))
        if let cropped = mediaCrops[key] {
            return cropped
        }
        let rect = WPEUserShortcutIconImage.cropRect(width: image.width, height: image.height, aspect: aspect)
        guard rect.width != image.width || rect.height != image.height else { return image }
        guard rect.width > 0, rect.height > 0 else { return nil }
        // The image holds straight sRGB-encoded RGBA8; a byte copy keeps both, a CGContext redraw would premultiply.
        var rgba = [UInt8](repeating: 0, count: rect.width * rect.height * 4)
        image.getBytes(&rgba, bytesPerRow: rect.width * 4,
                       from: MTLRegionMake2D(rect.x, rect.y, rect.width, rect.height), mipmapLevel: 0)
        let cropped = WPEUserShortcutIconStore.makeTexture(
            from: WPEUserShortcutIconImage(rgba: rgba, width: rect.width, height: rect.height), device: device
        )
        mediaCrops[key] = cropped
        return cropped
    }

    /// Event 3 to every binding; later frames run no script.
    func destroyScript() {
        instance.script?.engine.destroy(state: &instance.state)
        instance.script = nil
    }

    func activateCamera() {
        let chosen = instance.script?.engine.activeCameraID.flatMap { instance.state.isVisible($0) ? $0 : nil }
        let active = chosen ?? WPEParityCamera.activeObjectID(document: plan.document, state: instance.state)
        guard active != instance.activeCameraID else { return }
        layersMoved = true
        if let previous = instance.activeCameraID {
            instance.script?.engine.cameraEvent("cameradeactivated", camera: previous, state: &instance.state)
        }
        instance.activeCameraID = active
        if let active {
            instance.script?.engine.cameraEvent("cameraactivated", camera: active, state: &instance.state)
        }
    }

    /// Object updates precede camera selection; scripts/animations of this frame affect the next selection.
    /// The last effectively visible camera owns the world pose. Root paths hold while an object is active.
    func selectCamera(dt: Float) {
        let active = instance.activeCameraID
        var selected = rootCamera
        if let canvas = automaticCanvas {
            selected.size = canvas.size
        }
        if case let .vector(value)? = instance.state.scriptField("perspectiveoverridefov", of: "") {
            selected.perspectiveFOV = value.x
        }
        // 1891a0 selects effective O148 from raw O140; 183a70 reads near/far before the manager tick.
        // Camera objects and queues may replace only effective FOV after this canonical snapshot.
        if selected.scenePerspective != nil {
            if case let .vector(value)? = instance.state.scriptField("fov", of: "") {
                selected.scenePerspective?.fov = value.x
            }
            if case let .vector(value)? = instance.state.scriptField("nearz", of: "") {
                selected.scenePerspective?.near = value.x
            }
            if case let .vector(value)? = instance.state.scriptField("farz", of: "") {
                selected.scenePerspective?.far = value.x
            }
        }
        var sceneZoom = generalZoom
        if case let .vector(value)? = instance.state.scriptField("zoom", of: "") {
            sceneZoom = value.x
        }
        if let active {
            selected = selected.applyingObject(world: layers.world(active), objectID: active, document: plan.document,
                                               state: instance.state, generalZoom: sceneZoom)
            if let queue = instance.cameraQueues[active], queue.selectedIndex != nil {
                selected.zoom = sceneZoom * (queue.selectedZoom ?? 1)
                if selected.scenePerspective != nil {
                    selected.scenePerspective?.fov = queue.selectedFOV ?? 50
                }
            }
        } else {
            instance.cameraPose = instance.cameraPaths.advance(dt: dt)
            if let pose = instance.cameraPose {
                selected = selected.posed(pose, generalZoom: sceneZoom)
            } else {
                // 1401891a0.c:72-75, :132-139: without a path, pose and zoom are the root values.
                func root(_ name: String) -> SIMD4<Float>? {
                    guard case let .vector(value)? = instance.state.scriptField("cameraTransforms.\(name)", of: "") else {
                        return nil
                    }
                    return value
                }
                func vector(_ name: String, _ fallback: SIMD3<Float>) -> SIMD3<Float> {
                    root(name).map { SIMD3($0.x, $0.y, $0.z) } ?? fallback
                }
                let pose = WPEParityCameraPose(eye: vector("eye", rootCamera.eye), center: vector("center", rootCamera.center),
                                               up: vector("up", rootCamera.up), zoom: root("zoom")?.x ?? 1)
                selected = selected.posed(pose, generalZoom: sceneZoom)
            }
        }
        selected.shake = cameraShake
        selected = selected.shaken(time: instance.clock.timeUniform)
        if instance.camera != selected {
            layersMoved = true
        }
        instance.camera = selected
    }

    var automaticCanvas: (id: String, size: SIMD2<Float>)? {
        guard let autoID = WPEParityCamera.autoLayerID(plan.document, state: instance.state) else { return nil }
        if case let .vector(size)? = instance.state.scriptField("size", of: autoID) {
            return (autoID, SIMD2(size.x, size.y))
        }
        return layers.layers[autoID].map { (autoID, $0.size) }
    }

    func applyAutomaticCanvas() {
        guard let canvas = automaticCanvas else { return }
        instance.state.set(.origin, of: canvas.id, to: SIMD4(lowHalf: canvas.size / 2, highHalf: .zero))
        if instance.camera.size != canvas.size {
            instance.camera.size = canvas.size
            layersMoved = true
        }
    }

    var sceneForces: WPEParityPuppetAnimator.SceneForces {
        var forces = plan.document.paritySeeds.forces
        forces.time = instance.clock.timeUniform
        if let canvas = automaticCanvas {
            forces.orthogonalWidth = canvas.size.x
        }
        func field(_ name: String) -> SIMD4<Float>? {
            guard case let .vector(value)? = instance.state.scriptField(name, of: "") else { return nil }
            return value
        }
        if let value = field("gravitydirection") {
            forces.gravityDirection = SIMD3(value.x, value.y, value.z)
        }
        if let value = field("winddirection") {
            forces.windDirection = SIMD3(value.x, value.y, value.z)
        }
        forces.gravityStrength = field("gravitystrength")?.x ?? forces.gravityStrength
        forces.windStrength = field("windstrength")?.x ?? forces.windStrength
        forces.windEnabled = field("windenabled").map { $0.x != 0 } ?? forces.windEnabled
        return forces
    }

    /// One common-scene sweep shares the native scene RNG across particle and camera queue consumers.
    func updateSceneObjects(camera: WPEParityCamera, timeOfDay: Float, particleCursor: SIMD2<Float>) {
        instance.particles.beginFrame()
        instance.particles.collectImages()
        instance.particles.scene.applyScriptInstanceFields(state: instance.state)
        if let canvas = automaticCanvas {
            instance.particles.scene.resizeAutomaticCanvas(canvas.size)
        }
        let viewProjection = camera.projection * camera.view
        // `audio` advances later in the frame, so particles read the previous frame's spectrum.
        let spectrum = instance.audio.bands16
        let paths = Self.particlePaths(layers)
        for id in instance.state.commonOrder {
            if let queue = instance.cameraQueues[id] {
                if let output = queue.advance(dt: instance.clock.frametime, daytime: timeOfDay, world: layers.world(id),
                                              orthographic: plan.scene.engineFlags.orthographicProjection,
                                              active: instance.activeCameraID == id, state: &instance.state) {
                    instance.state.set(.origin, of: id, to: SIMD4(output.origin, 0))
                    instance.state.set(.angles, of: id, to: SIMD4(output.angles, 0))
                    applyTransforms()
                }
                for event in queue.firedEvents {
                    if let payload = event.payloadJSON {
                        instance.script?.engine.pathAnimationEvent(camera: id, payloadJSON: payload, state: &instance.state)
                    } else {
                        instance.script?.engine.cameraEvent(event.type, camera: id,
                                                            path: event.path.map { ($0.name, $0.id) },
                                                            state: &instance.state)
                    }
                }
                queue.applyCompletionDisable(state: &instance.state, engine: instance.script?.engine)
            } else if instance.particles.scene.liveCount(id) != nil {
                let frame = instance.state.isVisible(id)
                    ? WPEParityParticleFrameContext(time: instance.clock.timeUniform, cursor: particleCursor,
                                                    viewProjection: viewProjection, objectMatrix: layers.world(id),
                                                    timeOfDay: timeOfDay, previousFrametime: instance.clock.previousFrametime,
                                                    frametime: instance.clock.frametime,
                                                    spectrumLeft: spectrum.left, spectrumRight: spectrum.right,
                                                    cameraEye: camera.eyePosition, paths: paths,
                                                    images: instance.particles.images(of: id, layers: layers, puppets: instance.puppets),
                                                    collisionModels: instance.particles.collisionModels(of: id, layers: layers,
                                                                                                        puppets: instance.puppets),
                                                    staticCollisionModels: instance.particles.staticCollisionModels(of: id, layers: layers),
                                                    sceneFrame: UInt32(truncatingIfNeeded: instance.frameIndex))
                    : nil
                instance.particles.scene.advance(objectID: id, dt: instance.clock.frametime, frame: frame)
                instance.particles.markStaleImages(of: id)
            }
        }
    }

    func applyLayerFields() {
        guard seenLayerFields != instance.state.scriptFieldsGeneration else { return }
        if layers.applyFields(state: instance.state) {
            layersMoved = true
        }
        seenLayerFields = instance.state.scriptFieldsGeneration
    }

    /// Only changed fields are pushed: replaying an unchanged blendin would re-arm a ramp the animator finished.
    func applyAnimationLayerFields() {
        guard seenAnimationLayerFields != instance.state.scriptFieldsGeneration else { return }
        seenAnimationLayerFields = instance.state.scriptFieldsGeneration
        if animationLayerFields?.membership != instance.state.membershipGeneration {
            animationLayerFields = (instance.state.membershipGeneration, makeAnimationLayerFields())
        }
        for layer in animationLayerFields?.layers ?? [] {
            var changed: [String: WPEParitySceneState.ScriptValue] = [:]
            for field in layer.fields {
                guard let value = instance.state.scriptFields[field.key],
                      value != (instance.pushedAnimationLayerFields[field.key] ?? field.seed) else { continue }
                instance.pushedAnimationLayerFields[field.key] = value
                changed[field.name] = value
            }
            guard !changed.isEmpty else { continue }
            func float(_ name: String) -> Float? {
                guard case let .vector(value)? = changed[name] else { return nil }
                return value.x
            }
            func flag(_ name: String) -> Bool? {
                float(name).map { $0 != 0 }
            }
            var name: String?
            if case let .string(value)? = changed["name"] {
                name = value
            }
            instance.puppets[layer.objectID]?.updateLayer(at: layer.sceneIndex, enabled: flag("visible"), rate: float("rate"),
                                                 blend: float("blend"), name: name, additive: flag("additive"),
                                                 blendIn: flag("blendin"), blendOut: flag("blendout"),
                                                 blendTime: float("blendtime"))
        }
    }

    private func makeAnimationLayerFields() -> [AnimationLayerFields] {
        #if DEBUG
        animationLayerFieldIndexBuilds += 1
        #endif
        let authored = Dictionary(plan.document.imageObjects.map { ($0.id, $0.animationLayers) }) { first, _ in first }
        func scalar(_ value: Double) -> WPEParitySceneState.ScriptValue {
            .vector(SIMD4(Float(value), 0, 0, 0))
        }
        var result: [AnimationLayerFields] = []
        for (id, puppet) in instance.puppets {
            let scenes = authored[id] ?? []
            for layer in puppet.layers where scenes.indices.contains(layer.sceneIndex) {
                let scene = scenes[layer.sceneIndex]
                let seeds: [(String, WPEParitySceneState.ScriptValue)] = [
                    ("visible", scalar(scene.visible ? 1 : 0)), ("additive", scalar(scene.additive ? 1 : 0)),
                    ("blendin", scalar(scene.blendIn ? 1 : 0)), ("blendout", scalar(scene.blendOut ? 1 : 0)),
                    ("name", .string(scene.name)), ("rate", scalar(scene.rate)), ("blend", scalar(scene.blend)),
                    ("blendtime", scalar(scene.blendTime)),
                ]
                let fields = seeds.map { name, seed in
                    (name: name, seed: seed, key: WPEParitySceneState.ScriptFieldKey(
                        objectID: id, name: "animationlayers.\(layer.sceneIndex).\(name)"
                    ))
                }
                result.append(AnimationLayerFields(objectID: id, sceneIndex: layer.sceneIndex, fields: fields))
            }
        }
        return result
    }

    /// Bloom fields share canonical State with scripts and accepted document deltas.
    /// A full settings snapshot must not replace unchanged or rejected seeds over live values.
    private func bloomSettingsFromState(_ source: WPEParityBloomSettings) -> WPEParityBloomSettings {
        var settings = source
        if case let .vector(value)? = instance.state.scriptField("bloomstrength", of: "") {
            settings.strength = value.x
        }
        if case let .vector(value)? = instance.state.scriptField("bloomthreshold", of: "") {
            settings.threshold = value.x
        }
        if case let .vector(value)? = instance.state.scriptField("bloomhdrstrength", of: "") {
            settings.hdrStrength = value.x
        }
        if case let .vector(value)? = instance.state.scriptField("bloomhdrthreshold", of: "") {
            settings.hdrThreshold = value.x
        }
        if case let .vector(value)? = instance.state.scriptField("bloomhdrfeather", of: "") {
            settings.hdrFeather = value.x
        }
        if case let .vector(value)? = instance.state.scriptField("bloomhdrscatter", of: "") {
            settings.hdrScatter = value.x
        }
        if case let .integer(value)? = instance.state.scriptField("bloomhdriterations", of: "") {
            settings.hdrIterations = Int(value)
        }
        if case let .vector(value)? = instance.state.scriptField("bloomtint", of: "") {
            settings.tint = SIMD3(value.x, value.y, value.z)
        }
        return settings
    }

    /// LDR/HDR bloom fields scripts wrote, rebuilt after the tick (14017fa70.c:478-481).
    func applyScriptBloom() {
        guard instance.state.generation(.bloom) != instance.seenScriptBloom else { return }
        instance.seenScriptBloom = instance.state.generation(.bloom)
        let settings = bloomSettingsFromState(instance.bloom)
        guard settings != instance.bloom else { return }
        instance.bloom = settings
        repackBloom()
    }

    /// Scene colour terms are consumed after the script tick, before this frame's lighting constants are packed.
    /// The shadow layout follows `camera`'s eye and forward, so it is rebuilt every frame (140190c80.c:938-967).
    func applyScriptLighting(camera: WPEParityCamera) throws {
        let quality = plan.scene.engineFlags.shadowQuality
        let atlasID = WPEParitySceneResource.shadowAtlas
        let shadows = quality != 0 && targets[atlasID] != nil
        let view = WPEParityUniformLights.ClusterView(camera: camera)
        guard shadows || instance.seenScriptLighting != instance.state.generation(.lighting)
            || seenLightTransforms != instance.state.transformGeneration || seenLightVisibility != instance.state.visibilityGeneration
            || layers.hasAttachments || lights.viewProjection != view.viewProjection else { return }
        var lights = WPEParityUniformLights(document: plan.document, transforms: layers, state: instance.state,
                                            shadowQuality: quality, view: view)
        if shadows {
            let layout = WPEParityShadowLayout(
                casters: lights.shadowCasters, transforms: layers, state: instance.state, quality: quality,
                eye: camera.eyePosition, forward: WPEParityUniformParallax.viewVectors(view: camera.view).forward,
                orthographic: plan.scene.engineFlags.orthographicProjection, previousAtlasSize: shadowLayout?.atlasSize
            )
            let batches = shadowLayout?.batches.count
            shadowLayout = layout
            if layout.batches.count != batches {
                reserveArena(for: graphs.layout)
            }
            if layout.atlasSize != .zero, let atlas = targets[atlasID],
               SIMD2(atlas.width, atlas.height) != layout.atlasSize {
                targets[atlasID] = try Self.makeTarget(
                    WPELogicalResource(id: atlasID, width: layout.atlasSize.x, height: layout.atlasSize.y,
                                       format: WPEParitySceneResource.depthFormat, lifetime: .imported),
                    device: device
                )
                retiredTextures.append(atlas)
            }
            lights.apply(layout)
        }
        self.lights = lights
        instance.seenScriptLighting = instance.state.generation(.lighting)
        seenLightTransforms = instance.state.transformGeneration
        seenLightVisibility = instance.state.visibilityGeneration
    }

    var scriptFieldDefaults: [WPEParitySceneState.ScriptFieldKey: WPEParitySceneState.ScriptValue] {
        var defaults: [WPEParitySceneState.ScriptFieldKey: WPEParitySceneState.ScriptValue] = [:]
        for text in planner.texts.values {
            for (name, value) in WPEParityTextFields.seed(text.object) {
                defaults[.init(objectID: text.object.id, name: name)] = value
            }
            defaults[.init(objectID: text.object.id, name: "size")] =
                .vector(SIMD4(lowHalf: text.scriptSize, highHalf: .zero))
        }
        for image in plan.document.imageObjects {
            guard let size = layers.layers[image.id]?.size else { continue }
            defaults[.init(objectID: image.id, name: "size")] = .vector(SIMD4(lowHalf: size, highHalf: .zero))
        }
        defaults.merge(videos.scriptFieldDefaults) { _, actual in actual }
        // Root zoom starts at 1 (140186c90.c:136); the root pose is the scene's root camera.
        defaults[.init(objectID: "", name: "cameraTransforms.eye")] = .vector(SIMD4(rootCamera.eye, 0))
        defaults[.init(objectID: "", name: "cameraTransforms.center")] = .vector(SIMD4(rootCamera.center, 0))
        defaults[.init(objectID: "", name: "cameraTransforms.up")] = .vector(SIMD4(rootCamera.up, 0))
        defaults[.init(objectID: "", name: "cameraTransforms.zoom")] = .vector(SIMD4(1, 0, 0, 0))
        return defaults
    }

    func takeSoundVisibility(_ body: (String, Bool) -> Void) {
        // Removal bumps only membership, and a removed object reads invisible.
        let generation = SIMD2(instance.state.visibilityGeneration, instance.state.membershipGeneration)
        guard seenSoundVisibility != generation else { return }
        for sound in plan.document.soundObjects {
            body(sound.id, instance.state.isVisible(sound.id))
        }
        seenSoundVisibility = generation
    }

    /// Sound volumes scripts wrote since the last call, by sound object; the runtime applies volume² × master.
    func takeScriptSoundVolumes(_ body: (String, Float) -> Void) {
        guard let script = instance.script, instance.state.generation(.soundGain) != instance.seenScriptSound else { return }
        instance.seenScriptSound = instance.state.generation(.soundGain)
        for id in script.soundIDs {
            if case let .vector(volume)? = instance.state.scriptField("volume", of: id) {
                body(id, volume.x)
            }
        }
    }

    /// These descriptors have no native onChanged hook; consume their stored fields at the next sound update.
    func takeScriptSoundBounds(_ body: (String, Double?, Double?) -> Void) {
        guard let script = instance.script, instance.seenSoundBoundsFields != instance.state.scriptFieldsGeneration else { return }
        instance.seenSoundBoundsFields = instance.state.scriptFieldsGeneration
        for id in script.soundIDs {
            let minimum: Double? = if case let .vector(value)? = instance.state.scriptField("mintime", of: id) {
                Double(value.x)
            } else {
                nil
            }
            let maximum: Double? = if case let .vector(value)? = instance.state.scriptField("maxtime", of: id) {
                Double(value.x)
            } else {
                nil
            }
            body(id, minimum, maximum)
        }
    }

    /// The cursor pass of the frame, before the animations (14017fa70.c:473-476).
    func runScriptEvents(_ script: WPEParitySceneScript, camera: WPEParityCamera, pointer: SIMD2<Float>,
                         edges: [(position: SIMD2<Float>, down: Bool)], buttonDown: Bool,
                         timeOfDay: Float) throws {
        var placed = layers
        placed.camera = camera
        try script.updateCursorTargets(state: instance.state, quad: { try cursorQuad($0, placed: placed) })
        for edge in edges {
            script.cursor(at: edge.position * logicalSize, world: camera.cursorWorld(normalizedPointer: edge.position),
                          leftDown: edge.down, timeOfDay: timeOfDay, state: &instance.state)
        }
        script.cursor(at: pointer * logicalSize, world: camera.cursorWorld(normalizedPointer: pointer),
                      leftDown: buttonDown, timeOfDay: timeOfDay, state: &instance.state)
    }

    /// A layer's mesh corners in client pixels, y down, with its frame's parallax (140189e10.c:124-156).
    func cursorQuad(_ id: String,
                    camera: WPEParityCamera) throws -> (SIMD2<Float>, SIMD2<Float>, SIMD2<Float>, SIMD2<Float>)? {
        var placed = layers
        placed.camera = camera
        return try cursorQuad(id, placed: placed)
    }

    /// `placed` is the frame's layer set already carrying the cursor pass's camera.
    func cursorQuad(_ id: String, placed: WPEParityLayerTransformSet)
        throws -> (SIMD2<Float>, SIMD2<Float>, SIMD2<Float>, SIMD2<Float>)? {
        guard let size = placed.layers[id]?.size, size.x > 0, size.y > 0 else { return nil }
        var model = placed.model(id)
        // A text box also takes its glyphs' anchor (1402585c0.c:35-148) and block offset (140256f20.c:302-325).
        if let text = texts[id] {
            let anchor = WPEParityTextMatrices.anchorOffset(text.object.anchor, margins: placed.camera.cropMargins,
                                                            orthographic: text.orthographic)
            model = WPEParityTextMatrices.layerModel(model, anchorOffset: anchor, blockOffset: text.layout.blockOffset)
        }
        let matrix = try placed.projection(id) * placed.view(id, parallax: instance.parallax.smoothed) * model
        let pixels = logicalSize
        func corner(_ x: Float, _ y: Float) -> SIMD2<Float> {
            let clip = matrix * SIMD4(x, y, 0, 1)
            let ndc = SIMD2(clip.x, clip.y) / clip.w
            return SIMD2((ndc.x + 1) * 0.5, (1 - ndc.y) * 0.5) * pixels
        }
        let half = size * 0.5
        return (corner(-half.x, -half.y), corner(half.x, -half.y),
                corner(half.x, half.y), corner(-half.x, half.y))
    }
}
#endif
