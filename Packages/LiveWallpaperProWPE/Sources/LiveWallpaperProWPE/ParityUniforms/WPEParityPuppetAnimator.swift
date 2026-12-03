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
        /// Index in the authored scene layer table, retained even when another layer names a missing animation;
        /// script-created layers number on after that table.
        public let sceneIndex: Int
        public let animation: WPEPuppetAnimation
        public let mode: Mode
        /// Removed by the object update in which it finishes (IImageLayer.playSingleAnimation).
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
            case .loop: return time < previousTime
            case .mirror: return reversing != previousReversing
            case .single: return finished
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
    /// `Layer.sceneIndex` of each layer whose ended condition fired in the last object update, in layer order;
    /// includes the played-once layers that update removed.
    public private(set) var endedLayers: [Int] = []
    /// MDAT points children attach to, in model order.
    public let attachments: [WPEPuppetAttachment]
    private let animations: [WPEPuppetAnimation]
    /// Script-created layers take indices after the authored table; removed indices are never reused.
    private var nextSceneIndex: Int
    private let parents: [Int?]
    private let boneNames: [String]
    private let restLocal: [simd_float4x4]
    /// puppet+0x230: each rest local split into T, R, S; the first layer's base and every additive reference.
    private let restPose: [Pose]
    private let inverseBindWorld: [simd_float4x4]
    private var poses: [Pose?] = []
    /// Mesh0's MDMP record; nil when it has no targets.
    private let morph: WPEPuppetMorph?
    /// puppet+0x398: bit `index & 63` marks target `index` as weighted this frame.
    private var morphMask: UInt64 = 0
    /// puppet+0x3a0, one weight per mesh0 target.
    private var morphWeights: [Float] = []

    /// Disabled layers remain addressable; FUN_1401fdf90 skips their update/evaluation, not their identity.
    /// A layer naming an animation absent from the model still has no evaluable animation.
    public init(model: WPEPuppetModel, layers sceneLayers: [WPESceneAnimationLayer]) {
        layers = sceneLayers.enumerated().compactMap { index, scene in
            Self.layer(scene, sceneIndex: index, animations: model.animations, once: false)
        }
        animations = model.animations
        attachments = model.attachments
        nextSceneIndex = sceneLayers.count
        // The MDLS parser keeps a parent only when it precedes the bone, so one forward pass composes worlds.
        parents = model.bones.enumerated().map { index, bone in bone.parentIndex.flatMap { $0 < index ? $0 : nil } }
        boneNames = model.bones.map(\.name)
        let rawLocal = model.bones.map {
            WPEMdlParser.matrix(fromColumnMajorFloats: $0.rawMatrix) ?? matrix_identity_float4x4
        }
        // 1401fdf90.c:583-593: the extras replace the rest pose only; 1401fbae0.c:356-464 binds from raw.
        let extras = model.bones.compactMap { $0.restMatrix.flatMap(WPEMdlParser.matrix(fromColumnMajorFloats:)) }
        restLocal = extras.count == rawLocal.count ? extras : rawLocal
        restPose = restLocal.map { Self.pose(of: $0) }
        inverseBindWorld = Self.world(locals: rawLocal, parents: parents).map(\.inverse)
        boneWorld = Self.world(locals: restLocal, parents: parents)
        boneLocal = restLocal
        palette = boneWorld
        if model.meshes.first.map({ $0.flags & 4 != 0 }) == true {
            bonesAlpha = [Float](repeating: 1, count: restLocal.count)
        }
        poses = [Pose?](repeating: nil, count: restLocal.count)
        morph = model.meshes.first?.morph.flatMap { $0.targets.isEmpty ? nil : $0 }
        morphWeights = [Float](repeating: 0, count: morph?.targets.count ?? 0)
        evaluate()
    }

    private static func layer(_ scene: WPESceneAnimationLayer, sceneIndex: Int, animations: [WPEPuppetAnimation],
                              once: Bool) -> Layer? {
        guard let animation = animations.first(where: { $0.id == scene.animation }) else {
            return nil
        }
        let frameDuration = 1 / animation.fps
        // A played-once layer stops at its end exactly like a single-mode animation.
        let mode = once ? .single : Mode(animation.mode)
        var layer = Layer(id: scene.id, sceneIndex: sceneIndex, animation: animation, mode: mode, playsOnce: once,
                          name: scene.name, enabled: scene.visible, rate: Float(scene.rate),
                          blend: Float(scene.blend), additive: scene.additive, blendOut: mode == .single && scene.blendOut,
                          blendTime: Float(scene.blendTime), frameDuration: frameDuration,
                          duration: Float(animation.frameCount) * frameDuration, blendIn: scene.blendIn)
        layer.updateWeight()
        return layer
    }

    public mutating func advance(dt: Double) {
        endedLayers.removeAll(keepingCapacity: true)
        for index in layers.indices where layers[index].enabled {
            if layers[index].advance(Float(dt) * layers[index].rate) {
                endedLayers.append(layers[index].sceneIndex)
            }
        }
        layers.removeAll { $0.playsOnce && $0.finished }
        evaluate()
    }

    /// The first model animation with this name.
    public func animationID(named name: String) -> Int? {
        animations.first { $0.name == name }?.id
    }

    /// A script-created layer, evaluated from the next object update; nil when the model lacks the animation.
    /// `autosort` inserts it before the first additive layer instead of after every layer.
    public mutating func addLayer(_ scene: WPESceneAnimationLayer, once: Bool, autosort: Bool) -> Int? {
        guard let layer = Self.layer(scene, sceneIndex: nextSceneIndex, animations: animations, once: once) else {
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

    /// A script write into this frame's pose: descendants recompose now, the next update overwrites it.
    public mutating func setBoneLocal(_ matrix: simd_float4x4, at bone: Int) {
        boneLocal[bone] = matrix
        compose(from: bone)
    }

    /// Writes the local that puts `bone` at `world` (puppet space) under its parent's current world.
    public mutating func setBoneWorld(_ world: simd_float4x4, at bone: Int) {
        setBoneLocal(parents[bone].map { boneWorld[$0].inverse * world } ?? world, at: bone)
    }

    /// The first mesh0 morph target with this non-empty name.
    public func blendShapeIndex(named name: String) -> Int? {
        name.isEmpty ? nil : morph?.targets.firstIndex { $0.name == name }
    }

    public var blendShapeCount: Int {
        morphWeights.count
    }

    public func blendShapeWeight(at index: Int) -> Float {
        morphWeights[index]
    }

    /// 1402105c0.c:46-58: a weight below FLT_EPSILON clears the target's bit, `1 << (index & 31)` sign-extended.
    public mutating func setBlendShapeWeight(_ weight: Float, at index: Int) {
        morphWeights[index] = weight
        let bit = UInt64(bitPattern: Int64(Int32(bitPattern: UInt32(1) << UInt32(index & 31))))
        if abs(weight) < .ulpOfOne {
            morphMask &= ~bit
        } else {
            morphMask |= bit
        }
    }

    /// 14020fa10.c:36-57: X, Y, Z radians of the Z·Y·X rotation in the 3×3, read without removing scale.
    public static func angles(of matrix: simd_float4x4) -> SIMD3<Float> {
        let (x, y, z) = (matrix.columns.0, matrix.columns.1, matrix.columns.2)
        let yaw = atan2(x.y, x.x)
        let pitch = atan2(-x.z, (y.z * y.z + z.z * z.z).squareRoot())
        let roll = atan2(sin(yaw) * z.x - cos(yaw) * z.y, cos(yaw) * y.y - sin(yaw) * y.x)
        return SIMD3(roll, pitch, yaw)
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
        if let morph {
            // 14020cff0.c:50-160: lane 0 holds the count and the scale, then up to 11 set targets in index order.
            var offsets = [UInt32](repeating: 0, count: 12)
            var weights = [Float](repeating: 0, count: 12)
            weights[0] = morph.scale
            var count = 0
            for index in morphWeights.indices where count < 11 && morphMask >> UInt64(index & 63) & 1 != 0 {
                count += 1
                offsets[count] = UInt32(index * morph.vertexCount)
                weights[count] = morphWeights[index]
            }
            offsets[0] = UInt32(count)
            result["g_MorphOffsets"] = .array(stride(from: 0, to: 12, by: 4).map { .uintVector(Array(offsets[$0 ..< $0 + 4])) })
            result["g_MorphWeights"] = .array(stride(from: 0, to: 12, by: 4).map { .vector(Array(weights[$0 ..< $0 + 4])) })
        }
        return result
    }

    /// The R16G16B16A16_SNORM morph texture (1401fbae0.c:246-321): texel 0 is (0, 0, 0, 1), texel 1 + t·vc + v
    /// holds target t's vertex v; nil when mesh0 has no targets.
    public static func morphTexels(_ mesh: WPEPuppetMesh) -> (side: Int, texels: [Int16])? {
        guard let morph = mesh.morph, !morph.targets.isEmpty else { return nil }
        let count = morph.targets.count * morph.vertexCount + 1
        var side = Int(Double(count).squareRoot())
        if side * side < count {
            side += 1
        }
        var texels = [Int16](repeating: 0, count: side * side * 4)
        texels[3] = .max
        // :286: only a mesh with the alpha blob writes the target texels.
        guard mesh.flags & 0x1000 != 0 else { return (side, texels) }
        for (targetIndex, target) in morph.targets.enumerated() {
            guard let alpha = target.alpha else { continue }
            for vertex in 0 ..< morph.vertexCount {
                let texel = (1 + targetIndex * morph.vertexCount + vertex) * 4
                texels.replaceSubrange(texel ..< texel + 3, with: target.positions[vertex * 3 ..< vertex * 3 + 3])
                texels[texel + 3] = alpha[vertex]
            }
        }
        return (side, texels)
    }

    static func packedRows(_ palette: [simd_float4x4]) -> [SIMD4<Float>] {
        palette.flatMap { matrix in
            let rows = matrix.transpose
            return [rows.columns.0, rows.columns.1, rows.columns.2]
        }
    }

    /// FUN_140170580 truncates the Float quotient to Int32 with CVTTSS2SI before clamping A. Its masked-invalid
    /// result is Int32.min, including NaN, infinity and finite overflow; the interpolation factor stays unchanged.
    static func frame(time: Float, frameDuration: Float, frameCount: Int) -> (a: Int, b: Int, t: Float) {
        let index = Int32(exactly: (time / frameDuration).rounded(.towardZero)) ?? Int32.min
        let a = min(max(Int(index), 0), max(frameCount - 1, 0))
        return (a, min(a + 1, frameCount), time.truncatingRemainder(dividingBy: frameDuration) / frameDuration)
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

    private mutating func evaluate() {
        // nil = untouched by every layer, drawn at its MDLS rest matrix.
        for bone in poses.indices {
            poses[bone] = nil
        }
        for bone in bonesAlpha.indices {
            bonesAlpha[bone] = 1
        }
        morphMask = 0
        for target in morphWeights.indices {
            morphWeights[target] = 0
        }
        for layer in layers where layer.enabled {
            let frame = Self.frame(time: layer.time, frameDuration: layer.frameDuration,
                                   frameCount: layer.animation.frameCount)
            evaluateAlpha(layer, frame: frame)
            evaluateMorph(layer, frame: frame)
            for channel in layer.animation.channels where poses.indices.contains(channel.boneIndex) {
                let bone = channel.boneIndex
                let sample = Self.interpolate(channel.keyframes[frame.a], channel.keyframes[frame.b], t: frame.t)
                if layer.additive {
                    poses[bone] = Self.add(sample, reference: restPose[bone], onto: poses[bone] ?? restPose[bone],
                                           weight: layer.weight)
                } else if layer.weight == 1 {
                    // FUN_1401f89a0 overwrites instead of blending when the weight is exactly 1.
                    poses[bone] = sample
                } else {
                    poses[bone] = Self.blend(sample, over: poses[bone] ?? restPose[bone], weight: layer.weight)
                }
            }
        }
        for bone in poses.indices {
            boneLocal[bone] = poses[bone]?.matrix ?? restLocal[bone]
        }
        compose(from: 0)
    }

    /// Parents precede their children, so recomposing from `first` covers every descendant of it.
    private mutating func compose(from first: Int) {
        for bone in first ..< boneLocal.count {
            boneWorld[bone] = parents[bone].map { boneWorld[$0] * boneLocal[bone] } ?? boneLocal[bone]
            palette[bone] = boneWorld[bone] * inverseBindWorld[bone]
        }
    }

    private mutating func evaluateAlpha(_ layer: Layer, frame: (a: Int, b: Int, t: Float)) {
        guard !bonesAlpha.isEmpty, let block = layer.animation.tail?.blendCurves, block.hasCurves else { return }
        for (bone, curve) in block.curves.enumerated() where bonesAlpha.indices.contains(bone) {
            guard layer.animation.channels.indices.contains(bone), layer.animation.channels[bone].flags & 3 != 1,
                  curve.values.indices.contains(frame.a), curve.values.indices.contains(frame.b) else { continue }
            let sample = curve.values[frame.a] * (1 - frame.t) + curve.values[frame.b] * frame.t
            let previous = bonesAlpha[bone]
            if layer.additive {
                // 1401ffcb1..fff35: add the delta from one, bounded by the previous value and sampled value.
                bonesAlpha[bone] = min(max(previous + (sample - 1) * layer.weight, min(previous, sample)),
                                       max(previous, sample))
            } else if layer.weight == 1 {
                bonesAlpha[bone] = sample
            } else {
                bonesAlpha[bone] = previous * (1 - layer.weight) + sample * layer.weight
            }
        }
    }

    /// Mesh0's tracks of the layer's clip; a sample below FLT_EPSILON leaves its target's bit unset.
    private mutating func evaluateMorph(_ layer: Layer, frame: (a: Int, b: Int, t: Float)) {
        guard let tracks = layer.animation.tail?.morphTracks.first else { return }
        for track in tracks where morphWeights.indices.contains(track.targetIndex) {
            let target = track.targetIndex
            let sample = track.values[frame.a] * (1 - frame.t) + track.values[frame.b] * frame.t
            let bit = UInt64(1) << UInt64(target & 63)
            let weighted = abs(sample) >= .ulpOfOne
            let previous = morphWeights[target]
            if layer.additive {
                // 1401fdf90.c:1087-1155: add sample · weight, bounded by the previous value and that addend.
                guard weighted else { continue }
                let added = sample * layer.weight
                morphMask |= bit
                morphWeights[target] = min(max(previous + added, min(previous, added)), max(previous, added))
            } else if layer.weight == 1 {
                // :1345-1366 overwrites and clears the bit of a negligible sample.
                if weighted {
                    morphMask |= bit
                    morphWeights[target] = sample
                } else {
                    morphMask &= ~bit
                }
            } else {
                // :988-1006
                if weighted {
                    morphMask |= bit
                }
                morphWeights[target] = previous * (1 - layer.weight) + sample * layer.weight
            }
        }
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

    /// The MDLS local split into T, R, S (1401fdf90.c:587-676); the negative-determinant flip.
    private static func pose(of matrix: simd_float4x4) -> Pose {
        let axes = [matrix.columns.0, matrix.columns.1, matrix.columns.2].map { SIMD3($0.x, $0.y, $0.z) }
        var scale = SIMD3(simd_length(axes[0]), simd_length(axes[1]), simd_length(axes[2]))
        if simd_determinant(matrix) < 0 {
            scale.x = -scale.x
        }
        let basis = (0 ..< 3).map { scale[$0] == 0 ? axes[$0] : axes[$0] / scale[$0] }
        return Pose(translation: SIMD3(matrix.columns.3.x, matrix.columns.3.y, matrix.columns.3.z),
                    rotation: simd_quatf(simd_float3x3(basis)), scale: scale)
    }
}
