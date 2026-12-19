import Foundation
import simd

/// Per-frame `g_Bones` of one puppet layer as WPE computes them (FUN_1401fdf90).
public struct WPEParityPuppetAnimator: Sendable {
    public enum Mode: Sendable, Equatable {
        case loop, mirror, single

        /// FUN_1401a8c10: ASCII case-insensitive "mirror" sets flag bit0, "single" bit1, anything else loops.
        init(_ string: String) {
            switch string.lowercased() {
            case "mirror": self = .mirror
            case "single": self = .single
            default: self = .loop
            }
        }
    }

    public struct Layer: Sendable {
        public let id: Int
        /// Index in the authored scene layer table; retained even when another layer names a missing animation.
        public let sceneIndex: Int
        public fileprivate(set) var animation: WPEPuppetAnimation
        public let mode: Mode
        public let playsOnce: Bool
        public fileprivate(set) var name: String
        public fileprivate(set) var enabled: Bool
        public fileprivate(set) var rate: Float
        public fileprivate(set) var blend: Float
        public fileprivate(set) var additive: Bool
        public fileprivate(set) var blendOut: Bool
        public fileprivate(set) var blendTime: Float
        public let frameDuration: Float
        /// frameCount × frameDuration.
        public let duration: Float
        /// Cleared once a non-single ramp completes (FUN_14026c8b0).
        public fileprivate(set) var blendIn: Bool
        public private(set) var time: Float = 0
        /// Mirror playback running backwards (flag bit 31).
        public private(set) var reversing = false
        /// Single playback reached the end (flag 0x40000000).
        public private(set) var finished = false
        /// Playback pause is independent of the descriptor's `visible` bit (FUN_14026c450).
        public private(set) var paused = false
        public private(set) var weight: Float = 0
        private var frameAssigned = false
        public fileprivate(set) var blendAnimation: WPEPuppetBlendAnimation?
        public fileprivate(set) var machine: WPEParityPuppetStateMachinePlayer?
        public fileprivate(set) var parameters: [Float] = []

        public var frame: Float {
            time / frameDuration
        }

        public var fps: Float {
            1 / frameDuration
        }

        /// FUN_14026c480 tests only the paused/finished flags, including when `visible` is false.
        public var isPlaying: Bool {
            !paused && !finished
        }

        fileprivate mutating func control(_ action: Control) {
            switch action {
            case .play:
                if finished {
                    time = 0
                }
                finished = false
                paused = false
            case .pause:
                paused = true
            case .stop:
                time = 0
                paused = true
                finished = false
                reversing = false
            case let .setFrame(frame):
                time = frameDuration * frame
                frameAssigned = true
            }
        }

        fileprivate mutating func advanceMachine(_ delta: Float) {
            guard var player = machine else { return }
            player.advance(delta)
            animation = player.clip(of: player.state)
            time = player.time
            machine = player
            updateWeight()
        }

        /// The object update qualifies the ended notification using the flags from before the step. Seeking
        /// suppresses that notification once, even when the sought frame wraps or reaches a single's end.
        fileprivate mutating func advance(_ delta: Float) -> Bool {
            let canEnd = !paused && !finished && !frameAssigned
            let previousTime = time, previousReversing = reversing
            step(delta)
            frameAssigned = false
            updateWeight()
            guard canEnd else { return false }
            switch mode {
            case .loop: return duration > 0 && !(0 ..< duration).contains(previousTime + delta)
            case .mirror: return reversing != previousReversing
            case .single: return finished
            }
        }

        fileprivate func crossedEvents(from start: Float, wasReversing: Bool) -> [String] {
            guard let events = animation.tail?.events, !events.isEmpty, time != start else { return [] }
            typealias Span = (lower: Float, upper: Float, closedLower: Bool, closedUpper: Bool, backwards: Bool)
            let spans: [Span] = switch (mode, wasReversing, reversing) {
            case (.single, _, _): [(start, time, true, finished, false)]
            case (.loop, _, _): time > start ? [(start, time, true, false, false)]
                : [(start, duration, true, true, false), (0, time, true, false, false)]
            case (.mirror, false, false): [(start, time, true, false, false)]
            case (.mirror, false, true): [(start, duration, true, true, false), (time, duration, false, false, true)]
            case (.mirror, true, true): [(time, start, false, true, true)]
            case (.mirror, true, false): [(0, start, true, true, true), (0, time, false, false, false)]
            }
            return spans.flatMap { span in
                let inside = events.filter { event in
                    (span.closedLower ? event.time >= span.lower : event.time > span.lower)
                        && (span.closedUpper ? event.time <= span.upper : event.time < span.upper)
                }
                return (span.backwards ? inside.reversed() : inside).map(\.payload)
            }
        }

        /// FUN_1401a9f60; a rate ≤ 0 passes through unchanged: 0 holds, negative runs backwards.
        mutating func step(_ delta: Float) {
            guard !paused, !finished, !(mode == .single && duration <= time), duration > 0 else { return }
            time += reversing ? -delta : delta
            switch mode {
            case .single:
                if time >= duration {
                    finished = true
                    time = duration
                }
            case .loop:
                if time < 0 {
                    time = (time + duration).truncatingRemainder(dividingBy: duration)
                }
                if time >= duration {
                    time = time.truncatingRemainder(dividingBy: duration)
                }
            case .mirror:
                if !reversing, time >= duration {
                    reversing = true
                    time = duration - time.truncatingRemainder(dividingBy: duration)
                } else if reversing, time <= 0 {
                    reversing = false
                    time = -time.truncatingRemainder(dividingBy: duration)
                }
            }
        }

        /// FUN_14026c8b0: blend × blend-in ramp × blend-out ramp.
        mutating func updateWeight() {
            let ramp = min(duration * 0.5, blendTime)
            let enabled = min(duration, blendTime) > 0
            weight = blend
            if blendIn {
                let rampIn = enabled ? min(time / ramp, 1) : 1
                weight *= rampIn
                if mode != .single, rampIn >= 1 {
                    blendIn = false
                }
            }
            if blendOut, enabled {
                weight *= min((duration - time) / ramp, 1)
            }
        }
    }

    /// The native IAnimationLayer methods mutate playback state; the next object update evaluates its pose.
    public enum Control: Sendable, Equatable {
        case play, pause, stop
        case setFrame(Float)
    }

    public struct SceneForces: Sendable, Equatable {
        public var gravityDirection = SIMD3<Float>(0, -1, 0)
        public var gravityStrength: Float = 1
        public var windEnabled = false
        public var windDirection = SIMD3<Float>(Float(bitPattern: 0x3F34_FDF4), Float(bitPattern: 0x3F34_FDF4), 0)
        public var windStrength: Float = 1
        public var orthogonalWidth: Float = 0
        public var time: Float = 0

        public init() {}

        func wind(at position: SIMD3<Float>) -> SIMD3<Float> {
            guard windEnabled else { return .zero }
            let noise = WPEParityParticleNoise.simplex2(time, position.x / orthogonalWidth * 10)
            return windStrength * (windDirection * (noise < 0 ? 0 : noise))
        }
    }

    typealias Step = (dt: Float, model: simd_float4x4, forces: SceneForces)

    struct Pose {
        var translation: SIMD3<Float>
        var rotation: simd_quatf
        var scale: SIMD3<Float>

        var matrix: simd_float4x4 {
            var matrix = simd_float4x4(rotation)
            matrix.columns.0 *= scale.x
            matrix.columns.1 *= scale.y
            matrix.columns.2 *= scale.z
            matrix.columns.3 = SIMD4(translation, 1)
            return matrix
        }
    }

    public private(set) var layers: [Layer]
    /// currentWorld · inverse(bindWorld) per MDLS bone.
    public private(set) var palette: [simd_float4x4] = []
    /// This frame's world matrix per MDLS bone (puppet+0x2c8), the parent matrix attachments compose with.
    public private(set) var boneWorld: [simd_float4x4] = []
    /// This frame's local matrix per MDLS bone (puppet+0x310); every update rewrites it from the layers (1401fdf90.c:1506).
    public private(set) var boneLocal: [simd_float4x4] = []
    /// MDLA +f0 curves, reset to one each update and consumed by the native SKINNING_ALPHA vertex path.
    public private(set) var bonesAlpha: [Float] = []
    public private(set) var endedLayers: [Int] = []
    public private(set) var events: [(sceneIndex: Int, payload: String)] = []
    public let attachments: [WPEPuppetAttachment]
    private let animations: [WPEPuppetAnimation]
    private let stateMachines: [WPEPuppetStateMachine]
    private let blendAnimations: [WPEPuppetBlendAnimation]
    private let blendParameters: [WPEPuppetBlendParameter]
    public private(set) var rootMotion: SIMD4<Float> = .zero
    public let appliesRootMotion: Bool
    private let shadowHeightScale: Float
    private let bonesShadowHeight: [Float]
    private var nextSceneIndex: Int
    private let parents: [Int?]
    private let boneNames: [String]
    private let restLocal: [simd_float4x4]
    /// puppet+0x230: each rest local split into T, R, S; the first layer's base and every additive reference.
    private let restPose: [Pose]
    private let inverseBindWorld: [simd_float4x4]
    private var poses: [Pose?] = []
    private let morphs: [(morph: WPEPuppetMorph, stride: Int)?]
    private let morphModifiers: Bool
    private let directModel: Bool
    private var morphWeights: [[Float]] = []
    private let bonePhysics: [WPEPuppetBonePhysics?]
    private var physicsStates: [BonePhysicsState] = []
    private var previousScene: [simd_float4x4] = []
    private var sceneModel = matrix_identity_float4x4
    private let ik: WPEPuppetIK
    private let targetRest: [Pose]
    private var ikTargets: [simd_float4x4]
    private let boneConstraints: [[WPEPuppetIK.Constraint]]
    private let targetConstraints: [[WPEPuppetIK.Constraint]]
    private var constraintWeights: [Float]
    private let bindWorld: [simd_float4x4]
    private let ikDriven: [Bool]
    private let chainAt: [Int?]
    private let ikGoals: [Int: Int]
    private let ikPoles: [Int: Int]

    /// Disabled layers remain addressable; FUN_1401fdf90 skips their update/evaluation, not their identity.
    /// A layer naming an animation absent from the model still has no evaluable animation.
    public init(model: WPEPuppetModel, layers sceneLayers: [WPESceneAnimationLayer], shadowDepth: Float = 0,
                size: SIMD2<Float> = .zero, rootMotion: Bool = false, directModel: Bool = false) {
        let rig = directModel ? WPEPuppetIK() : model.ik
        self.directModel = directModel
        appliesRootMotion = rootMotion
        animations = model.animations
        stateMachines = model.stateMachines
        blendAnimations = model.blendAnimations
        blendParameters = model.blendParameters
        layers = []
        shadowHeightScale = min(max(shadowDepth, 0), 1) * min(abs(size.x), abs(size.y))
        attachments = model.attachments
        nextSceneIndex = sceneLayers.count
        // The MDLS parser keeps a parent only when it precedes the bone, so one forward pass composes worlds.
        parents = model.bones.enumerated().map { index, bone in bone.parentIndex.flatMap { $0 < index ? $0 : nil } }
        bonesShadowHeight = Self.shadowHeights(parents: parents, orders: [Int32](repeating: 0, count: parents.count),
                                               offsets: nil)
        boneNames = model.bones.map(\.name)
        let rawLocal = model.bones.map {
            WPEMdlParser.matrix(fromColumnMajorFloats: $0.rawMatrix) ?? matrix_identity_float4x4
        }
        // 1401fdf90.c:583-593: the extras replace the rest pose only; 1401fbae0.c:356-464 binds from raw.
        let extras = model.bones.compactMap { $0.restMatrix.flatMap(WPEMdlParser.matrix(fromColumnMajorFloats:)) }
        restLocal = !directModel && extras.count == rawLocal.count ? extras : rawLocal
        restPose = restLocal.map { Self.pose(of: $0) }
        bindWorld = Self.world(locals: rawLocal, parents: parents)
        inverseBindWorld = bindWorld.map(\.inverse)
        ik = rig
        targetRest = rig.targets.map { target in
            var pose = Self.pose(of: target.restMatrix ?? target.matrix)
            pose.scale = .one
            return pose
        }
        ikTargets = targetRest.map(\.matrix)
        ikDriven = model.bones.map { !directModel && $0.simulationType & 2 != 0 }
        var boneConstraints = [[WPEPuppetIK.Constraint]](repeating: [], count: rawLocal.count)
        var targetConstraints = [[WPEPuppetIK.Constraint]](repeating: [], count: rig.targets.count)
        for constraint in rig.constraints {
            if !ikDriven[constraint.boneIndex] {
                boneConstraints[constraint.boneIndex].append(constraint)
            } else if let target = rig.targets.firstIndex(where: { $0.boneIndex == constraint.boneIndex && $0.kind == 0 }) {
                targetConstraints[target].append(constraint)
            }
        }
        self.boneConstraints = boneConstraints
        self.targetConstraints = targetConstraints
        constraintWeights = [Float](repeating: 0, count: rig.constraints.count)
        var chainAt = [Int?](repeating: nil, count: rawLocal.count)
        for (index, chain) in rig.chains.enumerated() {
            chainAt[chain.boneIndex] = index
        }
        self.chainAt = chainAt
        func targets(kind: UInt32) -> [Int: Int] {
            Dictionary(rig.targets.enumerated().filter { $0.element.kind == kind }.map { ($0.element.boneIndex, $0.offset) },
                       uniquingKeysWith: { $1 })
        }
        ikGoals = targets(kind: 0)
        ikPoles = targets(kind: 1)
        boneWorld = Self.world(locals: restLocal, parents: parents)
        boneLocal = restLocal
        palette = boneWorld
        if model.meshes.first.map({ $0.flags & 4 != 0 }) == true {
            bonesAlpha = [Float](repeating: 1, count: restLocal.count)
        }
        poses = [Pose?](repeating: nil, count: restLocal.count)
        morphs = (directModel ? model.meshes : Array(model.meshes.prefix(1))).map { mesh in
            directModel ? Self.modelMorphLayout(mesh).map { ($0.morph, $0.stride) }
                : mesh.morph.flatMap { $0.targets.isEmpty ? nil : ($0, $0.vertexCount) }
        }
        morphModifiers = !directModel && model.meshes.first.map { $0.flags & 0x2000 != 0 } ?? false
        morphWeights = morphs.map { [Float](repeating: 0, count: $0?.morph.targets.count ?? 0) }
        bonePhysics = model.bones.map(\.physics)
        if bonePhysics.contains(where: { ($0?.flags ?? 0) & 3 != 0 }) || !rig.chains.isEmpty {
            physicsStates = [BonePhysicsState](repeating: BonePhysicsState(), count: restLocal.count)
        }
        layers = sceneLayers.enumerated().compactMap { index, scene in
            layer(scene, sceneIndex: index, once: false)
        }
        evaluate()
    }

    private func layer(_ scene: WPESceneAnimationLayer, sceneIndex: Int, once: Bool) -> Layer? {
        var machine: WPEParityPuppetStateMachinePlayer?
        var blend: WPEPuppetBlendAnimation?
        let clip: WPEPuppetAnimation?
        if let id = scene.stateMachine {
            guard let definition = stateMachines.first(where: { $0.id == UInt64(truncatingIfNeeded: id) }) else { return nil }
            var player = WPEParityPuppetStateMachinePlayer(machine: definition, clips: animations, blends: blendAnimations)
            if let target = scene.targetIndex.flatMap({ definition.targets.indices.contains($0) ? $0 : nil })
                ?? scene.targetName.flatMap({ name in definition.targets.firstIndex { $0.name == name } }) {
                player.request(target: target, force: true, blend: 0)
            }
            machine = player
            clip = player.clip(of: player.state)
        } else if let id = scene.blendAnimation {
            blend = blendAnimations.first { $0.id == UInt64(truncatingIfNeeded: id) }
            clip = blend.map { animations[$0.samples[$0.referenceSample].animation] }
        } else {
            clip = animations.first { $0.id == scene.animation }
        }
        guard let animation = clip else {
            return nil
        }
        let frameDuration = 1 / animation.fps
        let mode = once ? .single : Mode(animation.mode)
        var layer = Layer(id: scene.id, sceneIndex: sceneIndex, animation: animation, mode: mode, playsOnce: once,
                          name: scene.name, enabled: scene.visible, rate: Float(scene.rate),
                          blend: Float(scene.blend), additive: scene.additive, blendOut: mode == .single && scene.blendOut,
                          blendTime: Float(scene.blendTime), frameDuration: frameDuration,
                          duration: Float(animation.frameCount) * frameDuration, blendIn: scene.blendIn)
        layer.machine = machine
        layer.blendAnimation = blend
        layer.parameters = blendParameters.map { parameter in
            scene.parameters[Int(truncatingIfNeeded: parameter.id)].map { Float($0) } ?? parameter.defaultValue
        }
        layer.updateWeight()
        return layer
    }

    public mutating func advance(dt: Double, model: simd_float4x4 = matrix_identity_float4x4,
                                 forces: SceneForces = SceneForces()) {
        endedLayers.removeAll(keepingCapacity: true)
        events.removeAll(keepingCapacity: true)
        rootMotion = .zero
        for index in layers.indices where layers[index].enabled {
            let before = (layers[index].animation, layers[index].time)
            let sceneIndex = layers[index].sceneIndex
            let elapsed = Float(dt) * layers[index].rate
            if layers[index].machine != nil {
                events += (layers[index].machine?.takeEvents() ?? []).map { (sceneIndex, $0) }
                layers[index].advanceMachine(elapsed)
            } else {
                let wasReversing = layers[index].reversing
                if layers[index].advance(elapsed) {
                    endedLayers.append(sceneIndex)
                }
                if elapsed > 0 {
                    events += layers[index].crossedEvents(from: before.1, wasReversing: wasReversing).map { (sceneIndex, $0) }
                }
            }
            let layer = layers[index]
            guard layer.animation.flags & 0xB800 != 0, layer.animation.id == before.0.id,
                  let root = layer.animation.channels.first,
                  root.keyframes.count >= layer.animation.keyframeCount else { continue }
            func sample(_ time: Float) -> Pose {
                let frame = Self.frame(time: time, frameDuration: layer.frameDuration, frameCount: layer.animation.frameCount,
                                       flags: layer.animation.flags)
                return Self.interpolate(root.keyframes[frame.a], root.keyframes[frame.b], t: frame.t)
            }
            func yaw(_ pose: Pose) -> Float {
                let forward = pose.rotation.act(SIMD3(0, 0, 1))
                return atan2(forward.x, forward.z)
            }
            let start = sample(before.1), end = sample(layer.time)
            var delta = SIMD4(end.translation - start.translation, yaw(end) - yaw(start))
            if layer.time < before.1, layer.mode == .loop, let firstKey = root.keyframes.first,
               let lastKey = root.keyframes.last {
                let first = Self.interpolate(firstKey, firstKey, t: 0), last = Self.interpolate(lastKey, lastKey, t: 0)
                delta += SIMD4(last.translation - first.translation, yaw(last) - yaw(first))
            }
            let flags = layer.animation.flags
            let mask = SIMD4<Float>(flags & 0x800 != 0 ? 1 : 0, flags & 0x1000 != 0 ? 1 : 0, flags & 0x2000 != 0 ? 1 : 0,
                                    flags & 0x8000 != 0 ? 1 : 0)
            rootMotion += delta * mask * layer.weight
        }
        layers.removeAll { $0.playsOnce && $0.finished }
        evaluate(step: (Float(dt), model, forces))
    }

    @discardableResult
    public mutating func requestTarget(at sceneIndex: Int, named name: String, force: Bool, blend: Float) -> Bool {
        guard let index = layers.firstIndex(where: { $0.sceneIndex == sceneIndex }),
              var player = layers[index].machine, blend.isFinite || blend == -1,
              let target = player.machine.targets.firstIndex(where: { $0.name == name }) else { return false }
        let accepted = player.request(target: target, force: force, blend: blend)
        layers[index].machine = player
        layers[index].advanceMachine(0)
        return accepted
    }

    public func stateName(at sceneIndex: Int) -> String? {
        layers.first { $0.sceneIndex == sceneIndex }?.machine.map { $0.machine.states[$0.state].name }
    }

    public func targetName(at sceneIndex: Int) -> String? {
        layers.first { $0.sceneIndex == sceneIndex }?.machine.map { $0.machine.targets[$0.target].name }
    }

    public func availableTargetRequests(at sceneIndex: Int, from target: String?) -> [String] {
        guard let player = layers.first(where: { $0.sceneIndex == sceneIndex })?.machine else { return [] }
        let machine = player.machine
        var state = player.state
        if let target {
            guard let entry = machine.targets.first(where: { $0.name == target }) else { return [] }
            state = entry.state
        }
        var names: [String] = []
        var previous: Int?
        for index in machine.states[state].transitions {
            let next = machine.transitions[index].target
            guard next != -1 else { break }
            if next != previous {
                names.append(machine.targets[next].name)
                previous = next
            }
        }
        return names
    }

    @discardableResult
    public mutating func setBlendParameter(_ value: Float, named name: String, at sceneIndex: Int) -> Bool {
        guard value.isFinite, let index = layers.firstIndex(where: { $0.sceneIndex == sceneIndex }),
              let parameter = blendParameters.firstIndex(where: { $0.name == name }) else { return false }
        let definition = blendParameters[parameter]
        layers[index].parameters[parameter] = min(max(value, definition.minimum), definition.maximum)
        return true
    }

    public func blendParameter(named name: String, at sceneIndex: Int) -> Float? {
        guard let layer = layers.first(where: { $0.sceneIndex == sceneIndex }),
              let parameter = blendParameters.firstIndex(where: { $0.name == name }) else { return nil }
        return layer.parameters[parameter]
    }

    @discardableResult
    public mutating func resetBlendParameter(named name: String, at sceneIndex: Int) -> Bool {
        guard let index = layers.firstIndex(where: { $0.sceneIndex == sceneIndex }),
              let parameter = blendParameters.firstIndex(where: { $0.name == name }) else { return false }
        layers[index].parameters[parameter] = blendParameters[parameter].defaultValue
        return true
    }

    @discardableResult
    public mutating func resetBlendParameters(at sceneIndex: Int) -> Bool {
        guard let index = layers.firstIndex(where: { $0.sceneIndex == sceneIndex }) else { return false }
        layers[index].parameters = blendParameters.map(\.defaultValue)
        return true
    }

    static func shadowHeights(parents: [Int?], orders: [Int32], offsets: [Float]?) -> [Float] {
        var heights = [Float](repeating: 0, count: parents.count)
        var carried = [Float](repeating: 0, count: parents.count)
        for bone in parents.indices {
            let offset = (offsets.map { bone < $0.count ? $0[bone] : 0 } ?? 0) / 100
            if let parent = parents[bone] {
                carried[bone] = offset + carried[parent]
                heights[bone] = heights[parent] - carried[parent] + (orders[bone] < orders[parent] ? -1 : 1)
                    + carried[bone]
            } else {
                carried[bone] = offset
                heights[bone] = Float(orders[bone]) / 100 + offset
            }
        }
        return heights
    }

    public func animationID(named name: String) -> Int? {
        animations.first { $0.name == name }?.id
    }

    public mutating func addLayer(_ scene: WPESceneAnimationLayer, once: Bool, autosort: Bool) -> Int? {
        guard let layer = layer(scene, sceneIndex: nextSceneIndex, once: once) else {
            return nil
        }
        nextSceneIndex += 1
        layers.insert(layer, at: autosort ? layers.firstIndex(where: \.additive) ?? layers.endIndex : layers.endIndex)
        return layer.sceneIndex
    }

    @discardableResult
    public mutating func removeLayer(at sceneIndex: Int) -> Bool {
        guard let index = layers.firstIndex(where: { $0.sceneIndex == sceneIndex }) else { return false }
        layers.remove(at: index)
        return true
    }

    /// The host animation API updates the retained authored layer, then consumers observe the new palette at the
    /// normal evaluation boundary. Disabled layers keep their playback cursor instead of being re-created.
    @discardableResult
    public mutating func updateLayer(at sceneIndex: Int, enabled: Bool? = nil,
                                     rate: Float? = nil, blend: Float? = nil, name: String? = nil,
                                     additive: Bool? = nil, blendIn: Bool? = nil, blendOut: Bool? = nil,
                                     blendTime: Float? = nil) -> Bool {
        guard let index = layers.firstIndex(where: { $0.sceneIndex == sceneIndex }) else { return false }
        if let enabled {
            layers[index].enabled = enabled
        }
        if let rate {
            layers[index].rate = rate
        }
        if let blend {
            layers[index].blend = blend
        }
        if let name {
            layers[index].name = name
        }
        if let additive {
            layers[index].additive = additive
        }
        if let blendIn {
            layers[index].blendIn = blendIn
        }
        if let blendOut {
            layers[index].blendOut = blendOut
        }
        if let blendTime {
            layers[index].blendTime = blendTime
        }
        return true
    }

    @discardableResult
    public mutating func controlLayer(at sceneIndex: Int, action: Control) -> Bool {
        guard let index = layers.firstIndex(where: { $0.sceneIndex == sceneIndex }) else { return false }
        layers[index].control(action)
        return true
    }

    /// The first bone with this non-empty name.
    public func boneIndex(named name: String) -> Int? {
        name.isEmpty ? nil : boneNames.firstIndex(of: name)
    }

    /// nil = a root bone.
    public func parentIndex(of bone: Int) -> Int? {
        parents[bone]
    }

    public var bonePhysicsCount: Int {
        physicsStates.count
    }

    public mutating func applyBonePhysicsImpulse(linear: SIMD3<Float>, angles: SIMD3<Float>, at bone: Int) {
        physicsStates[bone].velocity += linear
        physicsStates[bone].spin *= Self.rotation(euler: angles * (.pi / 180))
    }

    public mutating func resetBonePhysics(at bone: Int) {
        physicsStates[bone].spin = BonePhysicsState.identity
        physicsStates[bone].angles = .zero
        physicsStates[bone].offset = .zero
        physicsStates[bone].velocity = .zero
        physicsStates[bone].rope = .zero
        physicsStates[bone].ropePrevious = .zero
        physicsStates[bone].ropeStarted = false
    }

    /// A script write into this frame's pose: descendants recompose now, the next update overwrites it.
    public mutating func setBoneLocal(_ matrix: simd_float4x4, at bone: Int) {
        boneLocal[bone] = matrix
        recompose(from: bone)
    }

    /// Writes the local that puts `bone` at `world` (puppet space) under its parent's current world.
    public mutating func setBoneWorld(_ world: simd_float4x4, at bone: Int) {
        setBoneLocal(parents[bone].map { boneWorld[$0].inverse * world } ?? world, at: bone)
    }

    /// The first mesh0 morph target with this non-empty name.
    public func blendShapeIndex(named name: String) -> Int? {
        name.isEmpty ? nil : (morphs.first ?? nil)?.morph.targets.firstIndex { $0.name == name }
    }

    public var blendShapeCount: Int {
        morphWeights.first?.count ?? 0
    }

    public func blendShapeWeight(at index: Int) -> Float {
        morphWeights[0][index]
    }

    public mutating func setBlendShapeWeight(_ weight: Float, at index: Int) {
        morphWeights[0][index] = weight
    }

    /// 14020fa10.c:36-57: X, Y, Z radians of the Z·Y·X rotation in the 3×3, read without removing scale.
    public static func angles(of matrix: simd_float4x4) -> SIMD3<Float> {
        let (x, y, z) = (matrix.columns.0, matrix.columns.1, matrix.columns.2)
        let yaw = atan2(x.y, x.x)
        let pitch = atan2(-x.z, (y.z * y.z + z.z * z.z).squareRoot())
        let roll = atan2(sin(yaw) * z.x - cos(yaw) * z.y, cos(yaw) * y.y - sin(yaw) * y.x)
        return SIMD3(roll, pitch, yaw)
    }

    public static func rootMotionLayers(_ document: WPESceneDocument) -> Set<String> {
        Set(document.resolvedObjectsJSON.compactMap { object in
            WPEParityProgramScene.flag(object["rootmotion"]) ? WPEParitySceneAnimations.id(object) : nil
        })
    }

    public static func applyRootMotion(_ delta: SIMD4<Float>, origin: SIMD3<Float>, angles: SIMD3<Float>,
                                       world: simd_float4x4) -> (origin: SIMD3<Float>, angles: SIMD3<Float>) {
        let moved = world * SIMD4(delta.x, delta.y, delta.z, 0)
        guard abs(angles.x) + abs(angles.z) >= 1e-4 else {
            return (origin + SIMD3(moved.x, moved.y, moved.z), SIMD3(angles.x, angles.y + delta.w, angles.z))
        }
        let turned = simd_float4x4(rotation(euler: angles) * simd_quatf(angle: delta.w, axis: SIMD3(0, 1, 0)))
        return (origin + SIMD3(moved.x, moved.y, moved.z), Self.angles(of: turned))
    }

    /// 14020fce0.c:42-62: the 3×3 becomes the unscaled Z·Y·X rotation; the translation column stays.
    public static func replacingRotation(of matrix: simd_float4x4, angles: SIMD3<Float>) -> simd_float4x4 {
        var result = simd_float4x4(rotation(euler: angles))
        result.columns.3 = matrix.columns.3
        return result
    }

    /// 3 float4 per bone for `float4x3 g_Bones[BONECOUNT]`: math rows 0, 1, 2 with translation in .w.
    public var bones: [SIMD4<Float>] {
        Self.packedRows(palette)
    }

    public var values: [String: WPECBufferValue] {
        values(mesh: 0)
    }

    public func values(mesh: Int) -> [String: WPECBufferValue] {
        let rows = bones
        var result: [String: WPECBufferValue] = ["g_Bones": .array(stride(from: 0, to: rows.count, by: 3).map {
            .matrix(WPEFloatMatrix(columns: Array(rows[$0 ..< $0 + 3])))
        })]
        if !bonesAlpha.isEmpty {
            // The stage rewriter packs native float[BONECOUNT] into float4[ceil(BONECOUNT / 4)].
            // Padding is outside the valid bone indices; the strict cbuffer packer keeps the reflected shape.
            result["g_BonesAlpha"] = .array(stride(from: 0, to: bonesAlpha.count, by: 4).map { start in
                .vector((0 ..< 4).map { lane in
                    start + lane < bonesAlpha.count ? bonesAlpha[start + lane] : 0
                })
            })
        }
        result["g_PuppetShadowHeightScale"] = .float(shadowHeightScale)
        if !bonesShadowHeight.isEmpty {
            result["g_BonesShadowHeight"] = .array(stride(from: 0, to: bonesShadowHeight.count, by: 4).map { start in
                .vector((0 ..< 4).map { lane in
                    start + lane < bonesShadowHeight.count ? bonesShadowHeight[start + lane] : 0
                })
            })
        }
        if morphs.indices.contains(mesh), case let (morph, vertexStride)? = morphs[mesh] {
            var offsets = [UInt32](repeating: 0, count: 16)
            var weights = [Float](repeating: 0, count: 16)
            let selected = Self.morphTargets(morphWeights[mesh])
            for (slot, pick) in selected.enumerated() {
                offsets[slot] = UInt32(pick.target * vertexStride)
                weights[slot] = pick.weight
            }
            result["g_MorphTargetCount"] = .uint(UInt32(selected.count))
            result["g_MorphPositionScale"] = .float(morph.scale)
            result["g_MorphOffsets"] = .array(stride(from: 0, to: 16, by: 4).map { .uintVector(Array(offsets[$0 ..< $0 + 4])) })
            result["g_MorphWeights"] = .array(stride(from: 0, to: 16, by: 4).map { .vector(Array(weights[$0 ..< $0 + 4])) })
            if morphModifiers {
                var transforms = [simd_float4x4](repeating: matrix_identity_float4x4, count: 16)
                var rules = [[Float]](repeating: [0, -1, 0], count: 16)
                for (slot, pick) in selected.enumerated() {
                    guard let modifier = morph.targets[pick.target].modifier else { continue }
                    transforms[slot] = boneWorld[modifier.bone].inverse
                    rules[slot] = [modifier.rule & 2 != 0 ? 1 : 0, modifier.start, modifier.end]
                }
                let rows = Self.packedRows(transforms)
                result["g_MorphBoneTransform"] = .array(stride(from: 0, to: rows.count, by: 3).map {
                    .matrix(WPEFloatMatrix(columns: Array(rows[$0 ..< $0 + 3])))
                })
                result["g_MorphBoneRules"] = .array(rules.map { .vector($0) })
            }
        }
        return result
    }

    public static func morphTargets(_ weights: [Float]) -> [(target: Int, weight: Float)] {
        var selected: [(target: Int, weight: Float)] = []
        for (target, weight) in weights.enumerated() where abs(weight) >= .ulpOfOne {
            guard selected.count < 16 || selected[15].weight < weight else { continue }
            let slot = selected.firstIndex { $0.weight < weight } ?? selected.count
            selected.insert((target, weight), at: slot)
            if selected.count > 16 {
                selected.removeLast()
            }
        }
        return selected
    }

    public static func morphBuffer(_ mesh: WPEPuppetMesh) -> [Int16]? {
        guard let morph = mesh.morph, !morph.targets.isEmpty else { return nil }
        var lanes = [Int16](repeating: 0, count: (morph.targets.count * morph.vertexCount + 1) * 4)
        lanes[3] = .max
        guard mesh.flags & 0x1000 != 0 else { return lanes }
        for (targetIndex, target) in morph.targets.enumerated() {
            guard let alpha = target.alpha else { continue }
            for vertex in 0 ..< morph.vertexCount {
                let entry = (1 + targetIndex * morph.vertexCount + vertex) * 4
                lanes.replaceSubrange(entry ..< entry + 3, with: target.positions[vertex * 3 ..< vertex * 3 + 3])
                lanes[entry + 3] = alpha[vertex]
            }
        }
        return lanes
    }

    public static func modelMorphBuffer(_ mesh: WPEPuppetMesh) -> [Int16]? {
        guard let layout = modelMorphLayout(mesh) else { return nil }
        let (morph, stride, width) = layout
        let count = min(morph.vertexCount, stride)
        guard morph.targets.allSatisfy({ target in
            target.positions.count >= count * 3 && (width == 4 || (target.normals?.count ?? count * 3) >= count * 3)
        }) else { return nil }
        var lanes = [Int16](repeating: 0, count: width * morph.targets.count * stride)
        for (targetIndex, target) in morph.targets.enumerated() {
            for vertex in 0 ..< count {
                let entry = (targetIndex * stride + vertex) * width
                lanes.replaceSubrange(entry ..< entry + 3, with: target.positions[vertex * 3 ..< vertex * 3 + 3])
                if width == 6, let normals = target.normals {
                    lanes.replaceSubrange(entry + 3 ..< entry + 6, with: normals[vertex * 3 ..< vertex * 3 + 3])
                }
            }
        }
        return lanes
    }

    private static func modelMorphLayout(_ mesh: WPEPuppetMesh) -> (morph: WPEPuppetMorph, stride: Int, width: Int)? {
        guard let morph = mesh.morph, (1 ... 256).contains(morph.targets.count) else { return nil }
        let stride = vertexCount(of: mesh)
        let width = mesh.flags & 0x400 != 0 ? 6 : 4
        guard stride * width * MemoryLayout<Int16>.size * morph.targets.count <= Int(Int32.max) else { return nil }
        return (morph, stride, width)
    }

    private static func vertexCount(of mesh: WPEPuppetMesh) -> Int {
        mesh.vertexStream?.vertexCount ?? mesh.vertices.count
    }

    static func packedRows(_ palette: [simd_float4x4]) -> [SIMD4<Float>] {
        palette.flatMap { matrix in
            let rows = matrix.transpose
            return [rows.columns.0, rows.columns.1, rows.columns.2]
        }
    }

    static func frame(time: Float, frameDuration: Float, frameCount: Int, flags: UInt32) -> (a: Int, b: Int, t: Float) {
        let quotient = time / frameDuration
        let upper = Float(frameCount) > quotient ? quotient : Float(frameCount)
        let position = upper < 0 ? 0 : upper
        let a = max(min(Int(position), frameCount - 1), 0)
        guard a + 1 >= frameCount else { return (a, a + 1, position - Float(a)) }
        return (a, flags & 4 != 0 ? 0 : flags & 8 != 0 ? a : frameCount, position - Float(a))
    }

    private static func world(locals: [simd_float4x4], parents: [Int?]) -> [simd_float4x4] {
        var world: [simd_float4x4] = []
        world.reserveCapacity(locals.count)
        for (index, local) in locals.enumerated() {
            let composed = parents[index].map { world[$0] * local } ?? local
            world.append(composed)
        }
        return world
    }

    private mutating func evaluate(step: Step? = nil) {
        // nil = untouched by every layer, drawn at its MDLS rest matrix.
        for bone in poses.indices {
            poses[bone] = nil
        }
        for bone in bonesAlpha.indices {
            bonesAlpha[bone] = 1
        }
        for mesh in morphWeights.indices {
            for target in morphWeights[mesh].indices {
                morphWeights[mesh][target] = 0
            }
        }
        for slot in constraintWeights.indices {
            constraintWeights[slot] = 0
        }
        var targetPoses = [Pose?](repeating: nil, count: targetRest.count)
        func accumulate(_ channels: [WPEPuppetAnimChannel], frame: (a: Int, b: Int, t: Float), weight: Float,
                        into samples: inout [Pose?], totals: inout [Float]) {
            for channel in channels where channel.flags & 1 == 0 && samples.indices.contains(channel.boneIndex)
                && channel.keyframes.count > max(frame.a, frame.b) {
                let index = channel.boneIndex
                let sample = Self.interpolate(channel.keyframes[frame.a], channel.keyframes[frame.b], t: frame.t)
                totals[index] += weight
                samples[index] = samples[index].map { Self.blend(sample, over: $0, weight: weight / totals[index]) }
                    ?? sample
            }
        }
        func apply(_ samples: [Pose?], of layer: Layer, onto poses: inout [Pose?], rest: [Pose]) {
            for index in poses.indices {
                guard let sample = samples[index] else { continue }
                if layer.additive {
                    poses[index] = Self.add(sample, reference: rest[index], onto: poses[index] ?? rest[index],
                                            weight: layer.weight)
                } else if layer.weight == 1 {
                    // FUN_1401f89a0 overwrites instead of blending when the weight is exactly 1.
                    poses[index] = sample
                } else {
                    poses[index] = Self.blend(sample, over: poses[index] ?? rest[index], weight: layer.weight)
                }
            }
        }
        var animated = false
        var samples = [Pose?](repeating: nil, count: poses.count)
        var totals = [Float](repeating: 0, count: poses.count)
        var targetSamples = [Pose?](repeating: nil, count: targetRest.count)
        var targetTotals = [Float](repeating: 0, count: targetRest.count)
        for layer in layers where layer.enabled {
            animated = true
            for index in samples.indices {
                samples[index] = nil
                totals[index] = 0
            }
            for index in targetSamples.indices {
                targetSamples[index] = nil
                targetTotals[index] = 0
            }
            let motion = motionEntries(layer)
            let records = directModel
                ? motion : motion.prefix(1).map { (animation: $0.animation, time: $0.time, weight: Float(1)) }
            let entries = records.map { entry in
                (animation: entry.animation, weight: entry.weight,
                 frame: Self.frame(time: entry.time, frameDuration: 1 / entry.animation.fps,
                                   frameCount: entry.animation.frameCount, flags: entry.animation.flags))
            }
            if directModel {
                evaluateModelMorph(entries, weight: layer.weight, additive: layer.additive)
            }
            for entry in entries where entry.weight > 0 {
                let frame = entry.frame
                evaluateAlpha(entry.animation, frame: frame, weight: layer.weight * entry.weight, additive: layer.additive)
                if !directModel {
                    evaluateMorph(entry.animation, frame: frame, weight: layer.weight * entry.weight,
                                  additive: layer.additive)
                }
                evaluateConstraintWeights(entry.animation, frame: frame, weight: layer.weight * entry.weight,
                                          additive: layer.additive)
                accumulate(entry.animation.channels, frame: frame, weight: entry.weight, into: &samples, totals: &totals)
                accumulate(entry.animation.tail?.targetChannels ?? [], frame: frame, weight: entry.weight,
                           into: &targetSamples, totals: &targetTotals)
            }
            apply(samples, of: layer, onto: &poses, rest: restPose)
            apply(targetSamples, of: layer, onto: &targetPoses, rest: targetRest)
        }
        for bone in poses.indices {
            boneLocal[bone] = poses[bone]?.matrix ?? restLocal[bone]
        }
        for target in ikTargets.indices {
            var pose = targetPoses[target] ?? targetRest[target]
            pose.scale = .one
            ikTargets[target] = pose.matrix
        }
        compose(step: physicsStates.isEmpty ? nil : step, animated: animated)
    }

    private mutating func compose(step: Step?, animated: Bool) {
        var scene: [simd_float4x4] = []
        let modelScale = step.map { step in
            (simd_length(step.model.columns.0) + simd_length(step.model.columns.1) + simd_length(step.model.columns.2)) / 3
        }
        for bone in boneLocal.indices {
            guard !animated || !ikDriven[bone] || chainAt[bone] != nil else {
                if let step {
                    scene.append(step.model * boneWorld[bone])
                }
                continue
            }
            var world = parents[bone].map { boneWorld[$0] * boneLocal[bone] } ?? boneLocal[bone]
            if animated, !boneConstraints[bone].isEmpty {
                boneWorld[bone] = world
                for constraint in boneConstraints[bone] {
                    boneWorld[bone] = Self.constrained(boneWorld[bone], toward: boneWorld[constraint.sourceBone],
                                                       weight: constraintWeights[constraint.weightIndex])
                }
                world = boneWorld[bone]
            }
            if !physicsStates.isEmpty {
                if let step, let modelScale, !previousScene.isEmpty, let physics = bonePhysics[bone], physics.simulates {
                    physicsStates[bone].step(physics, scene: step.model * world, previous: previousScene[bone],
                                             dt: min(step.dt, 1 / 15), modelScale: modelScale)
                }
                world *= physicsStates[bone].matrix
                if let step {
                    scene.append(step.model * world)
                }
                if animated {
                    boneLocal[bone] = parents[bone].map { boneWorld[$0].inverse * world } ?? world
                }
            }
            boneWorld[bone] = world
            if animated, let chain = chainAt[bone] {
                solve(ik.chains[chain], step: step)
            }
        }
        for bone in boneLocal.indices {
            palette[bone] = boneWorld[bone] * inverseBindWorld[bone]
        }
        if let step {
            previousScene = scene
            sceneModel = step.model
        }
    }

    private mutating func recompose(from first: Int) {
        var moved = [Bool](repeating: false, count: boneLocal.count)
        for bone in first ..< boneLocal.count where bone == first || parents[bone].map({ moved[$0] }) == true {
            moved[bone] = true
            boneWorld[bone] = parents[bone].map { boneWorld[$0] * boneLocal[bone] } ?? boneLocal[bone]
            palette[bone] = boneWorld[bone] * inverseBindWorld[bone]
            if !previousScene.isEmpty {
                previousScene[bone] = sceneModel * boneWorld[bone]
            }
        }
    }

    private mutating func solve(_ chain: WPEPuppetIK.Chain, step: Step?) {
        func position(_ bone: Int) -> SIMD3<Float> {
            let column = boneWorld[bone].columns.3
            return SIMD3(column.x, column.y, column.z)
        }
        func place(_ bone: Int, at point: SIMD3<Float>) {
            boneWorld[bone].columns.3 = SIMD4(point, boneWorld[bone].columns.3.w)
        }
        func goal(_ bone: Int) -> SIMD3<Float> {
            guard let target = ikGoals[bone] else { return position(bone) }
            let column = ikTargets[target].columns.3
            return SIMD3(column.x, column.y, column.z)
        }
        func flags(_ bone: Int) -> UInt32 {
            bonePhysics[bone]?.flags ?? 0
        }
        func limit(_ direction: inout SIMD3<Float>, at joint: Int) {
            guard let parent = parents[joint], let physics = bonePhysics[joint] else { return }
            let frame = BonePhysicsState.arc(SIMD3(1, 0, 0), simd_normalize(position(joint) - position(parent)))
            let length = simd_length(SIMD2(direction.x, direction.y))
            let local = frame.inverse.act(SIMD3(direction.x / length, direction.y / length, 0))
            let angle = atan2(local.y, local.x)
            var delta = angle < physics.ikRotationMinimum ? physics.ikRotationMinimum - angle : 0
            if physics.ikRotationMaximum < angle,
               delta == 0 || abs(physics.ikRotationMaximum - angle) < abs(delta) {
                delta = physics.ikRotationMaximum - angle
            }
            guard delta != 0 else { return }
            let turned = frame.act(simd_quatf(angle: delta, axis: SIMD3(0, 0, 1)).act(local))
            direction.x = turned.x * length
            direction.y = turned.y * length
        }
        func orient(_ bone: Int, by spin: simd_quatf) {
            let turn = simd_float3x3(spin)
            let bind = simd_float3x4(bindWorld[bone].columns.0, bindWorld[bone].columns.1, bindWorld[bone].columns.2)
            boneWorld[bone].columns.0 = bind * turn.columns.0
            boneWorld[bone].columns.1 = bind * turn.columns.1
            boneWorld[bone].columns.2 = bind * turn.columns.2
        }
        func aim(_ bone: Int, toward child: Int) -> simd_quatf {
            BonePhysicsState.arc(ik.restDirections[bone][child] ?? .zero, simd_normalize(position(child) - position(bone)))
        }
        func mapped(_ point: SIMD3<Float>, by matrix: simd_float4x4) -> SIMD3<Float> {
            let result = matrix * SIMD4(point, 1)
            return SIMD3(result.x, result.y, result.z)
        }
        func unit(_ vector: SIMD3<Float>, or fallback: SIMD3<Float>) -> SIMD3<Float> {
            simd_length_squared(vector) > 0 ? simd_normalize(vector) : fallback
        }
        let inverse = step.map(\.model.inverse) ?? matrix_identity_float4x4
        func stretch(_ link: WPEPuppetIK.Link, forward: Bool, model: simd_float4x4) {
            let joints = link.bones
            let span = simd_distance(physicsStates[link.boneIndex].rope, physicsStates[joints[0]].rope)
            let scale = link.reach < span && flags(link.boneIndex) & 0x80 != 0 ? span / link.reach : 1
            let free = flags(link.boneIndex) & 0x100 != 0
            let last = free ? joints.count : joints.count - 1
            for pair in 1 ..< last {
                let base = last - pair
                let (child, parent) = forward ? (joints[pair], joints[pair - 1])
                    : free ? (joints[base], joints[base - 1]) : (joints[base + 1], joints[base])
                var moved = mapped(physicsStates[child].rope, by: inverse)
                var anchor = mapped(physicsStates[parent].rope, by: inverse)
                let distance = simd_distance(moved, anchor)
                var error = scale * ik.lengths[child] - distance
                guard abs(error) > 0.001 else { continue }
                let direction = distance <= 0.01 ? SIMD3(Float(bitPattern: 0x3F34_FDF4), Float(bitPattern: 0x3F34_FDF4), 0)
                    : (moved - anchor) / distance
                if pair == 1, forward {
                    moved += direction * error
                    physicsStates[child].rope = mapped(moved, by: model)
                } else if pair == 1 {
                    anchor -= direction * error
                    physicsStates[parent].rope = mapped(anchor, by: model)
                } else {
                    error *= 0.5
                    moved += direction * error
                    anchor -= direction * error
                    physicsStates[child].rope = mapped(moved, by: model)
                    physicsStates[parent].rope = mapped(anchor, by: model)
                }
            }
        }

        for target in chain.targets {
            for constraint in targetConstraints[target] {
                let source = boneWorld[constraint.sourceBone], weight = constraintWeights[constraint.weightIndex]
                if constraint.flags & 0x10000 != 0 {
                    for segment in chain.segments {
                        for link in segment.links where link.boneIndex == ik.targets[target].boneIndex {
                            let axis = SIMD3(source.columns.0.x, source.columns.0.y, source.columns.0.z)
                                / simd_length(source.columns.0)
                            let origin = SIMD3(source.columns.3.x, source.columns.3.y, source.columns.3.z)
                            let column = ikTargets[target].columns.3
                            var along = simd_dot(SIMD3(column.x, column.y, column.z) - origin, axis)
                            let rooted = simd_distance(origin, position(link.bones[0]))
                            guard rooted < link.reach, along >= 0 else {
                                var toward = ikTargets[target]
                                toward.columns.3 = SIMD4(origin, 1)
                                ikTargets[target] = Self.constrained(ikTargets[target], toward: toward, weight: weight)
                                continue
                            }
                            var reach = min(link.reach - rooted, along)
                            var projected = source
                            projected.columns.3 = SIMD4(axis * reach + origin, 1)
                            ikTargets[target] = Self.constrained(ikTargets[target], toward: projected, weight: weight)
                            for index in stride(from: link.bones.count - 2, to: 0, by: -1) {
                                let length = ik.lengths[link.bones[index + 1]]
                                along -= length
                                guard along >= 0 else { break }
                                let ratio = max(along - Float(bitPattern: constraint.parameter), 0) / constraint.value
                                let factor = ratio < 1 ? ratio : 1
                                guard factor > 0 else { break }
                                reach -= length
                                guard reach >= 0 else { break }
                                projected.columns.3 = SIMD4(axis * reach + origin, 1)
                                boneWorld[link.bones[index]] = Self.constrained(boneWorld[link.bones[index]],
                                                                                toward: projected, weight: factor * weight)
                            }
                        }
                    }
                } else if constraint.flags & 2 != 0 {
                    for segment in chain.segments {
                        for link in segment.links where link.boneIndex == ik.targets[target].boneIndex {
                            let axis = SIMD3(source.columns.0.x, source.columns.0.y, source.columns.0.z)
                                / simd_length(source.columns.0)
                            let origin = SIMD3(source.columns.3.x, source.columns.3.y, source.columns.3.z)
                            let column = ikTargets[target].columns.3
                            let offset = SIMD3(column.x, column.y, column.z) - origin
                            let normal = simd_normalize(offset - simd_dot(offset, axis) * axis)
                            let (a, b, c) = (simd_dot(normal, normal), simd_dot(normal, axis), simd_dot(axis, axis))
                            let denominator = a * c - b * b
                            guard denominator.isFinite, denominator != 0 else { continue }
                            let along = (simd_dot(axis, offset) * a - simd_dot(normal, offset) * b) / denominator
                            var projected = ikTargets[target]
                            projected.columns.3 = SIMD4(axis * along + origin, 1)
                            ikTargets[target] = Self.constrained(ikTargets[target], toward: projected, weight: weight)
                        }
                    }
                } else if constraint.flags & 1 == 0 {
                    ikTargets[target] = Self.constrained(ikTargets[target], toward: source, weight: weight)
                } else {
                    ikTargets[target].columns.3 = ikTargets[target].columns.3 * (1 - weight) + source.columns.3 * weight
                }
            }
        }
        if let step {
            let squared = step.dt * step.dt
            for segment in chain.segments.reversed() {
                for link in segment.links where link.flags & 4 != 0 {
                    let end = link.boneIndex, root = position(segment.boneIndex)
                    var tip = link.flags & 1 != 0 ? goal(end) : position(end)
                    let distance = simd_distance(tip, root)
                    if flags(end) & 0x80 == 0, link.reach < distance {
                        tip = (tip - root) / distance * link.reach + root
                    }
                    physicsStates[segment.boneIndex].rope = mapped(root, by: step.model)
                    var count = link.bones.count
                    if flags(end) & 0x100 == 0 {
                        place(end, at: tip)
                        physicsStates[end].rope = mapped(tip, by: step.model)
                        count -= 1
                    }
                    if !physicsStates[segment.boneIndex].ropeStarted {
                        physicsStates[segment.boneIndex].ropeStarted = true
                        for joint in link.bones[1 ..< count] {
                            physicsStates[joint].rope = mapped(position(joint), by: step.model)
                            physicsStates[joint].ropePrevious = physicsStates[joint].rope
                        }
                    }
                    let physics = bonePhysics[end]
                    let friction = physics?.translationFriction ?? 0
                    let gravity = physics.map { physics in
                        physics.flags & 4 != 0
                            ? physics.mass * (step.forces.gravityDirection * step.forces.gravityStrength) : .zero
                    } ?? .zero
                    for joint in link.bones[1 ..< count] {
                        if step.dt > 0 {
                            let current = physicsStates[joint].rope, previous = physicsStates[joint].ropePrevious
                            var next = current + current - previous
                            if squared > Float(bitPattern: 0x3400_0000), friction > 0.01,
                               simd_length_squared(previous - current) > 1e-4 {
                                next += (previous - current) * squared * (1 / squared) * friction
                            }
                            next += (gravity + step.forces.wind(at: next)) * squared
                            physicsStates[joint].ropePrevious = current
                            physicsStates[joint].rope = next
                        }
                        place(joint, at: mapped(physicsStates[joint].rope, by: inverse))
                    }
                }
            }
        }
        let start = position(chain.boneIndex)
        let pinned = parents[chain.boneIndex] != nil
        for iteration in 0 ..< 10 {
            for segment in chain.segments.reversed() {
                var sum = SIMD3<Float>.zero
                var count: Float = 0
                for link in segment.links.reversed() {
                    guard link.flags & 4 == 0 else {
                        if let step, step.dt > 0 {
                            stretch(link, forward: false, model: step.model)
                        }
                        continue
                    }
                    var target = link.flags & 1 != 0 ? goal(link.boneIndex) : position(link.boneIndex)
                    var distance = simd_distance(target, position(segment.boneIndex))
                    let direction = distance > 0 ? (target - position(segment.boneIndex)) / distance
                        : ik.restDirections[link.bones[0]][link.bones[1]] ?? SIMD3(1, 0, 0)
                    if link.minimum > 0, distance < link.minimum {
                        target += (link.minimum - distance) * direction
                        distance = link.minimum
                    }
                    var pole = SIMD3<Float>.zero
                    if let index = ikPoles[link.boneIndex] {
                        let column = ikTargets[index].columns.3
                        let toward = SIMD3(column.x, column.y, column.z) - target
                        pole = toward - simd_dot(toward, direction) * direction
                    }
                    place(link.boneIndex, at: target)
                    let joints = link.bones
                    if distance < link.reach || link.flags & 2 != 0 {
                        let normal = simd_cross(direction, pole)
                        var travelled: Float = 0
                        for joint in stride(from: joints.count - 1, to: 0, by: -1) {
                            let anchor = position(joints[joint])
                            var toward = position(joints[joint - 1]) - anchor
                            if joint >= 2, flags(joints[joint - 1]) & 0x8000 != 0 {
                                toward = -unit(toward, or: -direction)
                                limit(&toward, at: joints[joint - 1])
                                toward = -toward
                            }
                            let length = ik.lengths[joints[joint]]
                            if joint == joints.count - 1 || travelled + length < link.reach * 0.5 {
                                if simd_length_squared(pole) > 0.01 {
                                    let axis = simd_normalize(normal)
                                    toward -= simd_dot(axis, toward) * axis
                                }
                                let side = simd_dot(pole, toward)
                                if side < 0 {
                                    toward -= side * (pole + pole)
                                }
                            }
                            place(joints[joint - 1], at: anchor + unit(toward, or: -direction) * length)
                            travelled += length
                        }
                    } else {
                        for joint in stride(from: joints.count - 1, to: 0, by: -1) {
                            place(joints[joint - 1], at: position(joints[joint]) - ik.lengths[joints[joint]] * direction)
                        }
                    }
                    sum += position(segment.boneIndex)
                    count += 1
                }
                if count > 0 {
                    place(segment.boneIndex, at: sum / count)
                }
            }
            if iteration == 0 {
                for target in chain.targets {
                    for constraint in targetConstraints[target] where constraint.flags & 0x10000 != 0 {
                        let source = boneWorld[constraint.sourceBone]
                        let axis = SIMD3(source.columns.0.x, source.columns.0.y, source.columns.0.z)
                            * (1 / simd_length(source.columns.0))
                        let origin = SIMD3(source.columns.3.x, source.columns.3.y, source.columns.3.z)
                        for segment in chain.segments {
                            for link in segment.links where link.boneIndex == ik.targets[target].boneIndex {
                                let joints = link.bones
                                let rooted = simd_distance(origin, position(joints[0]))
                                var budget = rooted, joint = 1, checks = 32
                                while checks > 0, joint + 1 < joints.count {
                                    budget -= ik.lengths[joints[joint]]
                                    if budget < 0 {
                                        break
                                    }
                                    let previous = position(joints[joint - 1])
                                    let span = position(joints[joint + 1]) - previous
                                    let normal = simd_cross(simd_cross(span, axis), span)
                                    if simd_length_squared(normal) >= 0.01 {
                                        let outward = normal * (1 / simd_length(normal))
                                        let side = simd_dot(outward, position(joints[joint]) - previous)
                                        if side > Float(bitPattern: 0x3400_0000) {
                                            let push = outward * side
                                            place(joints[joint], at: position(joints[joint]) - (push + push))
                                            joint = 1
                                            budget = rooted
                                        }
                                    }
                                    checks -= 1
                                    joint += 1
                                }
                            }
                        }
                    }
                }
            }
            var converged = true
            for segment in chain.segments {
                for link in segment.links {
                    guard link.flags & 4 == 0 else {
                        if let step, step.dt > 0 {
                            stretch(link, forward: true, model: step.model)
                        }
                        continue
                    }
                    place(segment.boneIndex,
                          at: segment.boneIndex == chain.boneIndex && pinned ? start : position(segment.boneIndex))
                    let joints = link.bones
                    for joint in 0 ..< joints.count - 1 {
                        let anchor = position(joints[joint])
                        var toward = unit(position(joints[joint + 1]) - anchor,
                                          or: ik.restDirections[joints[joint]][joints[joint + 1]] ?? SIMD3(1, 0, 0))
                        if joint > 0, flags(joints[joint]) & 0x8000 != 0 {
                            limit(&toward, at: joints[joint])
                        }
                        place(joints[joint + 1], at: anchor + ik.lengths[joints[joint + 1]] * toward)
                    }
                    if link.flags & 1 != 0, simd_distance_squared(position(link.boneIndex), goal(link.boneIndex)) > 0.1 {
                        converged = false
                    }
                }
            }
            if converged {
                break
            }
        }
        for segment in chain.segments {
            let shared = segment.links.count != 1
            for link in segment.links {
                let joints = link.bones
                for joint in (shared ? 1 : 0) ..< joints.count - 1 {
                    orient(joints[joint], by: aim(joints[joint], toward: joints[joint + 1]))
                }
                let end = link.boneIndex
                if link.flags & 1 != 0 {
                    guard flags(end) & 0x100 == 0, let index = ikGoals[end] else { continue }
                    var target = ikTargets[index]
                    for axis in 0 ..< 3 {
                        let column = target[axis]
                        let unit = simd_normalize(SIMD3(column.x, column.y, column.z))
                        target[axis] = SIMD4(unit, column.w)
                    }
                    let offset = goal(end) - position(end)
                    if flags(end) & 0x40 != 0, let physics = bonePhysics[end], simd_length_squared(offset) > 1 {
                        let distance = simd_length(offset)
                        let rotation = simd_float3x3(SIMD3(target[0].x, target[0].y, target[0].z),
                                                     SIMD3(target[1].x, target[1].y, target[1].z),
                                                     SIMD3(target[2].x, target[2].y, target[2].z))
                        let blended = BonePhysicsState.slerp(simd_quatf(rotation),
                                                             BonePhysicsState.arc(SIMD3(1, 0, 0), offset / distance),
                                                             min((distance - 1) / physics.ikRangeDistance, 1))
                        target = simd_float4x4(blended)
                    }
                    boneWorld[end].columns.0 = target.columns.0
                    boneWorld[end].columns.1 = target.columns.1
                    boneWorld[end].columns.2 = target.columns.2
                } else if joints.count > 2 {
                    boneWorld[end].columns.0 = boneWorld[joints[joints.count - 2]].columns.0
                    boneWorld[end].columns.1 = boneWorld[joints[joints.count - 2]].columns.1
                    boneWorld[end].columns.2 = boneWorld[joints[joints.count - 2]].columns.2
                }
            }
            if shared {
                var spin = BonePhysicsState.identity
                for link in segment.links {
                    spin = BonePhysicsState.slerp(spin, aim(segment.boneIndex, toward: link.bones[1]),
                                                  1 / Float(segment.links.count))
                }
                orient(segment.boneIndex, by: spin)
            }
        }
    }

    private func motionEntries(_ layer: Layer) -> [(animation: WPEPuppetAnimation, time: Float, weight: Float)] {
        func blended(_ blend: WPEPuppetBlendAnimation, phase: Float, weight: Float)
            -> [(animation: WPEPuppetAnimation, time: Float, weight: Float)] {
            WPEParityPuppetBlendTree.weights(blend, parameters: blendParameters, values: layer.parameters).map { pick in
                let clip = animations[blend.samples[pick.sample].animation]
                return (clip, phase * Float(clip.frameCount) / clip.fps, pick.weight * weight)
            }
        }
        func motion(_ player: WPEParityPuppetStateMachinePlayer, state: Int, time: Float, weight: Float)
            -> [(animation: WPEPuppetAnimation, time: Float, weight: Float)] {
            let entry = player.machine.states[state]
            guard entry.playsBlendAnimation else { return [(animations[entry.motion], time, weight)] }
            let length = player.length(of: state)
            return blended(blendAnimations[entry.motion], phase: length > 0 ? time / length : 0, weight: weight)
        }
        if let player = layer.machine {
            let fade = player.fadeWeight
            let current = motion(player, state: player.state, time: player.time, weight: fade)
            guard let previous = player.previous else { return current }
            return motion(player, state: previous.state, time: previous.time, weight: 1 - fade) + current
        }
        if let blend = layer.blendAnimation {
            return blended(blend, phase: layer.duration > 0 ? layer.time / layer.duration : 0, weight: 1)
        }
        return [(layer.animation, layer.time, 1)]
    }

    private mutating func evaluateAlpha(_ animation: WPEPuppetAnimation, frame: (a: Int, b: Int, t: Float),
                                        weight: Float, additive: Bool) {
        guard !bonesAlpha.isEmpty, let block = animation.tail?.blendCurves, block.hasCurves else { return }
        for (bone, curve) in block.curves.enumerated() where bonesAlpha.indices.contains(bone) {
            guard animation.channels.indices.contains(bone), animation.channels[bone].flags & 3 != 1,
                  curve.values.indices.contains(frame.a), curve.values.indices.contains(frame.b) else { continue }
            let sample = curve.values[frame.a] * (1 - frame.t) + curve.values[frame.b] * frame.t
            let previous = bonesAlpha[bone]
            if additive {
                // 1401ffcb1..fff35: add the delta from one, bounded by the previous value and sampled value.
                bonesAlpha[bone] = min(max(previous + (sample - 1) * weight, min(previous, sample)),
                                       max(previous, sample))
            } else if weight == 1 {
                bonesAlpha[bone] = sample
            } else {
                bonesAlpha[bone] = previous * (1 - weight) + sample * weight
            }
        }
    }

    private mutating func evaluateMorph(_ animation: WPEPuppetAnimation, frame: (a: Int, b: Int, t: Float),
                                        weight: Float, additive: Bool) {
        guard let tracks = animation.tail?.morphTracks.first, !morphWeights.isEmpty else { return }
        for track in tracks where morphWeights[0].indices.contains(track.targetIndex)
            && track.values.count > max(frame.a, frame.b) {
            let target = track.targetIndex
            let sample = track.values[frame.a] * (1 - frame.t) + track.values[frame.b] * frame.t
            let previous = morphWeights[0][target]
            if additive {
                guard abs(sample) >= .ulpOfOne else { continue }
                let added = sample * weight
                morphWeights[0][target] = min(max(previous + added, min(previous, added)), max(previous, added))
            } else if weight == 1 {
                morphWeights[0][target] = sample
            } else {
                morphWeights[0][target] = previous * (1 - weight) + sample * weight
            }
        }
    }

    private mutating func evaluateModelMorph(
        _ entries: [(animation: WPEPuppetAnimation, weight: Float, frame: (a: Int, b: Int, t: Float))],
        weight: Float, additive: Bool
    ) {
        guard weight != 0 else { return }
        for mesh in morphWeights.indices {
            let blocks = entries.map { entry in
                entry.animation.tail.flatMap { $0.morphTracks.indices.contains(mesh) ? $0.morphTracks[mesh] : nil } ?? []
            }
            var cursors = [Int](repeating: 0, count: blocks.count)
            while true {
                var next: Int?
                for (block, cursor) in zip(blocks, cursors) where cursor < block.count {
                    next = min(next ?? block[cursor].targetIndex, block[cursor].targetIndex)
                }
                guard let target = next else { break }
                let inRange = morphWeights[mesh].indices.contains(target)
                let previous = inRange ? morphWeights[mesh][target] : 0
                var sample: Float = 0
                var only: Float?
                for (index, entry) in entries.enumerated() {
                    var value: Float?
                    if cursors[index] < blocks[index].count, blocks[index][cursors[index]].targetIndex == target {
                        let values = blocks[index][cursors[index]].values
                        cursors[index] += 1
                        if values.count > max(entry.frame.a, entry.frame.b) {
                            value = values[entry.frame.a] * (1 - entry.frame.t) + values[entry.frame.b] * entry.frame.t
                        }
                    }
                    only = value
                    sample += entry.weight * (value ?? (additive ? 0 : previous))
                }
                guard inRange else { continue }
                if entries.count == 1 {
                    guard let only, !additive || abs(only) >= .ulpOfOne else { continue }
                    sample = only
                    if !additive, weight == 1 {
                        morphWeights[mesh][target] = sample
                        continue
                    }
                }
                if additive {
                    let added = sample * weight
                    morphWeights[mesh][target] = min(max(previous + added, min(previous, added)), max(previous, added))
                } else {
                    morphWeights[mesh][target] = min(max(previous * (1 - weight) + sample * weight, 0), 1)
                }
            }
        }
    }

    private mutating func evaluateConstraintWeights(_ animation: WPEPuppetAnimation, frame: (a: Int, b: Int, t: Float),
                                                    weight: Float, additive: Bool) {
        guard let curves = animation.tail?.constraintCurves else { return }
        for (slot, curve) in curves.enumerated() where constraintWeights.indices.contains(slot) && curve.reserved & 1 == 0
            && curve.values.count > max(frame.a, frame.b) {
            let sample = curve.values[frame.a] * (1 - frame.t) + curve.values[frame.b] * frame.t
            if additive {
                constraintWeights[slot] += sample * weight
            } else if weight == 1 {
                constraintWeights[slot] = sample
            } else {
                constraintWeights[slot] = constraintWeights[slot] * (1 - weight) + sample * weight
            }
        }
    }

    private static func constrained(_ own: simd_float4x4, toward source: simd_float4x4, weight: Float) -> simd_float4x4 {
        func parts(_ matrix: simd_float4x4) -> (translation: SIMD3<Float>, scale: SIMD3<Float>, angles: SIMD3<Float>) {
            let axes = [matrix.columns.0, matrix.columns.1, matrix.columns.2]
            let yaw = atan2(axes[0].y, axes[0].x)
            let pitch = atan2(-axes[0].z, (axes[1].z * axes[1].z + axes[2].z * axes[2].z).squareRoot())
            let roll = atan2(sin(yaw) * axes[2].x - cos(yaw) * axes[2].y, cos(yaw) * axes[1].y - sin(yaw) * axes[1].x)
            return (SIMD3(matrix.columns.3.x, matrix.columns.3.y, matrix.columns.3.z),
                    SIMD3(axes.map { simd_length(SIMD3($0.x, $0.y, $0.z)) }),
                    SIMD3(fmodf(roll, 2 * .pi), fmodf(pitch, 2 * .pi), fmodf(yaw, 2 * .pi)))
        }
        let from = parts(own)
        var to = parts(source)
        for axis in 0 ..< 3 where to.angles[axis] - from.angles[axis] > .pi {
            to.angles[axis] -= .pi
        }
        let translation = from.translation * (1 - weight) + to.translation * weight
        let scale = from.scale * (1 - weight) + to.scale * weight
        let angles = from.angles * (1 - weight) + to.angles * weight
        let (cr, sr) = (cos(angles.x), sin(angles.x))
        let (cp, sp) = (cos(angles.y), sin(angles.y))
        let (cy, sy) = (cos(angles.z), sin(angles.z))
        return simd_float4x4(SIMD4(cp * cy, cp * sy, -sp, 0) * scale.x,
                             SIMD4(sp * cy * sr - cr * sy, sp * sy * sr + cr * cy, sr * cp, 0) * scale.y,
                             SIMD4(cr * cy * sp + sr * sy, cr * sy * sp - sr * cy, cr * cp, 0) * scale.z,
                             SIMD4(translation, 1))
    }

    /// Lerp T and S, nlerp the rotation on the shorter arc (FUN_1401f9020 SoA inner loop).
    private static func interpolate(_ a: WPEPuppetAnimKey, _ b: WPEPuppetAnimKey, t: Float) -> Pose {
        let qa = rotation(euler: a.euler), qb = rotation(euler: b.euler)
        let tb = simd_dot(qa, qb) < 0 ? -t : t
        return Pose(translation: a.translation * (1 - t) + b.translation * t,
                    rotation: simd_normalize(qa * (1 - t) + qb * tb),
                    scale: a.scale * (1 - t) + b.scale * t)
    }

    /// FUN_1401f9020: sample · w + previous · (1 − w), rotation renormalized.
    private static func blend(_ sample: Pose, over previous: Pose, weight: Float) -> Pose {
        let signedWeight = simd_dot(sample.rotation, previous.rotation) < 0 ? -weight : weight
        return Pose(translation: sample.translation * weight + previous.translation * (1 - weight),
                    rotation: simd_normalize(sample.rotation * signedWeight + previous.rotation * (1 - weight)),
                    scale: sample.scale * weight + previous.scale * (1 - weight))
    }

    /// FUN_1401f9820: T and S add (sample − rest) · w; the rotation delta conj(rest) · sample is nlerped from
    /// identity by w (sign of the delta's w) and post-multiplied without renormalizing.
    private static func add(_ sample: Pose, reference: Pose, onto base: Pose, weight: Float) -> Pose {
        let delta = reference.rotation.conjugate * sample.rotation
        let signedWeight = delta.real.sign == .minus ? -weight : weight
        let ramp = simd_normalize(simd_quatf(real: delta.real * signedWeight + (1 - weight),
                                             imag: delta.imag * signedWeight))
        return Pose(translation: base.translation + (sample.translation - reference.translation) * weight,
                    rotation: base.rotation * ramp,
                    scale: base.scale + (sample.scale - reference.scale) * weight)
    }

    /// Z·Y·X: the load-time key conversion stores (cx cy cz + sx sy sz, sx cy cz − cx sy sz, …) (140261880.c:2212-2234).
    private static func rotation(euler: SIMD3<Float>) -> simd_quatf {
        simd_normalize(simd_quatf(angle: euler.z, axis: SIMD3(0, 0, 1)) * simd_quatf(angle: euler.y, axis: SIMD3(0, 1, 0))
            * simd_quatf(angle: euler.x, axis: SIMD3(1, 0, 0)))
    }

    static func pose(of matrix: simd_float4x4) -> Pose {
        let columns = [matrix.columns.0, matrix.columns.1, matrix.columns.2]
        let scale = SIMD3(columns.map { simd_length($0) })
        let m = (0 ..< 3).map { index in
            let unit = scale[index] == 0 ? columns[index] : columns[index] / scale[index]
            return SIMD3(unit.x, unit.y, unit.z)
        }
        let candidates = [m[0].x + m[1].y + m[2].z, m[0].x - m[1].y - m[2].z, m[1].y - m[0].x - m[2].z,
                          m[2].z - m[0].x - m[1].y]
        var largest = 0
        for index in 1 ..< 4 where candidates[largest] < candidates[index] {
            largest = index
        }
        let biggest = (candidates[largest] + 1).squareRoot() * 0.5
        let factor = 0.25 / biggest
        let rotation = switch largest {
        case 0:
            simd_quatf(ix: (m[1].z - m[2].y) * factor, iy: (m[2].x - m[0].z) * factor, iz: (m[0].y - m[1].x) * factor,
                       r: biggest)
        case 1:
            simd_quatf(ix: biggest, iy: (m[1].x + m[0].y) * factor, iz: (m[2].x + m[0].z) * factor,
                       r: (m[1].z - m[2].y) * factor)
        case 2:
            simd_quatf(ix: (m[1].x + m[0].y) * factor, iy: biggest, iz: (m[2].y + m[1].z) * factor,
                       r: (m[2].x - m[0].z) * factor)
        default:
            simd_quatf(ix: (m[2].x + m[0].z) * factor, iy: (m[2].y + m[1].z) * factor, iz: biggest,
                       r: (m[0].y - m[1].x) * factor)
        }
        return Pose(translation: SIMD3(matrix.columns.3.x, matrix.columns.3.y, matrix.columns.3.z),
                    rotation: rotation, scale: scale)
    }

    struct BonePhysicsState {
        static let identity = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
        private static let tiny = Float(bitPattern: 0x2880_0000)
        private static let nearlyOne = Float(bitPattern: 0x3F7F_FFFE)

        var spin = identity
        var angles = SIMD3<Float>.zero
        var offset = SIMD3<Float>.zero
        var velocity = SIMD3<Float>.zero
        var rope = SIMD3<Float>.zero
        var ropePrevious = SIMD3<Float>.zero
        var ropeStarted = false
        var matrix = matrix_identity_float4x4

        mutating func step(_ physics: WPEPuppetBonePhysics, scene: simd_float4x4, previous: simd_float4x4, dt: Float,
                           modelScale: Float) {
            func xyz(_ vector: SIMD4<Float>) -> SIMD3<Float> {
                SIMD3(vector.x, vector.y, vector.z)
            }
            let flags = physics.flags
            let axes = Self.regularized(simd_float3x3(xyz(scene.columns.0), xyz(scene.columns.1), xyz(scene.columns.2)))
            let rows = [axes.columns.0, axes.columns.1, axes.columns.2]
            let toLocal = axes.inverse
            let move = xyz(scene.columns.3) - xyz(previous.columns.3)
            let free = SIMD3<Float>(flags & 0x100000 == 0 ? 1 : 0, flags & 0x200000 == 0 ? 1 : 0,
                                    flags & 0x400000 == 0 ? 1 : 0)
            let twist = simd_length_squared(free) == 1 && flags & 8 != 0
            let springs = flags & 2 == 0
            let gravity = flags & 0x1004 == 0x1004 ? toLocal * physics.gravityDirection * physics.mass : .zero

            if flags & 0x2000 != 0 {
                if flags & 4 != 0 {
                    velocity += dt * physics.mass * 1000 * physics.gravityDirection
                }
                offset -= (move + offset) * physics.translationLag
                let damping = min(dt * physics.translationFriction, 1)
                var drive = velocity
                if springs, physics.translationSpring > 0 {
                    let stiffness = physics.translationSpring * dt * 0.5
                    let scale = 1 / (stiffness * dt * 0.5 + 1)
                    drive = scale * velocity - stiffness * scale * offset
                    velocity = (drive - velocity) + drive
                }
                offset += dt * drive
                let locked = [flags & 0x800000 != 0, flags & 0x1000000 != 0, flags & 0x2000000 != 0]
                switch locked.filter(\.self).count {
                case 1:
                    let normal = simd_cross(rows[locked[2] ? 1 : 2], rows[locked[0] ? 1 : 0])
                    let lengthSquared = simd_length_squared(normal)
                    offset -= normal * (simd_dot(normal, offset) / lengthSquared)
                    velocity -= normal * (simd_dot(normal, velocity) / lengthSquared)
                case 2:
                    let axis = simd_normalize(rows[locked[0] ? (locked[1] ? 2 : 1) : 0])
                    offset = axis * simd_dot(axis, offset)
                    velocity = axis * simd_dot(axis, velocity)
                case 3:
                    offset = .zero
                    velocity = .zero
                default:
                    break
                }
                let limit = modelScale * physics.translationLimit
                let lengthSquared = simd_length_squared(offset)
                if limit > 0, lengthSquared > 0, limit * limit <= lengthSquared {
                    let direction = offset / lengthSquared.squareRoot()
                    offset = limit * direction
                    velocity -= max(simd_dot(direction, velocity), 0) * direction
                }
                velocity -= damping * velocity
            }
            let localOffset = toLocal * offset

            if flags & 0x1000 != 0 {
                let tick: Float = 1 / 60
                let frames = dt / tick
                let friction = min(physics.rotationFriction * tick, 1)
                var damping = friction * frames
                var steps = frames
                if frames != 1, friction > .ulpOfOne {
                    damping = Float(1 - pow(1 - Double(friction), Double(frames)))
                    steps = damping / friction
                }
                let previousAxes = Self.regularized(simd_float3x3(xyz(previous.columns.0), xyz(previous.columns.1),
                                                                  xyz(previous.columns.2)))
                let target = toLocal * (previousAxes * physics.tip - move) - localOffset
                let current = WPEParityPuppetAnimator.rotation(euler: angles).act(physics.tip)
                if simd_length_squared(free) == 1 {
                    let locked = 1 - free
                    let swing = current * locked, goal = target * locked
                    if simd_length_squared(swing) > max(simd_length_squared(current) * Self.tiny, .leastNormalMagnitude),
                       simd_length_squared(goal) > max(simd_length_squared(target) * Self.tiny, .leastNormalMagnitude) {
                        let sine = simd_dot(free, simd_cross(swing, goal)), cosine = simd_dot(swing, goal)
                        angles += free * ((sine == 0 && cosine < 0 ? .pi : atan2(sine, cosine)) * physics.rotationLag)
                    }
                } else if simd_length_squared(current) > .leastNormalMagnitude,
                          simd_length_squared(target) > .leastNormalMagnitude {
                    angles = Self.integrate(Self.arc(simd_normalize(current), simd_normalize(target)),
                                            by: physics.rotationLag, onto: angles, twist: nil)
                }
                let constrained = flags & 0x700008 != 0 || springs
                if constrained {
                    _ = constrain(physics, free: free, wrapping: springs && !twist)
                }
                if flags & 4 != 0, simd_length_squared(physics.tip) > .leastNormalMagnitude {
                    let reach = WPEParityPuppetAnimator.rotation(euler: angles).act(physics.tip)
                    let normal = simd_normalize(reach)
                    let pulled = reach - (gravity - simd_dot(gravity, normal) * normal)
                    if simd_length_squared(pulled) > .leastNormalMagnitude, simd_length_squared(reach) > .leastNormalMagnitude {
                        spin = Self.slerp(Self.identity, Self.arc(simd_normalize(pulled), normal), dt) * spin
                    }
                }
                if twist {
                    let projected = simd_quatf(real: spin.real, imag: spin.imag * free)
                    spin = simd_dot(projected, projected) > Self.tiny ? simd_normalize(projected) : Self.identity
                }
                if springs {
                    let rest = WPEParityPuppetAnimator.rotation(euler: angles).conjugate
                    spin = Self.slerp(Self.identity, rest, min(physics.rotationSpring * (.pi / 180) * dt, 1)) * spin
                }
                if flags & 0x10 != 0 {
                    if physics.coneLimit < 180 {
                        spin.real = Float(signOf: spin.real, magnitudeOf: max(abs(spin.real), .ulpOfOne))
                        let bound = abs(spin.real) * tan(max(0, physics.coneLimit) * (.pi / 180) * 0.5)
                        spin.imag = simd_clamp(spin.imag, SIMD3(repeating: -bound), SIMD3(repeating: bound))
                    }
                    let length = simd_length(spin.vector)
                    spin = length > 0 ? simd_quatf(vector: spin.vector / length) : Self.identity
                }
                let before = angles
                angles = Self.integrate(spin, by: steps, onto: angles, twist: twist ? free : nil)
                if constrained {
                    var hit = constrain(physics, free: free, wrapping: springs && !twist)
                    if flags & 8 != 0 {
                        for axis in 0 ..< 3 where angles[axis] != before[axis]
                            && (angles[axis] == physics.angleMin[axis] || angles[axis] == physics.angleMax[axis]) {
                            hit[axis] = true
                        }
                    }
                    if hit.contains(true), steps > 0 {
                        let settled = SIMD3((0 ..< 3).map { hit[$0] ? angles[$0] : before[$0] })
                        let motion = WPEParityPuppetAnimator.rotation(euler: angles)
                            * WPEParityPuppetAnimator.rotation(euler: settled).conjugate
                        spin = Self.slerp(Self.identity, motion, 1 / steps)
                    }
                }
                spin = Self.slerp(spin, Self.identity, damping)
            }
            matrix = simd_float4x4(WPEParityPuppetAnimator.rotation(euler: angles))
            matrix.columns.3 = SIMD4(localOffset, 1)
        }

        private mutating func constrain(_ physics: WPEPuppetBonePhysics, free: SIMD3<Float>, wrapping: Bool) -> [Bool] {
            func wrap(_ value: Float) -> Float {
                value < 0 ? (value - .pi).truncatingRemainder(dividingBy: 2 * .pi) + .pi
                    : (value + .pi).truncatingRemainder(dividingBy: 2 * .pi) - .pi
            }
            if physics.flags & 0x700000 == 0x500000, abs(angles.x) > .pi / 2, abs(angles.z) > .pi / 2 {
                angles = SIMD3(wrap(angles.x + .pi), wrap(.pi - angles.y), wrap(angles.z + .pi))
            }
            if wrapping {
                for axis in 0 ..< 3 where free[axis] != 0 {
                    angles[axis] = wrap(angles[axis])
                }
            }
            let unclamped = angles
            if physics.flags & 8 != 0 {
                angles = simd_min(simd_max(angles, physics.angleMin), physics.angleMax)
            }
            for axis in 0 ..< 3 where free[axis] == 0 {
                angles[axis] = 0
            }
            return (0 ..< 3).map { unclamped[$0] != angles[$0] }
        }

        private static func regularized(_ axes: simd_float3x3) -> simd_float3x3 {
            func lengths(_ matrix: simd_float3x3) -> SIMD3<Float> {
                SIMD3(simd_length_squared(matrix.columns.0), simd_length_squared(matrix.columns.1),
                      simd_length_squared(matrix.columns.2))
            }
            func degenerate(_ matrix: simd_float3x3) -> Bool {
                let determinant = simd_determinant(matrix)
                let squares = lengths(matrix)
                let product = squares.x * squares.y * squares.z
                return !determinant.isFinite || !product.isFinite || determinant * determinant <= product * 1e-8
            }
            guard degenerate(axes) else { return axes }
            let largest = simd_reduce_max(lengths(axes))
            let epsilon = largest.isFinite ? max(largest.squareRoot() * 1e-4, 1e-4) : 1e-4
            let nudged = axes + simd_float3x3(diagonal: SIMD3(repeating: epsilon))
            return degenerate(nudged) ? simd_float3x3(diagonal: SIMD3(repeating: epsilon)) : nudged
        }

        private static func integrate(_ spin: simd_quatf, by amount: Float, onto angles: SIMD3<Float>,
                                      twist axis: SIMD3<Float>?) -> SIMD3<Float> {
            guard let axis else {
                return WPEParityPuppetAnimator.angles(of: simd_float4x4(slerp(identity, spin, amount)
                        * WPEParityPuppetAnimator.rotation(euler: angles)))
            }
            let along = simd_dot(axis, spin.imag)
            return angles + axis * (2 * atan2(spin.real < 0 ? -along : along, abs(spin.real)) * amount)
        }

        static func slerp(_ from: simd_quatf, _ to: simd_quatf, _ amount: Float) -> simd_quatf {
            var to = to.vector
            var cosine = simd_dot(from.vector, to)
            if cosine < 0 {
                to = -to
                cosine = -cosine
            }
            guard cosine <= nearlyOne else {
                return simd_quatf(vector: from.vector * (1 - amount) + to * amount)
            }
            let angle = acos(cosine)
            return simd_quatf(vector: (from.vector * sin((1 - amount) * angle) + to * sin(amount * angle)) / sin(angle))
        }

        static func arc(_ from: SIMD3<Float>, _ to: SIMD3<Float>) -> simd_quatf {
            let cosine = simd_dot(from, to)
            guard cosine < nearlyOne else { return identity }
            guard cosine >= -nearlyOne else {
                var axis = SIMD3(-from.y, from.x, 0)
                if simd_length_squared(axis) < .ulpOfOne {
                    axis = SIMD3(0, -from.z, from.y)
                }
                return simd_quatf(real: cos(Float.pi / 2), imag: simd_normalize(axis) * sin(Float.pi / 2))
            }
            let root = (cosine + 1 + cosine + 1).squareRoot()
            return simd_quatf(real: root * 0.5, imag: simd_cross(from, to) * (1 / root))
        }
    }
}
