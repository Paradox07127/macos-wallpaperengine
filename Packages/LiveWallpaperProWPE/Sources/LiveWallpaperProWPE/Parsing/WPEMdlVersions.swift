import Foundation

// Per-section feature gates for the `.mdl` container. `WPEMdlParser` must not compare a version
// number against a literal — every such comparison lives here, so one file answers "which version
// has which block".
//
// The format grows by appending, so gates are open-ended ranges and both directions extrapolate:
// below the oldest sampled version every gate is false (fewer fields), above the newest one the
// highest tier applies (a prefix-compatible superset). A closed range means the block was removed
// again, and must carry its upper-bound evidence on the same line.
//
// `sampled` is only ever used to log an unrecognised version. It must not gate parsing: rejecting
// an unsampled version is how a whole section goes missing without a diagnostic.

public struct WPEMdlvFeatures: Equatable, Sendable {
    /// Mesh flags move from the file header into each mesh record.
    public let perMeshFlags: Bool
    /// Each mesh record carries an authored min/max bounding box.
    public let meshBounds: Bool
    /// Mesh records end with the uv2 + part-table sub-block.
    public let partTable: Bool
    /// The part-table sub-block is followed by a clip-mask group block.
    public let clipGroups: Bool
    /// Index buffers may use 32-bit elements; below this they are always 16-bit.
    public let wideIndices: Bool
    public let meshGroups: Bool

    public static let sampled: ClosedRange<Int> = 4 ... 23

    public init(version: Int) {
        perMeshFlags = version >= 15
        meshBounds = version >= 17
        partTable = version >= 21
        clipGroups = version >= 22
        wideIndices = version >= 23
        meshGroups = version >= 26
    }
}

public struct WPEMdlsFeatures: Equatable, Sendable {
    public let boneShapes: Bool
    public let boneIndexArrays: Int

    public static let sampled: ClosedRange<Int> = 1 ... 4

    public init(version: Int) {
        boneShapes = version >= 2
        boneIndexArrays = version >= 3 ? 2 : version >= 2 ? 1 : 0
    }
}

public struct WPEMdlaFeatures: Equatable, Sendable {
    /// Per-animation translation track block, then the blend-curve block.
    public let transBlock: Bool
    /// One-byte discriminator followed by the v4 event list.
    public let v4Events: Bool
    /// Six floats of animation-space AABB.
    public let boundingBox: Bool
    /// A second curve block after the AABB.
    public let scalarCurves: Bool
    public let stateMachines: Bool

    public static let sampled: ClosedRange<Int> = 1 ... 6

    public init(version: Int) {
        transBlock = version >= 3
        v4Events = version >= 4
        boundingBox = version >= 5
        scalarCurves = version >= 6
        stateMachines = version >= 7
    }
}
