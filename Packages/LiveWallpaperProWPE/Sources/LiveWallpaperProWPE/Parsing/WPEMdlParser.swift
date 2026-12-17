import Foundation
import LiveWallpaperCore
import simd

public struct WPEPuppetModel: Equatable, Sendable {
    public let version: Int
    public let meshes: [WPEPuppetMesh]
    public let bones: [WPEPuppetBone]
    public let animations: [WPEPuppetAnimation]
    /// MDAT anchors mapping a named scene attachment to a bone and bind transform.
    public let attachments: [WPEPuppetAttachment]
    public let modelFlags: UInt32
    public let meshGroups: [WPEPuppetMeshGroup]
    public let stateMachines: [WPEPuppetStateMachine]
    public let blendParameters: [WPEPuppetBlendParameter]
    public let blendAnimations: [WPEPuppetBlendAnimation]
    public let ik: WPEPuppetIK
    public let boneShapes: [WPEPuppetBoneShape]

    public init(
        version: Int,
        meshes: [WPEPuppetMesh],
        bones: [WPEPuppetBone] = [],
        animations: [WPEPuppetAnimation] = [],
        attachments: [WPEPuppetAttachment] = [],
        modelFlags: UInt32 = 0,
        meshGroups: [WPEPuppetMeshGroup] = [],
        stateMachines: [WPEPuppetStateMachine] = [],
        blendParameters: [WPEPuppetBlendParameter] = [],
        blendAnimations: [WPEPuppetBlendAnimation] = [],
        ik: WPEPuppetIK = WPEPuppetIK(),
        boneShapes: [WPEPuppetBoneShape] = []
    ) {
        self.version = version
        self.meshes = meshes
        self.bones = bones
        self.animations = animations
        self.attachments = attachments
        self.modelFlags = modelFlags
        self.meshGroups = meshGroups
        self.stateMachines = stateMachines
        self.blendParameters = blendParameters
        self.blendAnimations = blendAnimations
        self.ik = ik
        self.boneShapes = boneShapes
    }
}

public struct WPEPuppetBoneShape: Equatable, Sendable {
    public let size: SIMD3<Float>
    public let matrix: simd_float4x4

    public init(size: SIMD3<Float>, matrix: simd_float4x4) {
        self.size = size
        self.matrix = matrix
    }
}

public struct WPEMdlParseAudit: Equatable, Sendable {
    public enum SectionKind: Equatable, Sendable {
        case mdlvHeader
        case mdlvMesh
        case mdls
        case mdat
        case mdla
        case mdmp
        case mdle
    }

    public struct KnownSkip: Equatable, Sendable {
        public let label: String
        public let range: Range<Int>
    }

    public struct SectionRecord: Equatable, Sendable {
        public let kind: SectionKind
        public let label: String
        public let range: Range<Int>
        public let intentionallySkippedRanges: [KnownSkip]
    }

    public struct Gap: Equatable, Sendable {
        public let range: Range<Int>
    }

    public let sections: [SectionRecord]
    public let unexplainedGaps: [Gap]
    public let trailingLeftover: Range<Int>?
}

public enum WPEPuppetIndexElementWidth: Int, Equatable, Hashable, Sendable {
    case uint16 = 2
    case uint32 = 4
}

public struct WPEPuppetMeshBounds: Equatable, Sendable {
    public let minimum: SIMD3<Float>
    public let maximum: SIMD3<Float>

    public init(minimum: SIMD3<Float>, maximum: SIMD3<Float>) {
        self.minimum = minimum
        self.maximum = maximum
    }
}

public struct WPEPuppetMesh: Equatable, Sendable {
    public let materialPath: String
    public let vertices: [WPEPuppetVertex]
    /// Complete immutable authored input; parity shaders consume this instead of legacy typed projections.
    public let vertexStream: WPEPuppetVertexStream?
    /// Optional MDLV21 companion bytes. Its shader semantics are not inferred from its old "UV2" label.
    public let companion: WPEPuppetMeshCompanion?
    /// CPU-side indices are normalized to UInt32. `indexElementWidth` preserves the authored MDL
    /// representation so the Metal upload and draw call use the matching index type.
    public let indices: [UInt32]
    public let indexElementWidth: WPEPuppetIndexElementWidth
    public let parts: [WPEPuppetMeshPart]
    public let bounds: WPEPuppetMeshBounds?
    /// Stored integers are mesh part-table indices, not `WPEPuppetMeshPart.id` (IDs may repeat). WPE stores the target list before the source list; every target is clipped by the union of every source.
    public let clipGroups: [WPEPuppetClipGroup]
    /// Vertex format bits (WPE mesh record +0x38); `WPEPuppetVertexLayout(format:)` gives the stride.
    public let vertexFormat: UInt32
    /// Mesh flags (record +0x18): bit 1 marks the blend mesh (puppet+0x390), bit 3 the segmented draw.
    public let flags: UInt32
    /// MDMP targets of this mesh; nil when it has none.
    public fileprivate(set) var morph: WPEPuppetMorph?

    public init(
        materialPath: String,
        vertices: [WPEPuppetVertex],
        indices: [UInt32],
        indexElementWidth: WPEPuppetIndexElementWidth = .uint16,
        parts: [WPEPuppetMeshPart],
        bounds: WPEPuppetMeshBounds? = nil,
        clipGroups: [WPEPuppetClipGroup] = [],
        vertexFormat: UInt32 = 0,
        flags: UInt32 = 0,
        vertexStream: WPEPuppetVertexStream? = nil,
        companion: WPEPuppetMeshCompanion? = nil,
        morph: WPEPuppetMorph? = nil
    ) {
        self.vertexFormat = vertexFormat
        self.flags = flags
        self.morph = morph
        self.materialPath = materialPath
        self.vertices = vertices
        self.vertexStream = vertexStream
        self.companion = companion
        self.indices = indices
        self.indexElementWidth = indexElementWidth
        self.parts = parts
        self.bounds = bounds
        self.clipGroups = clipGroups
    }
}

/// One mesh's MDMP0001 record (140261880.c:3128-3226).
public struct WPEPuppetMorph: Equatable, Sendable {
    public struct Target: Equatable, Sendable {
        public let name: String
        /// SNORM16 x, y, z per vertex.
        public let positions: [Int16]
        /// Mesh flag 0x400; SNORM16 x, y, z per vertex.
        public let normals: [Int16]?
        /// Mesh flag 0x1000; one SNORM16 per vertex.
        public let alpha: [Int16]?
        public let modifier: Modifier?

        public init(name: String, positions: [Int16], normals: [Int16]?, alpha: [Int16]?, modifier: Modifier? = nil) {
            self.name = name
            self.positions = positions
            self.normals = normals
            self.alpha = alpha
            self.modifier = modifier
        }
    }

    public struct Modifier: Equatable, Sendable {
        public let bone: Int
        public let rule: UInt32
        public let start: Float
        public let end: Float

        public init(bone: Int, rule: UInt32, start: Float, end: Float) {
            self.bone = bone
            self.rule = rule
            self.start = start
            self.end = end
        }
    }

    /// Mesh +0x60, uploaded as g_MorphWeights[0].
    public let scale: Float
    /// Mesh +0x64 after each target lowers it to its positions' vertex count.
    public let vertexCount: Int
    public let targets: [Target]

    public init(scale: Float, vertexCount: Int, targets: [Target]) {
        self.scale = scale
        self.vertexCount = vertexCount
        self.targets = targets
    }
}

/// One morph-target weight track of an MDLA ≥4 clip (140261880.c:2504-2668).
public struct WPEPuppetMorphTrack: Equatable, Sendable {
    public let targetIndex: Int
    /// One weight per frame, frameCount + 1 of them.
    public let values: [Float]

    public init(targetIndex: Int, values: [Float]) {
        self.targetIndex = targetIndex
        self.values = values
    }
}

public struct WPEPuppetClipGroup: Equatable, Sendable {
    public let maskName: String
    public let sourcePartIndices: [Int]
    public let targetPartIndices: [Int]
    /// 140261880:355–361,525–529 copies the word immediately after the name to entry +0x44.
    public let flags: UInt32

    public init(maskName: String, sourcePartIndices: [Int], targetPartIndices: [Int], flags: UInt32 = 0) {
        self.maskName = maskName
        self.sourcePartIndices = sourcePartIndices
        self.targetPartIndices = targetPartIndices
        self.flags = flags
    }
}

public struct WPEPuppetVertex: Hashable, Sendable {
    /// Object-local target geometry. Do not derive this from `uv`: puppet textures can be atlases.
    public let position: SIMD3<Float>
    public let uv: SIMD2<Float>
    public let skinBlendIndices: SIMD4<Int32>
    public let skinBlendWeights: SIMD4<Float>
    /// Model-local vertex normal, or `(0, 0, 1)` when unauthored. Only the 3D scene-model path consumes it; the 2D puppet path leaves it untouched.
    public let normal: SIMD3<Float>

    public init(
        position: SIMD3<Float>,
        uv: SIMD2<Float>,
        skinBlendIndices: SIMD4<Int32> = SIMD4<Int32>(0, 0, 0, 0),
        skinBlendWeights: SIMD4<Float> = SIMD4<Float>(1, 0, 0, 0),
        normal: SIMD3<Float> = SIMD3<Float>(0, 0, 1)
    ) {
        self.position = position
        self.uv = uv
        self.skinBlendIndices = skinBlendIndices
        self.skinBlendWeights = skinBlendWeights
        self.normal = normal
    }
}

public struct WPEPuppetBone: Equatable, Sendable {
    public let index: Int
    public let parentIndex: Int?
    /// Raw MDLS metadata retained for future runtime animation. Parser must not bake it into MDLV vertices.
    public let rawMatrix: [Float]
    /// MDLS0002 per-bone world-bind payload. Retained as file-authored evidence;
    /// palette evaluation must not consume it until the composition rule is oracle-proven.
    public let worldBindMatrix: [Float]?
    /// MDLS0002 extras entry, the rest local (1401fdf90.c:583-593); nil = no extras block, rest is `rawMatrix`.
    public let restMatrix: [Float]?
    public let name: String
    public let simulationType: Int32
    public let simulationJSON: String
    public let physics: WPEPuppetBonePhysics?

    public init(
        index: Int,
        parentIndex: Int?,
        rawMatrix: [Float],
        worldBindMatrix: [Float]? = nil,
        restMatrix: [Float]? = nil,
        name: String = "",
        simulationType: Int32 = 0,
        simulationJSON: String = "",
        physics: WPEPuppetBonePhysics? = nil
    ) {
        self.index = index
        self.parentIndex = parentIndex
        self.rawMatrix = rawMatrix
        self.worldBindMatrix = worldBindMatrix
        self.restMatrix = restMatrix
        self.name = name
        self.simulationType = simulationType
        self.simulationJSON = simulationJSON
        self.physics = physics
    }
}

public struct WPEPuppetBonePhysics: Equatable, Sendable {
    public var flags: UInt32
    public var rotationSpring: Float = 0
    public var translationSpring: Float = 0
    public var rotationFriction: Float = 0
    public var translationFriction: Float = 0
    public var rotationLag: Float = 1
    public var translationLag: Float = 1
    public var gravityDirection: SIMD3<Float> = .zero
    public var mass: Float = 1000
    public var tip: SIMD3<Float> = .zero
    public var translationLimit: Float = 0
    public var angleMin: SIMD3<Float> = .zero
    public var angleMax: SIMD3<Float> = .zero
    public var coneLimit: Float = 0
    public var ikDepth = 2
    public var ikRangeDistance: Float = 50
    public var ikRotationMinimum: Float = 0
    public var ikRotationMaximum: Float = 0

    public var simulates: Bool {
        flags & 0x3000 != 0 && flags & 3 != 0
    }

    public init?(json: String, mdlvVersion: Int) {
        guard let root = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else { return nil }
        func boolean(_ key: String) -> Bool? {
            guard let value = root[key] as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() else { return nil }
            return value.boolValue
        }
        func number(_ key: String) -> Float? {
            guard let value = root[key] as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID() else { return nil }
            return value.floatValue
        }
        func vector(_ key: String) -> SIMD3<Float>? {
            guard let text = root[key] as? String else { return nil }
            var result = SIMD3<Float>.zero
            var rest = Substring(text)
            for lane in 0 ..< 3 where !rest.isEmpty {
                result[lane] = Float(String(rest).withCString { strtod($0, nil) })
                guard let space = rest.firstIndex(of: " ") else { break }
                rest = rest[space...].drop { $0 == " " }
            }
            return result
        }
        func follow(_ key: String) -> Float? {
            number(key).map { min(max(1 - $0 / 100, 0), 1) }
        }
        flags = [("ik", 0x4000), ("ikce", 0x8000), ("r", 0x1000), ("t", 0x2000), ("se", 1), ("re", 2)]
            .reduce(0) { boolean($1.0) == true ? $0 | UInt32($1.1) : $0 }
        guard simulates || flags & 0xC000 != 0 else { return nil }
        if simulates || flags & 0x4000 != 0 {
            if boolean("ge") == true {
                flags |= 4
            }
            gravityDirection = vector("gd") ?? gravityDirection
            mass = number("m") ?? mass
            translationFriction = number("tf") ?? translationFriction
        }
        if simulates {
            rotationSpring = number("rs") ?? rotationSpring
            translationSpring = number("ts") ?? translationSpring
            rotationFriction = number("rf") ?? rotationFriction
            tip = vector("tp") ?? tip
            translationLimit = number("tm") ?? translationLimit
            rotationLag = follow("ri") ?? rotationLag
            translationLag = follow("ti") ?? translationLag
            if boolean("la") == true {
                flags |= 8
                angleMin = vector("lamin") ?? angleMin
                angleMax = vector("lamax") ?? angleMax
            }
            if boolean("lt") == true {
                flags |= 0x10
                coneLimit = number("ltmax") ?? coneLimit
            }
            for (keys, bit) in [(["rax", "ray", "raz"], UInt32(0x100000)), (["tax", "tay", "taz"], 0x800000)] {
                let values = keys.compactMap(boolean)
                guard values.count == 3 else { continue }
                for (lane, value) in values.enumerated() where !value {
                    flags |= bit << lane
                }
            }
        } else if flags & 0x4000 != 0 {
            translationFriction = min(max(translationFriction / 100 * (translationFriction / 100), 0), 1)
            if let depth = root["ikd"] as? NSNumber, CFGetTypeID(depth) != CFBooleanGetTypeID() {
                let native = CFNumberIsFloatType(depth)
                    ? Int32(truncatingIfNeeded: depth.doubleValue.bitPattern)
                    : Int32(truncatingIfNeeded: depth.int64Value)
                ikDepth = native < 2 ? 1 : Int(native)
            }
            flags |= [("ikg", 0x20), ("ikse", 0x80), ("ikfe", 0x100)]
                .reduce(0) { boolean($1.0) == true ? $0 | UInt32($1.1) : $0 }
            if boolean("ikr") == true {
                flags |= 0x40
                ikRangeDistance = number("ikrd").map { max($0, 1) } ?? ikRangeDistance
            }
        } else {
            ikRotationMinimum = number("ikrminl") ?? ikRotationMinimum
            ikRotationMaximum = number("ikrmaxl") ?? ikRotationMaximum
        }
        guard mdlvVersion < 26, flags & 0x1000 != 0 else { return }
        if flags & 2 == 0 {
            if flags & 1 != 0 {
                rotationLag *= 0.7
                rotationSpring *= 0.75
            }
        } else {
            if flags & 4 != 0 {
                if flags & 0x2000 == 0 {
                    mass = rotationLag * 6 * mass
                }
                rotationFriction *= 2 / 3
            }
            rotationLag *= 0.5
        }
    }
}

public struct WPEPuppetAttachment: Equatable, Sendable {
    public let name: String
    public let boneIndex: Int
    /// MDAT0001 bind transform in the parent puppet's model space, stored as 16 little-endian
    /// f32 in column-major simd/Metal order.
    public let bindMatrix: [Float]

    public init(name: String, boneIndex: Int, bindMatrix: [Float]) {
        self.name = name
        self.boneIndex = boneIndex
        self.bindMatrix = bindMatrix
    }

    public var matrix: simd_float4x4 {
        WPEMdlParser.matrix(fromColumnMajorFloats: bindMatrix) ?? matrix_identity_float4x4
    }
}

public struct WPEPuppetIK: Equatable, Sendable {
    public struct Target: Equatable, Sendable {
        public let name: String
        public let boneIndex: Int
        public let kind: UInt32
        public let matrix: simd_float4x4
        public var restMatrix: simd_float4x4?
    }

    public struct Link: Equatable, Sendable {
        public let boneIndex: Int
        public let flags: UInt32
        public let reach: Float
        public let minimum: Float
        public let bones: [Int]
    }

    public struct Segment: Equatable, Sendable {
        public let boneIndex: Int
        public let links: [Link]
    }

    public struct Chain: Equatable, Sendable {
        public let boneIndex: Int
        public let targets: [Int]
        public let segments: [Segment]
    }

    public struct Constraint: Equatable, Sendable {
        public let boneIndex: Int
        public let weightIndex: Int
        public let sourceBone: Int
        public let flags: UInt32
        public let parameter: UInt32
        public let value: Float
    }

    public var targets: [Target]
    public var lengths: [Float]
    public var restDirections: [[Int: SIMD3<Float>]]
    public var chains: [Chain]
    public var constraints: [Constraint]

    public init(targets: [Target] = [], lengths: [Float] = [], restDirections: [[Int: SIMD3<Float>]] = [],
                chains: [Chain] = [], constraints: [Constraint] = []) {
        self.targets = targets
        self.lengths = lengths
        self.restDirections = restDirections
        self.chains = chains
        self.constraints = constraints
    }
}

public struct WPEPuppetMeshPart: Hashable, Sendable {
    public let id: UInt32
    public let start: Int
    public let count: Int

    public init(id: UInt32, start: Int, count: Int) {
        self.id = id
        self.start = start
        self.count = count
    }
}

/// Baked skeletal animation from the MDLA section. Channels are stored in MDLS bone
/// order; each keyframe is a per-frame TRS transform (no curve interpolation in the file).
public struct WPEPuppetAnimation: Equatable, Sendable {
    public let id: Int
    public let name: String
    /// Playback mode from the file, interpreted by `WPEParityPuppetAnimator`.
    public let mode: String
    public let fps: Float
    public let frameCount: Int
    public let channels: [WPEPuppetAnimChannel]
    public let sourceRange: Range<Int>?
    public let tail: WPEPuppetAnimationTail?
    public let flags: UInt32

    public var keyframeCount: Int {
        frameCount + (flags & 0xC == 0 ? 1 : 0)
    }

    public init(
        id: Int,
        name: String,
        mode: String,
        fps: Float,
        frameCount: Int,
        channels: [WPEPuppetAnimChannel],
        sourceRange: Range<Int>? = nil,
        tail: WPEPuppetAnimationTail? = nil,
        flags: UInt32 = 0
    ) {
        self.id = id
        self.name = name
        self.mode = mode
        self.fps = fps
        self.frameCount = frameCount
        self.channels = channels
        self.sourceRange = sourceRange
        self.tail = tail
        self.flags = flags
    }
}

public struct WPEPuppetAnimationCurve: Equatable, Sendable {
    public let reserved: UInt32
    public let values: [Float]
    public let sourceRange: Range<Int>

    public init(reserved: UInt32, values: [Float], sourceRange: Range<Int>) {
        self.reserved = reserved
        self.values = values
        self.sourceRange = sourceRange
    }
}

public struct WPEPuppetAnimationCurveBlock: Equatable, Sendable {
    /// Absolute range including the one-byte `has_curves` discriminator.
    public let sourceRange: Range<Int>
    public let hasCurves: Bool
    public let curves: [WPEPuppetAnimationCurve]

    public init(sourceRange: Range<Int>, hasCurves: Bool, curves: [WPEPuppetAnimationCurve]) {
        self.sourceRange = sourceRange
        self.hasCurves = hasCurves
        self.curves = curves
    }
}

public struct WPEPuppetAnimationRawSegment: Equatable, Sendable {
    public let sourceRange: Range<Int>
    public let bytes: Data

    public init(sourceRange: Range<Int>, bytes: Data) {
        self.sourceRange = sourceRange
        self.bytes = bytes
    }
}

public struct WPEPuppetAnimationEvent: Equatable, Sendable {
    public let time: Float
    public let payload: String

    public init(time: Float, payload: String) {
        self.time = time
        self.payload = payload
    }
}

public struct WPEPuppetAnimationTail: Equatable, Sendable {
    public let mdlaVersion: Int
    public let sourceRange: Range<Int>
    /// `nil` below MDLA0003, which has no such block.
    public let blendCurves: WPEPuppetAnimationCurveBlock?
    /// `nil` for MDLA0005; MDLA0006 preserves a block even when `hasCurves == false`.
    public let scalarCurves: WPEPuppetAnimationCurveBlock?
    public let unknownSegments: [WPEPuppetAnimationRawSegment]
    /// Per MDLV mesh (clip+0x138); empty when the clip has no morph block.
    public let morphTracks: [[WPEPuppetMorphTrack]]
    public let blocks: [WPEPuppetAnimationBlock]
    public let events: [WPEPuppetAnimationEvent]
    public let syncEvents: [WPEPuppetAnimationEvent]
    public let targetChannels: [WPEPuppetAnimChannel]
    public let constraintCurves: [WPEPuppetAnimationCurve]
    public let motionBone: Int?
    public let reference: WPEPuppetAnimationReference?
    public let segments: WPEPuppetAnimationSegments?

    public init(
        mdlaVersion: Int,
        sourceRange: Range<Int>,
        blendCurves: WPEPuppetAnimationCurveBlock?,
        scalarCurves: WPEPuppetAnimationCurveBlock?,
        unknownSegments: [WPEPuppetAnimationRawSegment],
        morphTracks: [[WPEPuppetMorphTrack]] = [],
        blocks: [WPEPuppetAnimationBlock] = [],
        events: [WPEPuppetAnimationEvent] = [],
        syncEvents: [WPEPuppetAnimationEvent] = [],
        targetChannels: [WPEPuppetAnimChannel] = [],
        constraintCurves: [WPEPuppetAnimationCurve] = [],
        motionBone: Int? = nil,
        reference: WPEPuppetAnimationReference? = nil,
        segments: WPEPuppetAnimationSegments? = nil
    ) {
        self.motionBone = motionBone
        self.reference = reference
        self.segments = segments
        self.targetChannels = targetChannels
        self.constraintCurves = constraintCurves
        self.blocks = blocks
        self.events = events
        self.syncEvents = syncEvents
        self.mdlaVersion = mdlaVersion
        self.sourceRange = sourceRange
        self.blendCurves = blendCurves
        self.scalarCurves = scalarCurves
        self.unknownSegments = unknownSegments
        self.morphTracks = morphTracks
    }
}

public struct WPEPuppetAnimationReference: Equatable, Sendable {
    public let parent: Int
    public let start: Int
    public let end: Int
    public let extra: Int

    public init(parent: Int, start: Int, end: Int, extra: Int) {
        self.parent = parent
        self.start = start
        self.end = end
        self.extra = extra
    }
}

public struct WPEPuppetAnimationSegments: Equatable, Sendable {
    public let keySegments: [Int]
    public let parents: [[Int?]]
    public let order: [[Int]]

    public init(keySegments: [Int], parents: [[Int?]], order: [[Int]]) {
        self.keySegments = keySegments
        self.parents = parents
        self.order = order
    }
}

public struct WPEPuppetAnimChannel: Equatable, Sendable {
    /// Channel index == skin-blend index; no explicit id in the file. Channels stay usable if `bones` is empty/malformed. Keyframe 0 is the bind pose.
    public let boneIndex: Int
    public let keyframes: [WPEPuppetAnimKey]
    /// MDLA track header. Native scalar consumers skip the track only when `flags & 3 == 1`.
    public let flags: UInt32

    public init(boneIndex: Int, keyframes: [WPEPuppetAnimKey], flags: UInt32 = 0) {
        self.boneIndex = boneIndex
        self.keyframes = keyframes
        self.flags = flags
    }
}

public struct WPEPuppetAnimKey: Equatable, Sendable {
    public let frame: Int
    /// Baked PARENT-LOCAL transform. Frame 0 is the bind local transform for the matching
    /// MDLS bone; world space is recovered by composing the parent channels' transforms.
    public let translation: SIMD3<Float>
    public let euler: SIMD3<Float>
    public let scale: SIMD3<Float>

    public init(frame: Int, translation: SIMD3<Float>, euler: SIMD3<Float>, scale: SIMD3<Float>) {
        self.frame = frame
        self.translation = translation
        self.euler = euler
        self.scale = scale
    }
}

private final class WPEMdlParseAuditRecorder {
    fileprivate struct OpenSection {
        let kind: WPEMdlParseAudit.SectionKind
        let label: String
        let start: Int
        var skips: [WPEMdlParseAudit.KnownSkip]
    }

    struct Checkpoint {
        fileprivate let sectionsCount: Int
        fileprivate let openSection: OpenSection?
    }

    private let dataCount: Int
    private var sections: [WPEMdlParseAudit.SectionRecord] = []
    private var openSection: OpenSection?

    init(dataCount: Int) {
        self.dataCount = dataCount
    }

    func beginSection(kind: WPEMdlParseAudit.SectionKind, label: String, start: Int) {
        openSection = OpenSection(kind: kind, label: label, start: start, skips: [])
    }

    func endSection(at end: Int) {
        guard let section = openSection else { return }
        sections.append(WPEMdlParseAudit.SectionRecord(
            kind: section.kind,
            label: section.label,
            range: section.start..<end,
            intentionallySkippedRanges: section.skips
        ))
        openSection = nil
    }

    func recordKnownSkip(label: String, range: Range<Int>) {
        // Mutate through the optional: binding it to a local would make `openSection` a second
        // strong reference, so every append would copy the whole array.
        guard !range.isEmpty, openSection != nil else { return }
        openSection?.skips.append(WPEMdlParseAudit.KnownSkip(label: label, range: range))
    }

    func checkpoint() -> Checkpoint {
        Checkpoint(sectionsCount: sections.count, openSection: openSection)
    }

    func rollback(to checkpoint: Checkpoint) {
        if sections.count > checkpoint.sectionsCount {
            sections.removeSubrange(checkpoint.sectionsCount..<sections.count)
        }
        openSection = checkpoint.openSection
    }

    func makeAudit() -> WPEMdlParseAudit {
        let sortedSections = sections.sorted {
            if $0.range.lowerBound != $1.range.lowerBound {
                return $0.range.lowerBound < $1.range.lowerBound
            }
            return $0.range.upperBound < $1.range.upperBound
        }
        var gaps: [WPEMdlParseAudit.Gap] = []
        var coveredEnd = 0
        for section in sortedSections {
            if section.range.lowerBound > coveredEnd {
                gaps.append(WPEMdlParseAudit.Gap(range: coveredEnd..<section.range.lowerBound))
            }
            coveredEnd = max(coveredEnd, section.range.upperBound)
        }
        let trailingLeftover = coveredEnd < dataCount ? coveredEnd..<dataCount : nil
        return WPEMdlParseAudit(
            sections: sortedSections,
            unexplainedGaps: gaps,
            trailingLeftover: trailingLeftover
        )
    }
}

public enum WPEMdlParser {
    /// Counts come from untrusted Workshop bytes. Caps sit far above corpus maxima so a crafted 0xFFFFFFFF `reserveCapacity` cannot OOM before truncation fails the read. Same idea as the MDLA 1024-animation cap.
    private static let maxMeshCount: UInt32 = 4_096

    /// `decodesVertices: false` leaves each mesh's `vertices` empty; its `vertexStream` still carries the bytes.
    public static func parse(data: Data, decodesVertices: Bool = true) throws -> WPEPuppetModel {
        try parse(data: data, decodesVertices: decodesVertices, auditRecorder: nil)
    }

    public static func parse(data: Data, audit: inout WPEMdlParseAudit?) throws -> WPEPuppetModel {
        audit = nil
        let auditRecorder = WPEMdlParseAuditRecorder(dataCount: data.count)
        let model = try parse(data: data, decodesVertices: true, auditRecorder: auditRecorder)
        audit = auditRecorder.makeAudit()
        return model
    }

    private static func parse(
        data: Data,
        decodesVertices: Bool,
        auditRecorder: WPEMdlParseAuditRecorder?
    ) throws -> WPEPuppetModel {
        var reader = WPEMdlBinaryReader(data: data)
        auditRecorder?.beginSection(kind: .mdlvHeader, label: "MDLV header", start: reader.currentOffset)
        // Header is version-branch-free: 9-byte NUL-terminated tag + u32 flags + u32 skin count + u32 mesh count. `count == 8` enforces the NUL in byte 9 — `MDLV00170` must not parse as version 170.
        let versionTag = try reader.readFixedString(byteCount: 9)
        guard versionTag.count == 8, versionTag.hasPrefix("MDLV"),
              let version = Int(versionTag.dropFirst(4)) else {
            throw WPEMdlParserError.invalidHeader
        }
        let features = WPEMdlvFeatures(version: version)
        warnIfUnsampled(tag: versionTag, version: version, sampled: WPEMdlvFeatures.sampled)

        let headerMeshFlags = try reader.readUInt32()
        let skinCount = try reader.readUInt32()
        let meshCount = try reader.readUInt32()
        auditRecorder?.endSection(at: reader.currentOffset)
        guard meshCount <= maxMeshCount else {
            throw WPEMdlParserError.implausibleCount(
                section: "MDLV meshCount", count: meshCount, limit: maxMeshCount
            )
        }
        guard skinCount <= maxMeshCount else {
            throw WPEMdlParserError.implausibleCount(
                section: "MDLV skinCount", count: skinCount, limit: maxMeshCount
            )
        }
        var meshes: [WPEPuppetMesh] = []
        meshes.reserveCapacity(Int(meshCount))

        for meshIndex in 0..<Int(meshCount) {
            meshes.append(try parseMesh(
                features: features,
                headerMeshFlags: headerMeshFlags,
                skinCount: skinCount,
                meshIndex: meshIndex,
                decodesVertices: decodesVertices,
                auditRecorder: auditRecorder,
                reader: &reader
            ))
        }
        let (modelFlags, meshGroups) = features.meshGroups
            ? try parseMeshGroups(meshes: meshes, auditRecorder: auditRecorder, reader: &reader)
            : (0, [])

        // Optional skeleton or animation metadata must not invalidate already parsed static mesh geometry.
        var metadataReader = reader
        let bones: [WPEPuppetBone]
        let ik: WPEPuppetIK
        let boneShapes: [WPEPuppetBoneShape]
        let skeletonAuditCheckpoint = auditRecorder?.checkpoint()
        do {
            (bones, ik, boneShapes) = try parseSkeletonIfPresent(reader: &metadataReader, mdlvVersion: version,
                                                     auditRecorder: auditRecorder)
        } catch {
            if case WPEMdlParserError.implausibleCount(section: "MDLS boneCount", _, _) = error {
                throw error
            }
            if let skeletonAuditCheckpoint {
                auditRecorder?.rollback(to: skeletonAuditCheckpoint)
            }
            Logger.warning(
                "WPE puppet MDL skeleton parse failed; rendering the static mesh without bones: \(error)",
                category: .wpeRender
            )
            bones = []
            ik = WPEPuppetIK()
            boneShapes = []
            metadataReader = reader
        }

        let attachments: [WPEPuppetAttachment]
        let attachmentAuditCheckpoint = auditRecorder?.checkpoint()
        do {
            var attachmentReader = metadataReader
            attachments = try parseAttachmentsIfPresent(reader: &attachmentReader, auditRecorder: auditRecorder)
            metadataReader = attachmentReader
        } catch {
            if let attachmentAuditCheckpoint {
                auditRecorder?.rollback(to: attachmentAuditCheckpoint)
            }
            Logger.warning(
                "WPE puppet MDL attachment parse failed; rendering without MDAT anchors: \(error)",
                category: .wpeRender
            )
            attachments = []
        }

        var animations: WPEMdlAnimationSection
        let animationAuditCheckpoint = auditRecorder?.checkpoint()
        do {
            animations = try parseAnimationsIfPresent(meshCount: meshes.count, bones: bones, ik: ik,
                                                      reader: &metadataReader, auditRecorder: auditRecorder)
        } catch {
            if let animationAuditCheckpoint {
                auditRecorder?.rollback(to: animationAuditCheckpoint)
            }
            Logger.warning(
                "WPE puppet MDL animation parse failed; rendering the static mesh without animations: \(error)",
                category: .wpeRender
            )
            animations = WPEMdlAnimationSection()
        }

        parseMorphSectionIfPresent(meshes: &meshes, boneCount: bones.count, reader: &metadataReader,
                                   auditRecorder: auditRecorder)
        let tracksNameMissingTargets = animations.animations.contains { animation in
            (animation.tail?.morphTracks ?? []).enumerated().contains { mesh, tracks in
                tracks.contains { $0.targetIndex >= meshes[mesh].morph?.targets.count ?? 0 }
            }
        }
        if tracksNameMissingTargets {
            Logger.warning("WPE puppet MDL morph track names a target its mesh does not have; dropping the animations",
                           category: .wpeRender)
            animations = WPEMdlAnimationSection()
        }
        guard animations.animations.contains(where: { $0.flags & 2 != 0 }) == (modelFlags & 1 != 0) else {
            throw WPEMdlParserError.invalidHeader
        }

        let resolvedBones: [WPEPuppetBone]
        let elementAuditCheckpoint = auditRecorder?.checkpoint()
        do {
            resolvedBones = try parseElementWorldBindsIfPresent(
                reader: &metadataReader,
                bones: bones,
                auditRecorder: auditRecorder
            )
        } catch {
            if let elementAuditCheckpoint {
                auditRecorder?.rollback(to: elementAuditCheckpoint)
            }
            Logger.warning(
                "WPE puppet MDLE parse failed; keeping MDLS bind data: \(error)",
                category: .wpeRender
            )
            resolvedBones = bones
        }

        return WPEPuppetModel(
            version: version,
            meshes: meshes,
            bones: resolvedBones,
            animations: animations.animations,
            attachments: attachments,
            modelFlags: modelFlags,
            meshGroups: meshGroups,
            stateMachines: animations.stateMachines,
            blendParameters: animations.blendParameters,
            blendAnimations: animations.blendAnimations,
            ik: ik,
            boneShapes: boneShapes
        )
    }

    private static func parseMeshGroups(
        meshes: [WPEPuppetMesh],
        auditRecorder: WPEMdlParseAuditRecorder?,
        reader: inout WPEMdlBinaryReader
    ) throws -> (UInt32, [WPEPuppetMeshGroup]) {
        let start = reader.currentOffset
        auditRecorder?.beginSection(kind: .mdlvHeader, label: "MDLV mesh groups", start: start)
        let modelFlags = try reader.readUInt32()
        let groupCount = try reader.readUInt32()
        guard Int(groupCount) <= reader.dataCount - reader.currentOffset else {
            throw WPEMdlParserError.invalidHeader
        }
        var groups: [WPEPuppetMeshGroup] = []
        for _ in 0 ..< groupCount {
            let selection = try reader.readUInt16()
            let setCount = try reader.readUInt32()
            guard setCount > 0, Int(setCount) <= reader.dataCount - reader.currentOffset,
                  selection == 0xFFFF || UInt32(selection) < setCount else {
                throw WPEMdlParserError.invalidHeader
            }
            var sets: [[Int]] = []
            for _ in 0 ..< setCount {
                let count = try reader.readUInt32()
                guard count > 0, Int(count) <= (reader.dataCount - reader.currentOffset) / 4 else {
                    throw WPEMdlParserError.invalidHeader
                }
                var set: [Int] = []
                for _ in 0 ..< count {
                    let mesh = try Int(reader.readUInt32())
                    guard mesh < meshes.count else { throw WPEMdlParserError.invalidHeader }
                    set.append(mesh)
                }
                sets.append(set)
            }
            groups.append(WPEPuppetMeshGroup(selection: selection, meshSets: sets))
        }
        let flaggedMeshes = meshes.filter { $0.flags & 0x10 != 0 }.count
        guard (modelFlags & 4 != 0) == (meshes.last.map { $0.flags & 0x10 != 0 } ?? false) else {
            throw WPEMdlParserError.invalidHeader
        }
        if modelFlags & 4 != 0 {
            let recordsStart = reader.currentOffset
            guard try reader.readUInt32() == UInt32(flaggedMeshes) else {
                throw WPEMdlParserError.invalidHeader
            }
            try reader.skip(byteCount: flaggedMeshes * 0x8C)
            auditRecorder?.recordKnownSkip(label: "MDLV model flag 0x4 records", range: recordsStart ..< reader.currentOffset)
        }
        if modelFlags & 8 != 0 {
            Logger.warning("WPE MDLV model flag 0x8 block has no known layout; locating MDLS by its tag",
                           category: .wpeRender)
        }
        auditRecorder?.endSection(at: reader.currentOffset)
        return (modelFlags, groups)
    }

    /// Morph targets per MDLV mesh. A record the reader cannot follow leaves every mesh without targets and
    /// consumes the declared extent, which the parse audit reports as `MDMP body`.
    private static func parseMorphSectionIfPresent(
        meshes: inout [WPEPuppetMesh],
        boneCount: Int,
        reader: inout WPEMdlBinaryReader,
        auditRecorder: WPEMdlParseAuditRecorder?
    ) {
        guard let offset = reader.findTag("MDMP", from: reader.currentOffset) else { return }
        let checkpoint = auditRecorder?.checkpoint()
        var probe = reader
        do {
            try probe.seek(to: offset)
            let tag = try probe.readFixedString(byteCount: 8)
            guard tag.hasPrefix("MDMP"), let version = Int(tag.suffix(4)), version > 0 else { return }
            warnIfUnsampled(tag: tag, version: version, sampled: 1 ... 1)
            auditRecorder?.beginSection(kind: .mdmp, label: tag, start: offset)
            try readIgnoredUInt8(reader: &probe, auditRecorder: auditRecorder, label: "MDMP section flag")
            let declaredEnd = try probe.readSectionEnd()
            var walked = probe
            do {
                let morphs = try readMorphRecords(meshes: meshes, boneCount: boneCount, sectionEnd: declaredEnd,
                                                  reader: &walked)
                guard walked.currentOffset == declaredEnd else { throw WPEMdlParserError.invalidHeader }
                for (index, morph) in morphs.enumerated() {
                    meshes[index].morph = morph
                }
                probe = walked
            } catch {
                Logger.warning(
                    "WPE puppet MDL morph records do not match the known layout: \(error)",
                    category: .wpeRender
                )
                let bodyStart = probe.currentOffset
                try probe.seek(to: declaredEnd)
                auditRecorder?.recordKnownSkip(label: "MDMP body", range: bodyStart ..< declaredEnd)
            }
            auditRecorder?.endSection(at: declaredEnd)
            reader = probe
        } catch {
            if let checkpoint {
                auditRecorder?.rollback(to: checkpoint)
            }
            Logger.warning(
                "WPE puppet MDL morph section framing is unreadable; skipping it",
                category: .wpeRender
            )
        }
    }

    /// 140261880.c:3134-3226, one record per MDLV mesh. A blob whose size disagrees with the vertex count is a
    /// native fast-fail (swi 0x29).
    private static func readMorphRecords(
        meshes: [WPEPuppetMesh],
        boneCount: Int,
        sectionEnd: Int,
        reader: inout WPEMdlBinaryReader
    ) throws -> [WPEPuppetMorph?] {
        var morphs: [WPEPuppetMorph?] = []
        for mesh in meshes {
            let targetCount = try reader.readUInt16()
            guard targetCount != 0 else {
                morphs.append(nil)
                continue
            }
            let scale = try reader.readFloat()
            var vertexCount = try Int(reader.readUInt32())
            var targets: [WPEPuppetMorph.Target] = []
            for _ in 0 ..< targetCount {
                _ = try reader.readUInt32()
                _ = try reader.readUInt32()
                let name = try reader.readCString(sectionEnd: sectionEnd)
                let positionBytes = try Int(reader.readUInt32())
                vertexCount = min(vertexCount, positionBytes / 6)
                guard positionBytes == vertexCount * 6 else { throw WPEMdlParserError.invalidHeader }
                try ensureSectionHolds(byteCount: positionBytes, sectionEnd: sectionEnd, reader: reader)
                let positions = try (0 ..< vertexCount * 3).map { _ in try Int16(bitPattern: reader.readUInt16()) }
                let normals = try mesh.flags & 0x400 != 0
                    ? readMorphBlob(count: vertexCount * 3, sectionEnd: sectionEnd, reader: &reader) : nil
                let alpha = try mesh.flags & 0x1000 != 0
                    ? readMorphBlob(count: vertexCount, sectionEnd: sectionEnd, reader: &reader) : nil
                var modifier: WPEPuppetMorph.Modifier?
                if mesh.flags & 0x2000 != 0 {
                    let bone = try reader.readUInt32()
                    let rule = try reader.readUInt32()
                    let start = try reader.readFloat()
                    let end = try reader.readFloat()
                    guard bone < boneCount else { throw WPEMdlParserError.invalidHeader }
                    modifier = WPEPuppetMorph.Modifier(bone: Int(bone), rule: rule, start: start, end: end)
                }
                targets.append(WPEPuppetMorph.Target(name: name, positions: positions, normals: normals, alpha: alpha,
                                                     modifier: modifier))
            }
            morphs.append(WPEPuppetMorph(scale: scale, vertexCount: vertexCount, targets: targets))
        }
        return morphs
    }

    /// A u32 byte count that must equal 2 × `count`, then `count` SNORM16 values.
    private static func readMorphBlob(count: Int, sectionEnd: Int, reader: inout WPEMdlBinaryReader) throws -> [Int16] {
        guard try Int(reader.readUInt32()) == count * 2 else { throw WPEMdlParserError.invalidHeader }
        try ensureSectionHolds(byteCount: count * 2, sectionEnd: sectionEnd, reader: reader)
        return try (0 ..< count).map { _ in try Int16(bitPattern: reader.readUInt16()) }
    }

    /// `map` over a declared count reserves the whole array up front, so the count must fit the section first.
    private static func ensureSectionHolds(byteCount: Int, sectionEnd: Int, reader: WPEMdlBinaryReader) throws {
        let available = sectionEnd - reader.currentOffset
        guard byteCount <= available else {
            throw WPEMdlParserError.truncated(offset: reader.currentOffset, requested: byteCount, available: available)
        }
    }

    /// An unsampled version still parses: the feature ladder extrapolates in both directions, and
    /// the parse audit reports whatever the extrapolation failed to explain.
    private static func warnIfUnsampled(tag: String, version: Int, sampled: ClosedRange<Int>) {
        guard !sampled.contains(version) else { return }
        Logger.warning(
            "WPE MDL section \(tag) is outside the sampled range \(sampled); parsing with the nearest tier",
            category: .wpeRender
        )
    }

    private static func readIgnoredUInt8(
        reader: inout WPEMdlBinaryReader,
        auditRecorder: WPEMdlParseAuditRecorder?,
        label: String
    ) throws {
        let start = reader.currentOffset
        _ = try reader.readUInt8()
        auditRecorder?.recordKnownSkip(label: label, range: start..<reader.currentOffset)
    }

    private static func readIgnoredUInt32(
        reader: inout WPEMdlBinaryReader,
        auditRecorder: WPEMdlParseAuditRecorder?,
        label: String
    ) throws {
        let start = reader.currentOffset
        _ = try reader.readUInt32()
        auditRecorder?.recordKnownSkip(label: label, range: start..<reader.currentOffset)
    }

    private static func skipKnownBytes(
        byteCount: Int,
        reader: inout WPEMdlBinaryReader,
        auditRecorder: WPEMdlParseAuditRecorder?,
        label: String
    ) throws {
        let start = reader.currentOffset
        try reader.skip(byteCount: byteCount)
        auditRecorder?.recordKnownSkip(label: label, range: start..<reader.currentOffset)
    }

    private static func parseMesh(
        features: WPEMdlvFeatures,
        headerMeshFlags: UInt32,
        skinCount: UInt32,
        meshIndex: Int,
        decodesVertices: Bool,
        auditRecorder: WPEMdlParseAuditRecorder?,
        reader: inout WPEMdlBinaryReader
    ) throws -> WPEPuppetMesh {
        auditRecorder?.beginSection(
            kind: .mdlvMesh,
            label: "MDLV mesh \(meshIndex)",
            start: reader.currentOffset
        )
        // Each mesh leads with `skinCount` material paths (every corpus file
        // authors exactly one); we render the first skin.
        var materialPath = ""
        for skinIndex in 0..<Int(skinCount) {
            let path = try reader.readCString()
            if skinIndex == 0 { materialPath = path }
        }
        let flagA = try reader.readUInt32()
        if flagA & WPEMdlMeshFlags.flagPayload != 0 {
            try readIgnoredUInt32(reader: &reader, auditRecorder: auditRecorder, label: "MDLV mesh flag payload")
        }
        let bounds: WPEPuppetMeshBounds?
        if features.meshBounds {
            bounds = WPEPuppetMeshBounds(
                minimum: SIMD3<Float>(
                    try reader.readFloat(),
                    try reader.readFloat(),
                    try reader.readFloat()
                ),
                maximum: SIMD3<Float>(
                    try reader.readFloat(),
                    try reader.readFloat(),
                    try reader.readFloat()
                )
            )
        } else {
            bounds = nil
        }
        let meshFlags = features.perMeshFlags ? try reader.readUInt32() : headerMeshFlags
        guard (flagA & 0x10 != 0) == (meshFlags & 0x2000000 != 0),
              flagA & 0x10 == 0 || features.meshGroups && flagA & WPEMdlMeshFlags.flagPayload == 0 else {
            throw WPEMdlParserError.invalidHeader
        }
        let vertexByteCount = try reader.readUInt32()
        let vertexLayout = WPEPuppetVertexLayout(format: meshFlags)
        let vertexStride = vertexLayout.stride
        guard vertexStride > 0, vertexByteCount % UInt32(vertexStride) == 0 else {
            throw WPEMdlParserError.invalidVertexBuffer(byteCount: vertexByteCount, stride: vertexStride)
        }
        // The declared buffer must fit in the remaining bytes — otherwise a crafted byte count
        // (up to 4 GiB) would size `reserveCapacity` long before the reads hit truncation.
        guard Int(vertexByteCount) <= reader.dataCount - reader.currentOffset else {
            throw WPEMdlParserError.invalidVertexBuffer(byteCount: vertexByteCount, stride: vertexStride)
        }
        let vertexCount = vertexByteCount / UInt32(vertexStride)
        var vertices: [WPEPuppetVertex] = []
        let vertexStart = reader.currentOffset
        let attributes = vertexLayout.attributes
        if decodesVertices {
            vertices.reserveCapacity(Int(vertexCount))
            try reader.withUnsafeBytes(byteCount: Int(vertexByteCount)) { bytes in
                for vertexIndex in 0 ..< Int(vertexCount) {
                    let vertexOffset = vertexIndex * vertexStride
                    vertices.append(parseVertex(
                        attributes: attributes,
                        auditRecorder: auditRecorder,
                        bytes: UnsafeRawBufferPointer(rebasing: bytes[vertexOffset ..< vertexOffset + vertexStride]),
                        fileOffset: vertexStart + vertexOffset
                    ))
                }
            }
        } else {
            try reader.skip(byteCount: Int(vertexByteCount))
        }
        let vertexStream = WPEPuppetVertexStream(data: reader.bytes(in: vertexStart ..< reader.currentOffset),
                                                 layout: vertexLayout)

        let indexByteCount = try reader.readUInt32()
        let indexElementWidth: WPEPuppetIndexElementWidth = features.wideIndices
            && vertexCount > UInt32(UInt16.max)
            ? .uint32
            : .uint16
        let indexStride = UInt32(indexElementWidth.rawValue)
        let triangleStride = 3 * indexStride
        guard indexByteCount % triangleStride == 0,
              Int(indexByteCount) <= reader.dataCount - reader.currentOffset else {
            throw WPEMdlParserError.invalidIndexBuffer(indexByteCount)
        }
        let indexCount = Int(indexByteCount / indexStride)
        let indices: [UInt32] = try reader.withUnsafeBytes(byteCount: Int(indexByteCount)) { bytes in
            switch indexElementWidth {
            case .uint16:
                (0 ..< indexCount).map {
                    UInt32(UInt16(littleEndian: bytes.loadUnaligned(fromByteOffset: $0 * 2, as: UInt16.self)))
                }
            case .uint32:
                (0 ..< indexCount).map {
                    UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: $0 * 4, as: UInt32.self))
                }
            }
        }
        // The buffer goes to the GPU as written and the puppet vertex shader indexes `vertices[vertexID]` with it, so an index past the table is an out-of-bounds GPU read, not a later parse error.
        guard indices.allSatisfy({ $0 < vertexCount }) else {
            throw WPEMdlParserError.invalidIndexBuffer(indexByteCount)
        }

        let partData = features.partTable
            ? try parseVersion21Parts(
                vertexCount: Int(vertexCount),
                auditRecorder: auditRecorder,
                reader: &reader
            )
            : (parts: [], companion: nil)
        let parts = partData.parts

        // MDLV22+ always stores a mask-count block after each mesh. It must advance the main
        // reader: otherwise a multi-mesh model starts its next mesh four bytes too early.
        let clipGroups = features.clipGroups
            ? parseClipGroups(partCount: parts.count, reader: &reader)
            : []

        let mesh = WPEPuppetMesh(
            materialPath: materialPath,
            vertices: vertices,
            indices: indices,
            indexElementWidth: indexElementWidth,
            parts: parts,
            bounds: bounds,
            clipGroups: clipGroups,
            vertexFormat: meshFlags,
            flags: flagA,
            vertexStream: vertexStream,
            companion: partData.companion
        )
        auditRecorder?.endSection(at: reader.currentOffset)
        return mesh
    }

    /// Best-effort parse of the MDLV22+ mask block. Parsing is transactional so older synthetic
    /// fixtures that omit an empty mask-count do not consume the following MDLS/MDLA tag.
    private static func parseClipGroups(
        partCount: Int,
        reader: inout WPEMdlBinaryReader
    ) -> [WPEPuppetClipGroup] {
        var r = reader
        guard let groupCount = try? r.readUInt32(),
              groupCount <= maxMeshCount else { return [] }
        var groups: [WPEPuppetClipGroup] = []
        groups.reserveCapacity(Int(groupCount))
        for _ in 0..<groupCount {
            // Two identity words (native entry +0x0) precede the mask name.
            guard (try? r.readUInt32()) != nil,
                  (try? r.readUInt32()) != nil,
                  let name = try? r.readCString(),
                  !name.isEmpty,
                  name.utf8.count <= 1_024,
                  let flags = try? r.readUInt32(),
                  let targetCount = try? r.readUInt32(),
                  targetCount <= UInt32(partCount),
                  targetCount <= UInt32((r.dataCount - r.currentOffset) / MemoryLayout<UInt32>.size) else {
                return []
            }
            var targets: [Int] = []
            targets.reserveCapacity(Int(targetCount))
            for _ in 0..<targetCount {
                guard let index = try? r.readUInt32(), index < UInt32(partCount) else { return [] }
                targets.append(Int(index))
            }
            guard let sourceCount = try? r.readUInt32(),
                  sourceCount <= UInt32(partCount),
                  sourceCount <= UInt32((r.dataCount - r.currentOffset) / MemoryLayout<UInt32>.size) else {
                return []
            }
            var sources: [Int] = []
            sources.reserveCapacity(Int(sourceCount))
            for _ in 0..<sourceCount {
                guard let index = try? r.readUInt32(), index < UInt32(partCount) else { return [] }
                sources.append(Int(index))
            }
            groups.append(WPEPuppetClipGroup(
                maskName: name,
                sourcePartIndices: sources,
                targetPartIndices: targets,
                flags: flags
            ))
        }
        reader = r
        return groups
    }

    private static func parseVertex(
        attributes: [WPEPuppetVertexAttribute],
        auditRecorder: WPEMdlParseAuditRecorder?,
        bytes: UnsafeRawBufferPointer,
        fileOffset: Int
    ) -> WPEPuppetVertex {
        func float(_ offset: Int) -> Float {
            Float(bitPattern: UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self)))
        }
        func int32(_ offset: Int) -> Int32 {
            Int32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: Int32.self))
        }
        func recordSkip(_ label: @autoclosure () -> String, _ range: Range<Int>) {
            auditRecorder?.recordKnownSkip(label: label(),
                                           range: fileOffset + range.lowerBound ..< fileOffset + range.upperBound)
        }
        var position = SIMD3<Float>(0, 0, 0)
        // Consumed by the 3D scene-model path only. `(0, 0, 1)` when unauthored:
        // generic2/generic4 normalize it, so a zero vector would produce NaN.
        var normal = SIMD3<Float>(0, 0, 1)
        var skinBlendIndices = SIMD4<Int32>(0, 0, 0, 0)
        var skinBlendWeights = SIMD4<Float>(0, 0, 0, 0)
        var uv = SIMD2<Float>(0, 0)
        var hasPosition = false
        var hasTexcoord0 = false
        for attribute in attributes {
            let (flag, size, at) = (attribute.flag, attribute.byteSize, attribute.byteOffset)
            switch flag {
            case WPEMdlMeshFlags.position where !hasPosition, WPEMdlMeshFlags.positionVec4 where !hasPosition:
                position = SIMD3<Float>(float(at), float(at + 4), float(at + 8))
                hasPosition = true
                if size > 12 {
                    recordSkip("MDLV vertex position w", at + 12 ..< at + size)
                }
            case WPEMdlMeshFlags.normal:
                normal = SIMD3<Float>(float(at), float(at + 4), float(at + 8))
                // An authored zero is the same NaN as unauthored; a NaN compares false against the threshold, so finiteness is checked on its own.
                let lengthSquared = simd_length_squared(normal)
                if !lengthSquared.isFinite || lengthSquared < 1e-12 {
                    normal = SIMD3<Float>(0, 0, 1)
                }
            case WPEMdlMeshFlags.skinBlendIndices:
                // BLENDINDICES is R32G32B32A32_UINT.
                skinBlendIndices = SIMD4<Int32>(int32(at), int32(at + 4), int32(at + 8), int32(at + 12))
            case WPEMdlMeshFlags.skinBlendWeights:
                skinBlendWeights = SIMD4<Float>(float(at), float(at + 4), float(at + 8), float(at + 12))
            case _ where WPEMdlMeshFlags.texcoord0.contains(flag) && !hasTexcoord0:
                uv = SIMD2<Float>(float(at), float(at + 4))
                hasTexcoord0 = true
                if size > 8 {
                    recordSkip("MDLV vertex texcoord0 zw", at + 8 ..< at + size)
                }
            default:
                recordSkip("MDLV vertex attribute 0x\(String(flag, radix: 16))", at ..< at + size)
            }
        }

        return WPEPuppetVertex(
            position: position,
            uv: uv,
            skinBlendIndices: skinBlendIndices,
            skinBlendWeights: skinBlendWeights,
            normal: normal
        )
    }

    private static func parseVersion21Parts(
        vertexCount: Int,
        auditRecorder: WPEMdlParseAuditRecorder?,
        reader: inout WPEMdlBinaryReader
    ) throws -> (parts: [WPEPuppetMeshPart], companion: WPEPuppetMeshCompanion?) {
        let uv2Marker = try reader.readUInt8()
        var companion: WPEPuppetMeshCompanion?
        if uv2Marker == 1 {
            let hasUV2Payload = try reader.readUInt8()
            if hasUV2Payload != 0 {
                let headerWord = try reader.readUInt16()
                let headerByte = try reader.readUInt8()
                let payloadSize = try reader.readUInt32()
                let expectedSize = UInt32(vertexCount * 12)
                let start = reader.currentOffset
                try skipKnownBytes(
                    byteCount: Int(max(payloadSize, expectedSize)),
                    reader: &reader,
                    auditRecorder: auditRecorder,
                    label: "MDLV uv2 payload"
                )
                companion = .init(hasPayload: hasUV2Payload, headerWord: headerWord, headerByte: headerByte,
                                  declaredByteCount: payloadSize, data: reader.bytes(in: start ..< reader.currentOffset))
            } else {
                companion = .init(hasPayload: hasUV2Payload, headerWord: nil, headerByte: nil,
                                  declaredByteCount: nil, data: Data())
            }
        } else if uv2Marker != 0 {
            throw WPEMdlParserError.unsupportedSectionMarker(uv2Marker)
        }

        let hasParts = try reader.readUInt8()
        guard hasParts != 0 else { return ([], companion) }

        let byteCount = try reader.readUInt32()
        guard byteCount % 16 == 0,
              Int(byteCount) <= reader.dataCount - reader.currentOffset else {
            throw WPEMdlParserError.invalidPartTable(byteCount)
        }
        let partCount = Int(byteCount / 16)
        var parts: [WPEPuppetMeshPart] = []
        parts.reserveCapacity(partCount)
        for _ in 0..<partCount {
            let id = try reader.readUInt32()
            try readIgnoredUInt32(reader: &reader, auditRecorder: auditRecorder, label: "MDLV part reserved")
            let start = try reader.readUInt32()
            let count = try reader.readUInt32()
            parts.append(WPEPuppetMeshPart(id: id, start: Int(start), count: Int(count)))
        }
        return (parts, companion)
    }

    private static func parseSkeletonIfPresent(
        reader: inout WPEMdlBinaryReader,
        mdlvVersion: Int,
        auditRecorder: WPEMdlParseAuditRecorder?
    ) throws -> (bones: [WPEPuppetBone], ik: WPEPuppetIK, shapes: [WPEPuppetBoneShape]) {
        guard let skeletonOffset = reader.findTag("MDLS", from: reader.currentOffset) else {
            return ([], WPEPuppetIK(), [])
        }
        try reader.seek(to: skeletonOffset)

        let skeletonTag = try reader.readFixedString(byteCount: 8)
        guard skeletonTag.hasPrefix("MDLS") else { return ([], WPEPuppetIK(), []) }
        let skeletonVersion = Int(skeletonTag.suffix(4)) ?? 0
        let features = WPEMdlsFeatures(version: skeletonVersion)
        warnIfUnsampled(tag: skeletonTag, version: skeletonVersion, sampled: WPEMdlsFeatures.sampled)
        auditRecorder?.beginSection(kind: .mdls, label: skeletonTag, start: skeletonOffset)
        try readIgnoredUInt8(reader: &reader, auditRecorder: auditRecorder, label: "MDLS section flag")
        let skeletonSectionEnd = try reader.readSectionEnd()
        reader.end = skeletonSectionEnd
        defer { reader.end = reader.dataCount }
        let boneCount = try reader.readUInt32()

        guard boneCount <= 0x80 else {
            throw WPEMdlParserError.implausibleCount(section: "MDLS boneCount", count: boneCount, limit: 0x80)
        }
        var bones: [WPEPuppetBone] = []
        bones.reserveCapacity(Int(boneCount))
        for index in 0..<boneCount {
            let name = try reader.readCString(sectionEnd: skeletonSectionEnd)
            let simulationType = try reader.readInt32()
            let fileParent = try reader.readUInt32()
            let parent: Int?
            if fileParent == UInt32.max {
                parent = nil
            } else {
                guard fileParent < index else {
                    throw WPEMdlParserError.implausibleCount(section: "MDLS bone parent", count: fileParent, limit: index)
                }
                parent = Int(fileParent)
            }
            let matrixByteCount = try Int(reader.readUInt32())
            var matrixBytes = [UInt8](repeating: 0, count: 16 * MemoryLayout<Float>.size)
            try reader.withUnsafeBytes(byteCount: matrixByteCount) { blob in
                matrixBytes.replaceSubrange(0 ..< min(blob.count, matrixBytes.count), with: blob.prefix(matrixBytes.count))
            }
            let matrix = (0 ..< 16).map { element in
                Float(bitPattern: (0 ..< 4).reduce(0) { $0 | UInt32(matrixBytes[element * 4 + $1]) << ($1 * 8) })
            }
            let simulationJSON = try reader.readCString(sectionEnd: skeletonSectionEnd)

            bones.append(WPEPuppetBone(
                index: Int(index),
                parentIndex: parent,
                rawMatrix: matrix,
                name: name,
                simulationType: simulationType,
                simulationJSON: simulationJSON,
                physics: WPEPuppetBonePhysics(json: simulationJSON, mdlvVersion: mdlvVersion)
            ))
        }
        var ik = WPEPuppetIK()
        if skeletonVersion >= 2 {
            func index(_ section: String, below limit: Int) throws -> Int {
                let value = try reader.readUInt32()
                guard value < limit else {
                    throw WPEMdlParserError.implausibleCount(section: section, count: value, limit: UInt32(limit))
                }
                return Int(value)
            }
            func matrix() throws -> simd_float4x4 {
                var floats: [Float] = []
                for _ in 0 ..< 16 {
                    try floats.append(reader.readFloat())
                }
                return Self.matrix(fromColumnMajorFloats: floats) ?? matrix_identity_float4x4
            }
            for _ in try 0 ..< Int(reader.readUInt16()) {
                let name = try reader.readCString(sectionEnd: skeletonSectionEnd)
                let bone = try index("MDLS IK target bone", below: bones.count)
                let kind = try reader.readUInt32()
                try ik.targets.append(WPEPuppetIK.Target(name: name, boneIndex: bone, kind: kind, matrix: matrix()))
            }
            let hasWorldBinds = try reader.readUInt8() != 0
            if hasWorldBinds {
                var worldBinds = [[Float]]()
                worldBinds.reserveCapacity(bones.count)
                for _ in bones.indices {
                    var matrix = [Float]()
                    matrix.reserveCapacity(16)
                    for _ in 0..<16 {
                        matrix.append(try reader.readFloat())
                    }
                    worldBinds.append(matrix)
                }
                bones = zip(bones, worldBinds).map { bone, worldBind in
                    WPEPuppetBone(
                        index: bone.index,
                        parentIndex: bone.parentIndex,
                        rawMatrix: bone.rawMatrix,
                        worldBindMatrix: worldBind,
                        restMatrix: worldBind,
                        name: bone.name,
                        simulationType: bone.simulationType,
                        simulationJSON: bone.simulationJSON,
                        physics: bone.physics
                    )
                }
                for target in ik.targets.indices {
                    ik.targets[target].restMatrix = try matrix()
                }
            }
            var constrainedTargets = Set<Int>()
            let constraintCount = try Int(reader.readUInt32())
            for _ in 0 ..< constraintCount {
                let bone = try index("MDLS constraint bone", below: bones.count)
                let weightIndex = try index("MDLS constraint slot", below: constraintCount)
                let source = try index("MDLS constraint source bone", below: bones.count)
                let flags = skeletonVersion > 3 ? try reader.readUInt32() : 0
                var parameter: UInt32 = 0
                var value: Float = 0
                if flags & 2 != 0 {
                    parameter = try reader.readUInt32()
                    value = try max(reader.readFloat(), .ulpOfOne)
                }
                ik.constraints.append(WPEPuppetIK.Constraint(boneIndex: bone, weightIndex: weightIndex, sourceBone: source,
                                                             flags: flags, parameter: parameter, value: value))
                if bones[bone].simulationType & 2 != 0,
                   let target = ik.targets.firstIndex(where: { $0.boneIndex == bone && $0.kind == 0 }) {
                    constrainedTargets.insert(target)
                }
            }
            let lengthCount = try Int(reader.readUInt16())
            for _ in 0 ..< lengthCount {
                try ik.lengths.append(reader.readFloat())
            }
            for _ in 0 ..< lengthCount {
                var directions: [Int: SIMD3<Float>] = [:]
                for _ in try 0 ..< Int(reader.readUInt16()) {
                    let key = try Int(reader.readUInt32())
                    directions[key] = try SIMD3(reader.readFloat(), reader.readFloat(), reader.readFloat())
                }
                ik.restDirections.append(directions)
            }
            let jointLimit = min(bones.count, lengthCount)
            for _ in try 0 ..< Int(reader.readUInt16()) {
                let chainBone = try index("MDLS IK chain bone", below: bones.count)
                var targets: [Int] = []
                for _ in try 0 ..< Int(reader.readUInt32()) {
                    let target = try index("MDLS IK chain target", below: ik.targets.count)
                    if constrainedTargets.contains(target) {
                        targets.append(target)
                    }
                }
                var segments: [WPEPuppetIK.Segment] = []
                for _ in try 0 ..< Int(reader.readUInt16()) {
                    let segmentBone = try index("MDLS IK segment bone", below: jointLimit)
                    var links: [WPEPuppetIK.Link] = []
                    for _ in try 0 ..< Int(reader.readUInt16()) {
                        let linkBone = try index("MDLS IK link bone", below: bones.count)
                        let flags = try reader.readUInt32()
                        let reach = try reader.readFloat()
                        let minimum = try reader.readFloat()
                        let jointCount = try reader.readUInt16()
                        guard jointCount >= 2 else {
                            throw WPEMdlParserError.implausibleCount(section: "MDLS IK link joints",
                                                                     count: UInt32(jointCount), limit: 2)
                        }
                        var joints: [Int] = []
                        for _ in 0 ..< jointCount {
                            try joints.append(index("MDLS IK link joint", below: jointLimit))
                        }
                        links.append(WPEPuppetIK.Link(boneIndex: linkBone, flags: flags, reach: reach,
                                                      minimum: minimum, bones: joints))
                    }
                    segments.append(WPEPuppetIK.Segment(boneIndex: segmentBone, links: links))
                }
                ik.chains.append(WPEPuppetIK.Chain(boneIndex: chainBone, targets: targets, segments: segments))
            }
        }
        var shapes: [WPEPuppetBoneShape] = []
        if features.boneShapes, try reader.readUInt8() != 0 {
            for _ in bones.indices {
                let size = try SIMD3(reader.readFloat(), reader.readFloat(), reader.readFloat())
                var floats: [Float] = []
                for _ in 0 ..< 16 {
                    try floats.append(reader.readFloat())
                }
                shapes.append(WPEPuppetBoneShape(size: size,
                                                 matrix: Self.matrix(fromColumnMajorFloats: floats) ?? matrix_identity_float4x4))
            }
        }
        let tableStart = reader.currentOffset
        for _ in 0 ..< features.boneIndexArrays where try reader.readUInt8() != 0 {
            try reader.skip(byteCount: bones.count * MemoryLayout<UInt32>.size)
        }
        auditRecorder?.recordKnownSkip(label: "MDLS bone table", range: tableStart ..< reader.currentOffset)
        let remainderStart = reader.currentOffset
        try reader.seek(to: skeletonSectionEnd)
        auditRecorder?.recordKnownSkip(label: "MDLS section padding", range: remainderStart ..< reader.currentOffset)
        auditRecorder?.endSection(at: reader.currentOffset)
        return (bones, ik, shapes)
    }

    private static func parseElementWorldBindsIfPresent(
        reader: inout WPEMdlBinaryReader,
        bones: [WPEPuppetBone],
        auditRecorder: WPEMdlParseAuditRecorder?
    ) throws -> [WPEPuppetBone] {
        guard let elementOffset = reader.findTag("MDLE", from: reader.currentOffset) else {
            return bones
        }
        try reader.seek(to: elementOffset)
        let tag = try reader.readFixedString(byteCount: 8)
        guard tag.hasPrefix("MDLE") else { return bones }
        auditRecorder?.beginSection(kind: .mdle, label: tag, start: elementOffset)
        try readIgnoredUInt8(
            reader: &reader,
            auditRecorder: auditRecorder,
            label: "MDLE tag terminator"
        )
        let sectionEnd = try reader.readSectionEnd()
        let payloadByteCount = try reader.readUInt32()
        let expectedByteCount = UInt64(bones.count) * UInt64(16 * MemoryLayout<Float>.size)
        guard expectedByteCount <= UInt64(UInt32.max),
              payloadByteCount == UInt32(expectedByteCount) else {
            throw WPEMdlParserError.invalidElementMatrixPayload(
                actual: payloadByteCount,
                expected: UInt32(clamping: expectedByteCount)
            )
        }

        var matrices = [[Float]]()
        matrices.reserveCapacity(bones.count)
        for _ in bones.indices {
            var matrix = [Float]()
            matrix.reserveCapacity(16)
            for _ in 0..<16 { matrix.append(try reader.readFloat()) }
            matrices.append(matrix)
        }
        if reader.currentOffset < sectionEnd {
            let paddingStart = reader.currentOffset
            try reader.seek(to: sectionEnd)
            auditRecorder?.recordKnownSkip(
                label: "MDLE section padding",
                range: paddingStart..<reader.currentOffset
            )
        }
        auditRecorder?.endSection(at: reader.currentOffset)

        return zip(bones, matrices).map { bone, worldBind in
            WPEPuppetBone(
                index: bone.index,
                parentIndex: bone.parentIndex,
                rawMatrix: bone.rawMatrix,
                worldBindMatrix: worldBind,
                restMatrix: bone.restMatrix,
                name: bone.name,
                simulationType: bone.simulationType,
                simulationJSON: bone.simulationJSON,
                physics: bone.physics
            )
        }
    }

    public static func matrix(fromColumnMajorFloats values: [Float]) -> simd_float4x4? {
        guard values.count >= 16 else { return nil }
        return simd_float4x4(
            SIMD4<Float>(values[0], values[1], values[2], values[3]),
            SIMD4<Float>(values[4], values[5], values[6], values[7]),
            SIMD4<Float>(values[8], values[9], values[10], values[11]),
            SIMD4<Float>(values[12], values[13], values[14], values[15])
        )
    }

    private static func parseAttachmentsIfPresent(
        reader: inout WPEMdlBinaryReader,
        auditRecorder: WPEMdlParseAuditRecorder?
    ) throws -> [WPEPuppetAttachment] {
        guard let attachmentOffset = reader.findTag("MDAT", from: reader.currentOffset) else {
            return []
        }
        // MDAT precedes MDLA in the section order; if the next MDAT lies past MDLA it is a false
        // positive inside the animation payload, so there is no real attachment section to read.
        if let animationOffset = reader.findTag("MDLA", from: reader.currentOffset),
           animationOffset < attachmentOffset {
            return []
        }
        try reader.seek(to: attachmentOffset)
        let tag = try reader.readFixedString(byteCount: 8)
        guard tag.hasPrefix("MDAT"), let version = Int(tag.suffix(4)), version > 0 else { return [] }
        warnIfUnsampled(tag: tag, version: version, sampled: 1 ... 1)
        auditRecorder?.beginSection(kind: .mdat, label: tag, start: attachmentOffset)
        try readIgnoredUInt8(reader: &reader, auditRecorder: auditRecorder, label: "MDAT section flag")
        let sectionEnd = try reader.readSectionEnd()
        reader.end = sectionEnd
        defer { reader.end = reader.dataCount }
        let anchorCount = try reader.readUInt16()

        var attachments: [WPEPuppetAttachment] = []
        attachments.reserveCapacity(Int(anchorCount))
        for _ in 0..<anchorCount {
            // Keep every read inside the declared section; a false-positive `MDAT` tag would otherwise
            // read garbage anchors from neighbouring data. On overrun, bail to the no-attachment path.
            guard reader.currentOffset + 2 <= sectionEnd else {
                throw WPEMdlParserError.invalidAttachmentHeader(offset: attachmentOffset)
            }
            let boneIndex = Int(try reader.readUInt16())
            let name = try reader.readCString(sectionEnd: sectionEnd)
            guard reader.currentOffset + 16 * MemoryLayout<Float>.size <= sectionEnd else {
                throw WPEMdlParserError.invalidAttachmentHeader(offset: attachmentOffset)
            }
            var matrix: [Float] = []
            matrix.reserveCapacity(16)
            for _ in 0..<16 { matrix.append(try reader.readFloat()) }
            attachments.append(WPEPuppetAttachment(name: name, boneIndex: boneIndex, bindMatrix: matrix))
        }
        let paddingStart = reader.currentOffset
        try reader.seek(to: sectionEnd)
        auditRecorder?.recordKnownSkip(label: "MDAT section padding", range: paddingStart ..< reader.currentOffset)
        auditRecorder?.endSection(at: reader.currentOffset)
        return attachments
    }

    /// One keyframe = 9 little-endian f32: [Tx,Ty,Tz, Rx,Ry,Rz, Sx,Sy,Sz].
    private static let animationKeyByteCount = 9 * MemoryLayout<Float>.size

    private static func parseAnimationCurveBlock(
        boneCount: Int,
        keyframeCount: Int,
        reader: inout WPEMdlBinaryReader
    ) throws -> WPEPuppetAnimationCurveBlock {
        let blockStart = reader.currentOffset
        let marker = try reader.readUInt8()
        guard marker == 0 || marker == 1 else {
            throw WPEMdlParserError.invalidAnimationTail(offset: blockStart)
        }
        var curves: [WPEPuppetAnimationCurve] = []
        if marker == 1 {
            for _ in 0..<boneCount {
                try curves.append(readFloatTrack(keyframeCount: keyframeCount, reader: &reader))
            }
        }
        return WPEPuppetAnimationCurveBlock(
            sourceRange: blockStart..<reader.currentOffset,
            hasCurves: marker == 1,
            curves: curves
        )
    }

    private static func readFloatTrack(keyframeCount: Int, reader: inout WPEMdlBinaryReader) throws
        -> WPEPuppetAnimationCurve {
        let start = reader.currentOffset
        let flags = try reader.readUInt32()
        let byteCount = try reader.readTrackByteCount(stride: MemoryLayout<Float>.size, keyframeCount: keyframeCount)
        let values = try (0 ..< keyframeCount).map { _ in try reader.readFloat() }
        try reader.skip(byteCount: byteCount - keyframeCount * MemoryLayout<Float>.size)
        return WPEPuppetAnimationCurve(reserved: flags, values: values, sourceRange: start ..< reader.currentOffset)
    }

    private static func readKeyTrack(keyframeCount: Int, reader: inout WPEMdlBinaryReader) throws
        -> (flags: UInt32, keyframes: [WPEPuppetAnimKey]) {
        let flags = try reader.readUInt32()
        let byteCount = try reader.readTrackByteCount(stride: animationKeyByteCount, keyframeCount: keyframeCount)
        let keyframes = try readAnimationKeys(count: keyframeCount, reader: &reader)
        try reader.skip(byteCount: byteCount - keyframeCount * animationKeyByteCount)
        return (flags, keyframes)
    }

    private static func readAnimationKeys(count: Int, reader: inout WPEMdlBinaryReader) throws -> [WPEPuppetAnimKey] {
        try (0 ..< count).map { frame in
            try WPEPuppetAnimKey(frame: frame,
                                 translation: SIMD3(reader.readFloat(), reader.readFloat(), reader.readFloat()),
                                 euler: SIMD3(reader.readFloat(), reader.readFloat(), reader.readFloat()),
                                 scale: SIMD3(reader.readFloat(), reader.readFloat(), reader.readFloat()))
        }
    }

    private static func animationRawSegment(
        range: Range<Int>,
        reader: WPEMdlBinaryReader
    ) throws -> WPEPuppetAnimationRawSegment? {
        guard !range.isEmpty else { return nil }
        return WPEPuppetAnimationRawSegment(sourceRange: range, bytes: try reader.data(in: range))
    }

    private static func parseAnimationTail(
        mdlaVersion: Int,
        flags: UInt32,
        frameCount: Int,
        channelCount: Int,
        skeletonBoneCount: Int,
        meshCount: Int,
        ik: WPEPuppetIK,
        earlier: [WPEPuppetAnimation],
        sectionEnd: Int,
        reader: inout WPEMdlBinaryReader
    ) throws -> WPEPuppetAnimationTail {
        let features = WPEMdlaFeatures(version: mdlaVersion)
        let keyframeCount = frameCount + (flags & 0xC == 0 ? 1 : 0)
        let tailStart = reader.currentOffset
        var targetChannels: [WPEPuppetAnimChannel] = []
        var constraintCurves: [WPEPuppetAnimationCurve] = []
        if mdlaVersion >= 2 {
            for target in ik.targets.indices {
                let track = try readKeyTrack(keyframeCount: keyframeCount, reader: &reader)
                targetChannels.append(WPEPuppetAnimChannel(boneIndex: target, keyframes: track.keyframes,
                                                           flags: track.flags))
            }
            for _ in ik.constraints {
                try constraintCurves.append(readFloatTrack(keyframeCount: keyframeCount, reader: &reader))
            }
        }
        if features.transBlock {
            let scalarTrackCount = try reader.readUInt32()
            guard scalarTrackCount <= 16 else {
                throw WPEMdlParserError.invalidAnimationTail(offset: reader.currentOffset - MemoryLayout<UInt32>.size)
            }
            for _ in 0 ..< scalarTrackCount {
                _ = try readFloatTrack(keyframeCount: keyframeCount, reader: &reader)
            }
        }

        let prefixEnd = reader.currentOffset
        let blendCurves: WPEPuppetAnimationCurveBlock? = features.transBlock
            ? try parseAnimationCurveBlock(boneCount: channelCount, keyframeCount: keyframeCount, reader: &reader)
            : nil
        let afterBlend = reader.currentOffset

        // 140261880.c:2505-2668: per MDLV mesh, flags; bit 0 adds a float and the morph-target weight tracks.
        var morphTracks: [[WPEPuppetMorphTrack]] = []
        if features.v4Events {
            let hasMorphTracks = try reader.readUInt8()
            guard hasMorphTracks == 0 || hasMorphTracks == 1 else {
                throw WPEMdlParserError.invalidAnimationTail(offset: reader.currentOffset - 1)
            }
            if hasMorphTracks == 1 {
                for _ in 0 ..< meshCount {
                    var tracks: [WPEPuppetMorphTrack] = []
                    if try reader.readUInt32() & 1 != 0 {
                        _ = try reader.readFloat()
                        let trackCount = try reader.readUInt16()
                        for _ in 0 ..< trackCount {
                            let targetIndex = try Int(reader.readUInt16())
                            let byteCount = try reader.readTrackByteCount(stride: MemoryLayout<Float>.size,
                                                                          keyframeCount: keyframeCount)
                            let values = try (0 ..< keyframeCount).map { _ in try reader.readFloat() }
                            try reader.skip(byteCount: byteCount - keyframeCount * MemoryLayout<Float>.size)
                            tracks.append(WPEPuppetMorphTrack(targetIndex: targetIndex, values: values))
                        }
                    }
                    morphTracks.append(tracks)
                }
            }
        }

        if features.boundingBox {
            for _ in 0 ..< 6 {
                _ = try reader.readFloat()
            }
        }
        let beforeScalar = reader.currentOffset
        let scalarCurves: WPEPuppetAnimationCurveBlock? = features.scalarCurves
            ? try parseAnimationCurveBlock(boneCount: channelCount, keyframeCount: keyframeCount, reader: &reader)
            : nil
        let afterScalar = reader.currentOffset

        var motionBone: Int?
        var reference: WPEPuppetAnimationReference?
        if flags & 1 == 0 {
            if flags & 0x1F800 != 0 {
                motionBone = try Int(reader.readUInt32())
            }
        } else {
            let descriptorStart = reader.currentOffset
            let parent = try Int(reader.readUInt16())
            let start = try Int(reader.readUInt32())
            let end = try Int(reader.readUInt32())
            let extra = try Int(reader.readUInt32())
            let bone = try reader.readUInt32()
            motionBone = bone == UInt32.max ? nil : Int(bone)
            guard parent < earlier.count, motionBone.map({ $0 < skeletonBoneCount }) ?? true else {
                throw WPEMdlParserError.invalidAnimationTail(offset: descriptorStart)
            }
            if flags & 0x401 == 1 {
                let source = earlier[parent]
                guard source.flags & 0x401 != 1, start <= end, frameCount == end - start, end <= source.frameCount,
                      start + extra <= end, source.channels.count == skeletonBoneCount else {
                    throw WPEMdlParserError.invalidAnimationTail(offset: descriptorStart)
                }
            }
            reference = WPEPuppetAnimationReference(parent: parent, start: start, end: end, extra: extra)
        }
        if flags & 0x1F800 != 0, !(motionBone.map { $0 < skeletonBoneCount } ?? false) {
            throw WPEMdlParserError.invalidAnimationTail(offset: afterScalar)
        }

        let eventCount = try reader.readUInt32()
        guard eventCount <= 65_536 else {
            throw WPEMdlParserError.invalidAnimationTail(offset: reader.currentOffset - 4)
        }
        var events: [WPEPuppetAnimationEvent] = []
        var syncEvents: [WPEPuppetAnimationEvent] = []
        for _ in 0..<eventCount {
            let time = try Float(bitPattern: reader.readUInt32())
            let text = try reader.readCString(sectionEnd: sectionEnd)
            guard let object = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any],
                  let type = object["type"] as? NSNumber, CFGetTypeID(type) != CFBooleanGetTypeID(),
                  type.intValue == 1 else {
                events.append(WPEPuppetAnimationEvent(time: time, payload: text))
                continue
            }
            if let name = object["name"] as? String, !name.isEmpty, time.isFinite {
                syncEvents.append(WPEPuppetAnimationEvent(time: time, payload: name))
            }
        }
        var blocks: [WPEPuppetAnimationBlock] = []
        var segments: WPEPuppetAnimationSegments?
        if features.stateMachines {
            let blockCount = try reader.readUInt32()
            guard Int(blockCount) <= (sectionEnd - reader.currentOffset) / 12 else {
                throw WPEMdlParserError.invalidAnimationTail(offset: reader.currentOffset - 4)
            }
            for _ in 0 ..< blockCount {
                let blockStart = reader.currentOffset
                let type = try reader.readUInt32()
                let argument = try reader.readUInt32()
                let byteCount = try Int(reader.readUInt32())
                guard byteCount <= sectionEnd - reader.currentOffset, (1 ... 3).contains(type),
                      !blocks.contains(where: { $0.type == type }),
                      type != 2 || (argument == 1 && byteCount % 2 == 0) else {
                    throw WPEMdlParserError.invalidAnimationTail(offset: blockStart)
                }
                let start = reader.currentOffset
                let table = type == 2 ? try (0 ..< byteCount / 2).map { _ in try Int(reader.readUInt16()) } : []
                try reader.seek(to: start + byteCount)
                blocks.append(WPEPuppetAnimationBlock(type: type, argument: argument,
                                                      data: reader.bytes(in: start ..< reader.currentOffset)))
                guard type == 2 else { continue }
                let boneCount = skeletonBoneCount
                let segmentCount = table.first ?? 0
                guard boneCount > 0, segmentCount > 0, table.count == 1 + keyframeCount + 2 * segmentCount * boneCount,
                      table[1 ... keyframeCount].allSatisfy({ $0 < segmentCount }) else {
                    throw WPEMdlParserError.invalidAnimationTail(offset: blockStart)
                }
                var parents: [[Int?]] = []
                var order: [[Int]] = []
                for segment in 0 ..< segmentCount {
                    let base = 1 + keyframeCount + segment * 2 * boneCount
                    let segmentParents = table[base ..< base + boneCount].map { $0 == 0xFFFF ? nil : $0 }
                    let segmentOrder = Array(table[base + boneCount ..< base + 2 * boneCount])
                    var visited = [Bool](repeating: false, count: boneCount)
                    for bone in segmentOrder {
                        guard bone < boneCount, !visited[bone],
                              segmentParents[bone].map({ $0 < boneCount && visited[$0] }) ?? true else {
                            throw WPEMdlParserError.invalidAnimationTail(offset: blockStart)
                        }
                        visited[bone] = true
                    }
                    parents.append(segmentParents)
                    order.append(segmentOrder)
                }
                segments = WPEPuppetAnimationSegments(keySegments: Array(table[1 ... keyframeCount]), parents: parents,
                                                      order: order)
            }
        }

        var unknownSegments: [WPEPuppetAnimationRawSegment] = []
        if let prefix = try animationRawSegment(range: tailStart..<prefixEnd, reader: reader) {
            unknownSegments.append(prefix)
        }
        if let middle = try animationRawSegment(range: afterBlend..<beforeScalar, reader: reader) {
            unknownSegments.append(middle)
        }
        if let suffix = try animationRawSegment(range: afterScalar..<reader.currentOffset, reader: reader) {
            unknownSegments.append(suffix)
        }
        return WPEPuppetAnimationTail(
            mdlaVersion: mdlaVersion,
            sourceRange: tailStart..<reader.currentOffset,
            blendCurves: blendCurves,
            scalarCurves: scalarCurves,
            unknownSegments: unknownSegments,
            morphTracks: morphTracks,
            blocks: blocks,
            events: events,
            syncEvents: syncEvents,
            targetChannels: targetChannels,
            constraintCurves: constraintCurves,
            motionBone: motionBone,
            reference: reference,
            segments: segments
        )
    }

    /// Parses corpus-validated MDLA0005/0006 channel-major skeletal animation records.
    /// Each channel contains `frameCount + 1` nine-float keyframes and maps to MDLS bone order.
    private static func parseAnimationsIfPresent(
        meshCount: Int,
        bones: [WPEPuppetBone],
        ik: WPEPuppetIK,
        reader: inout WPEMdlBinaryReader,
        auditRecorder: WPEMdlParseAuditRecorder?
    ) throws -> WPEMdlAnimationSection {
        guard let animationOffset = reader.findTag("MDLA", from: reader.currentOffset) else {
            return WPEMdlAnimationSection()
        }
        try reader.seek(to: animationOffset)

        let animationTag = try reader.readFixedString(byteCount: 8)
        guard animationTag.hasPrefix("MDLA"),
              let mdlaVersion = Int(animationTag.suffix(4)), mdlaVersion > 0 else { return WPEMdlAnimationSection() }
        let features = WPEMdlaFeatures(version: mdlaVersion)
        warnIfUnsampled(tag: animationTag, version: mdlaVersion, sampled: WPEMdlaFeatures.sampled)
        auditRecorder?.beginSection(kind: .mdla, label: animationTag, start: animationOffset)
        try readIgnoredUInt8(reader: &reader, auditRecorder: auditRecorder, label: "MDLA section flag")
        let sectionEnd = try reader.readSectionEnd()
        var body = reader
        body.end = sectionEnd
        try reader.seek(to: sectionEnd)
        let animationCount = try body.readUInt32()
        guard animationCount <= 1024 else {
            throw WPEMdlParserError.invalidAnimationHeader(offset: animationOffset)
        }

        var animations: [WPEPuppetAnimation] = []
        animations.reserveCapacity(Int(animationCount))
        for _ in 0 ..< animationCount {
            let animationStart = body.currentOffset
            let id = try UInt64(body.readUInt32()) | UInt64(body.readUInt32()) << 32
            let name = try body.readCString(sectionEnd: sectionEnd)
            let mode = try body.readCString(sectionEnd: sectionEnd)
            let fps = try body.readFloat()
            let frameCount = try Int(body.readUInt32())
            var flags = try body.readUInt32()
            if !features.stateMachines {
                flags &= ~0xC
            }
            let channelCount = try Int(body.readUInt32())
            let keyframeCount = frameCount + (flags & 0xC == 0 ? 1 : 0)
            guard flags & 0x14000 == 0, flags & 0xC != 0xC, fps.isFinite, frameCount <= Int(Int32.max),
                  keyframeCount > 0, channelCount == (flags & 0x401 == 1 ? 0 : bones.count) else {
                throw WPEMdlParserError.invalidAnimationHeader(offset: animationStart)
            }

            var channels: [WPEPuppetAnimChannel] = []
            for channelIndex in 0 ..< channelCount {
                var track = try readKeyTrack(keyframeCount: keyframeCount, reader: &body)
                if channelIndex < bones.count, bones[channelIndex].simulationType & 2 != 0,
                   !ik.chains.contains(where: { $0.boneIndex == channelIndex }) {
                    track.flags |= track.flags & 1 == 0 ? 3 : 1
                }
                channels.append(WPEPuppetAnimChannel(boneIndex: channelIndex, keyframes: track.keyframes,
                                                     flags: track.flags))
            }

            let tail = try parseAnimationTail(
                mdlaVersion: mdlaVersion,
                flags: flags,
                frameCount: frameCount,
                channelCount: channelCount,
                skeletonBoneCount: bones.count,
                meshCount: meshCount,
                ik: ik,
                earlier: animations,
                sectionEnd: sectionEnd,
                reader: &body
            )
            animations.append(WPEPuppetAnimation(
                id: Int(truncatingIfNeeded: id),
                name: name,
                mode: mode,
                fps: fps,
                frameCount: frameCount,
                channels: channels,
                sourceRange: animationStart ..< body.currentOffset,
                tail: tail,
                flags: flags & ~2 | (tail.segments == nil ? 0 : 2)
                    | ((channels + tail.targetChannels).contains { $0.flags & 1 != 0 } ? 0x8000_0000 : 0)
            ))
        }
        var section = WPEMdlAnimationSection(animations: animations)
        if features.stateMachines {
            try parseStateMachineTables(into: &section, sectionEnd: sectionEnd, reader: &body)
        }

        auditRecorder?.recordKnownSkip(label: "MDLA section padding", range: body.currentOffset ..< sectionEnd)
        auditRecorder?.endSection(at: sectionEnd)
        return section
    }

    private static func parseStateMachineTables(into section: inout WPEMdlAnimationSection, sectionEnd: Int,
                                                reader: inout WPEMdlBinaryReader) throws {
        func fail() -> WPEMdlParserError {
            .invalidAnimationTail(offset: reader.currentOffset)
        }
        func count(_ minimumBytes: Int) throws -> Int {
            let value = try Int(reader.readUInt32())
            guard value <= (sectionEnd - reader.currentOffset) / minimumBytes else { throw fail() }
            return value
        }
        func readUInt64() throws -> UInt64 {
            try UInt64(reader.readUInt32()) | UInt64(reader.readUInt32()) << 32
        }
        let animationCount = section.animations.count
        var blendMotions: [Int] = []
        for _ in try 0 ..< count(23) {
            let id = try readUInt64()
            let name = try reader.readCString(sectionEnd: sectionEnd)
            let initialTarget = try Int(reader.readUInt32())
            let targetCount = try Int(reader.readUInt32())
            let stateCount = try Int(reader.readUInt32())
            let transitionCount = try Int(reader.readUInt16())
            guard targetCount <= sectionEnd - reader.currentOffset, stateCount <= sectionEnd - reader.currentOffset,
                  initialTarget < targetCount else { throw fail() }
            var targets: [WPEPuppetStateMachine.Target] = []
            for _ in 0 ..< targetCount {
                let target = try WPEPuppetStateMachine.Target(id: readUInt64(), name: reader.readCString(sectionEnd: sectionEnd),
                                                              state: Int(reader.readUInt32()))
                guard target.state < stateCount else { throw fail() }
                targets.append(target)
            }
            var states: [(state: WPEPuppetStateMachine.State, events: Range<Int>, enter: Int)] = []
            for _ in 0 ..< stateCount {
                let id = try readUInt64()
                let name = try reader.readCString(sectionEnd: sectionEnd)
                let motion = try Int(reader.readUInt32())
                let speed = try reader.readFloat()
                let first = try reader.readUInt32()
                let last = try reader.readUInt32()
                let flags = try reader.readUInt32()
                let transitionStart = try Int(reader.readUInt16())
                let stateTransitions = try Int(reader.readUInt16())
                let eventStart = try Int(reader.readUInt16())
                let enterCount = try Int(reader.readUInt8())
                let exitCount = try Int(reader.readUInt8())
                guard speed > 0, last >= first, transitionStart + stateTransitions <= transitionCount,
                      flags & 2 != 0 || motion < animationCount else { throw fail() }
                if flags & 2 != 0 {
                    blendMotions.append(motion)
                }
                states.append((WPEPuppetStateMachine.State(
                    id: id, name: name, motion: motion, speed: speed, loops: first ... last, flags: flags,
                    transitions: transitionStart ..< transitionStart + stateTransitions
                ), eventStart ..< eventStart + enterCount + exitCount, enterCount))
            }
            var transitions: [WPEPuppetStateMachine.Transition] = []
            for _ in 0 ..< transitionCount {
                let transition = try WPEPuppetStateMachine.Transition(
                    id: readUInt64(), target: Int(Int32(bitPattern: reader.readUInt32())),
                    destination: Int(reader.readUInt32()), blend: reader.readFloat(), weight: reader.readFloat(),
                    flags: reader.readUInt32(), exitTime: reader.readFloat(), exitPoint: reader.readFloat(),
                    eventName: reader.readCString(sectionEnd: sectionEnd)
                )
                guard transition.destination < stateCount, transition.blend >= 0, transition.weight > 0,
                      (-1 ..< targetCount).contains(transition.target) else { throw fail() }
                transitions.append(transition)
            }
            let eventCount = states.reduce(0) { $0 + $1.events.count }
            guard eventCount <= sectionEnd - reader.currentOffset else { throw fail() }
            let events = try (0 ..< eventCount).map { _ in try reader.readCString(sectionEnd: sectionEnd) }
            try section.stateMachines.append(WPEPuppetStateMachine(
                id: id, name: name, initialTarget: initialTarget, targets: targets,
                states: states.map { entry in
                    guard entry.events.upperBound <= events.count else { throw fail() }
                    let state = entry.state
                    let split = entry.events.lowerBound + entry.enter
                    return WPEPuppetStateMachine.State(
                        id: state.id, name: state.name, motion: state.motion, speed: state.speed, loops: state.loops,
                        flags: state.flags, transitions: state.transitions,
                        enterEvents: Array(events[entry.events.lowerBound ..< split]),
                        exitEvents: Array(events[split ..< entry.events.upperBound])
                    )
                },
                transitions: transitions
            ))
        }
        for _ in try 0 ..< count(21) {
            let parameter = try WPEPuppetBlendParameter(
                id: readUInt64(), name: reader.readCString(sectionEnd: sectionEnd), defaultValue: reader.readFloat(),
                minimum: reader.readFloat(), maximum: reader.readFloat()
            )
            guard parameter.minimum <= parameter.defaultValue, parameter.defaultValue <= parameter.maximum,
                  parameter.maximum > parameter.minimum else { throw fail() }
            section.blendParameters.append(parameter)
        }
        let parameters = section.blendParameters
        for _ in try 0 ..< count(37) {
            let id = try readUInt64()
            let name = try reader.readCString(sectionEnd: sectionEnd)
            let type = try reader.readUInt32()
            let parameterX = try Int(reader.readUInt32())
            let parameterY = try reader.readUInt32()
            let sampleCount = try Int(reader.readUInt32())
            let referenceSample = try Int(reader.readUInt32())
            let triangleCount = try Int(reader.readUInt32())
            let edgeCount = try Int(reader.readUInt32())
            guard type <= 1, parameterX < parameters.count, referenceSample < sampleCount,
                  sampleCount <= (sectionEnd - reader.currentOffset) / 12,
                  triangleCount <= (sectionEnd - reader.currentOffset) / 12,
                  edgeCount <= (sectionEnd - reader.currentOffset) / 8 else { throw fail() }
            let x = parameters[parameterX]
            let y: WPEPuppetBlendParameter? = if type == 1 {
                Int(parameterY) < parameters.count && Int(parameterY) != parameterX ? parameters[Int(parameterY)] : nil
            } else {
                nil
            }
            guard type == 0 ? parameterY == UInt32.max : y != nil else { throw fail() }
            var samples: [WPEPuppetBlendAnimation.Sample] = []
            for _ in 0 ..< sampleCount {
                let animation = try Int(reader.readUInt32())
                let position = try SIMD2(reader.readFloat(), reader.readFloat())
                guard animation < animationCount, type == 1 || position.y == 0 else { throw fail() }
                samples.append(WPEPuppetBlendAnimation.Sample(
                    animation: animation,
                    position: SIMD2((position.x - x.minimum) / (x.maximum - x.minimum),
                                    y.map { (position.y - $0.minimum) / ($0.maximum - $0.minimum) } ?? 0)
                ))
            }
            guard type == 1 || zip(samples, samples.dropFirst()).allSatisfy({ $0.position.x < $1.position.x }) else {
                throw fail()
            }
            let triangles = try (0 ..< triangleCount).map { _ in
                try SIMD3(Int(reader.readUInt32()), Int(reader.readUInt32()), Int(reader.readUInt32()))
            }
            let edges = try (0 ..< edgeCount).map { _ in try SIMD2(Int(reader.readUInt32()), Int(reader.readUInt32())) }
            let indices = triangles.flatMap { [$0.x, $0.y, $0.z] } + edges.flatMap { [$0.x, $0.y] }
            guard indices.allSatisfy({ $0 < sampleCount }),
                  type == 0 ? triangleCount == 0 && edgeCount == 0
                  : sampleCount >= 3 && triangleCount >= 1 && edgeCount >= 3 else { throw fail() }
            section.blendAnimations.append(WPEPuppetBlendAnimation(
                id: id, name: name, parameterX: parameterX, parameterY: y == nil ? nil : Int(parameterY),
                samples: samples, referenceSample: referenceSample, triangles: triangles, edges: edges
            ))
        }
        guard blendMotions.allSatisfy({ $0 < section.blendAnimations.count }) else { throw fail() }
    }
}

private struct WPEMdlAnimationSection {
    var animations: [WPEPuppetAnimation] = []
    var stateMachines: [WPEPuppetStateMachine] = []
    var blendParameters: [WPEPuppetBlendParameter] = []
    var blendAnimations: [WPEPuppetBlendAnimation] = []
}

private enum WPEMdlMeshFlags {
    static let position: UInt32 = 0x1
    static let positionVec4: UInt32 = 0x10000
    static let normal: UInt32 = 0x2
    static let skinBlendIndices: UInt32 = 0x800000
    static let skinBlendWeights: UInt32 = 0x1000000
    static let texcoord0: [UInt32] = [0x8, 0x10, 0x20]
    static let flagPayload: UInt32 = 0x2
}

public enum WPEMdlParserError: Error, Equatable, Sendable {
    case invalidHeader
    case implausibleCount(section: String, count: UInt32, limit: UInt32)
    case truncated(offset: Int, requested: Int, available: Int)
    case unterminatedString(offset: Int)
    case invalidString(offset: Int)
    case unsupportedSectionMarker(UInt8)
    case invalidPartTable(UInt32)
    case invalidVertexBuffer(byteCount: UInt32, stride: Int)
    case invalidIndexBuffer(UInt32)
    case invalidSkeletonMatrix(UInt32)
    case invalidElementMatrixPayload(actual: UInt32, expected: UInt32)
    case invalidAttachmentHeader(offset: Int)
    case invalidAnimationHeader(offset: Int)
    case invalidAnimationTail(offset: Int)
    case invalidAnimationChannelByteCount(animationID: Int, byteCount: UInt32, expected: UInt32)
    case invalidAnimationChannelDelimiter(
        animationID: Int,
        channelIndex: Int,
        marker: UInt32,
        byteCount: UInt32,
        expected: UInt32
    )
}

private struct WPEMdlBinaryReader {
    private let data: Data
    private var offset: Int = 0
    var end: Int

    var currentOffset: Int {
        offset
    }

    var dataCount: Int {
        data.count
    }

    init(data: Data) {
        self.data = data.startIndex == 0 ? data : Data(data)
        end = data.count
    }

    mutating func readSectionEnd() throws -> Int {
        let sectionEnd = try Int(readUInt32())
        guard sectionEnd >= offset, sectionEnd <= data.count else { throw WPEMdlParserError.invalidHeader }
        return sectionEnd
    }

    mutating func readTrackByteCount(stride: Int, keyframeCount: Int) throws -> Int {
        let byteCount = try Int(readUInt32())
        guard byteCount <= Int(Int32.max), byteCount <= end - offset, byteCount / stride == keyframeCount else {
            throw WPEMdlParserError.invalidAnimationTail(offset: offset - MemoryLayout<UInt32>.size)
        }
        return byteCount
    }

    func bytes(in range: Range<Int>) -> Data {
        data.subdata(in: range)
    }

    mutating func readUInt8() throws -> UInt8 {
        guard offset < end else {
            throw WPEMdlParserError.truncated(offset: offset, requested: 1, available: end)
        }
        defer { offset += 1 }
        return data[offset]
    }

    mutating func readUInt16() throws -> UInt16 {
        let b0 = UInt16(try readUInt8())
        let b1 = UInt16(try readUInt8())
        return b0 | (b1 << 8)
    }

    mutating func readUInt32() throws -> UInt32 {
        let b0 = UInt32(try readUInt8())
        let b1 = UInt32(try readUInt8())
        let b2 = UInt32(try readUInt8())
        let b3 = UInt32(try readUInt8())
        return b0 | (b1 << 8) | (b2 << 16) | (b3 << 24)
    }

    /// Hands `body` the next `byteCount` bytes and advances past them.
    mutating func withUnsafeBytes<R>(byteCount: Int, _ body: (UnsafeRawBufferPointer) throws -> R) throws -> R {
        try ensureAvailable(byteCount: byteCount)
        let start = offset
        offset += byteCount
        return try data.withUnsafeBytes { try body(UnsafeRawBufferPointer(rebasing: $0[start ..< start + byteCount])) }
    }

    mutating func readInt32() throws -> Int32 {
        Int32(bitPattern: try readUInt32())
    }

    mutating func readFloat() throws -> Float {
        Float(bitPattern: try readUInt32())
    }

    mutating func readFixedString(byteCount: Int) throws -> String {
        let start = offset
        try ensureAvailable(byteCount: byteCount)
        offset += byteCount
        let bytes = data[start..<offset].prefix { $0 != 0 }
        guard let string = String(bytes: bytes, encoding: .utf8) else {
            throw WPEMdlParserError.invalidString(offset: start)
        }
        return string
    }

    mutating func readCString() throws -> String {
        try readCString(sectionEnd: data.count)
    }

    /// Section-bounded `readCString`. A terminator past `sectionEnd` fails on `unterminatedString` instead of scanning (and UTF-8 decoding) the rest of the file.
    mutating func readCString(sectionEnd: Int) throws -> String {
        let start = offset
        let limit = min(sectionEnd, end)
        while offset < limit, data[offset] != 0 {
            offset += 1
        }
        guard offset < limit else {
            throw WPEMdlParserError.unterminatedString(offset: start)
        }
        let bytes = data[start..<offset]
        offset += 1
        guard let string = String(bytes: bytes, encoding: .utf8) else {
            throw WPEMdlParserError.invalidString(offset: start)
        }
        return string
    }

    mutating func skip(byteCount: Int) throws {
        try ensureAvailable(byteCount: byteCount)
        offset += byteCount
    }

    mutating func seek(to newOffset: Int) throws {
        guard newOffset >= 0, newOffset <= data.count else {
            throw WPEMdlParserError.truncated(
                offset: newOffset,
                requested: 0,
                available: data.count
            )
        }
        offset = newOffset
    }

    func data(in range: Range<Int>) throws -> Data {
        guard range.lowerBound >= 0, range.upperBound <= data.count else {
            throw WPEMdlParserError.truncated(
                offset: range.lowerBound,
                requested: range.count,
                available: data.count
            )
        }
        return Data(data[range])
    }

    func findTag(_ tag: String, from start: Int) -> Int? {
        let bytes = Data(tag.utf8)
        return data.range(of: bytes, options: [], in: start..<data.count)?.lowerBound
    }

    private func ensureAvailable(byteCount: Int) throws {
        guard byteCount >= 0, offset + byteCount <= end else {
            throw WPEMdlParserError.truncated(
                offset: offset,
                requested: byteCount,
                available: end
            )
        }
    }
}
