import Foundation
@testable import LiveWallpaperProWPE
import Testing

@Suite("WPEMdlParser section extents, MDLS records and MDLA clip layout")
struct WPEMdlParserNativeLayoutTests {
    @Test("A skeleton whose declared end precedes its own header is rejected instead of hiding the animations after it")
    func skeletonEndBeforeHeaderIsRejected() throws {
        var data = Self.mesh()
        Self.skeleton(&data, bones: [Self.bone()], end: { _ in 0 })
        Self.animations(&data, [Clip(channels: 0)])
        let model = try WPEMdlParser.parse(data: data)
        #expect(model.bones.isEmpty)
        #expect(model.animations.count == 1)
    }

    @Test("An empty attachment section ending right after its count leaves the following animations readable")
    func emptyAttachmentSectionEndsAtItsCount() throws {
        var data = Self.mesh()
        Self.section(&data, "MDAT0001") { $0.le([0] as [UInt16]) }
        Self.animations(&data, [Clip(channels: 0)])
        let model = try WPEMdlParser.parse(data: data)
        #expect(model.attachments.isEmpty)
        #expect(model.animations.count == 1)
    }

    @Test("An animation section declaring end zero is rejected")
    func animationEndZeroIsRejected() throws {
        var data = Self.mesh()
        Self.animations(&data, [Clip(channels: 0)], end: { _ in 0 })
        #expect(try WPEMdlParser.parse(data: data).animations.isEmpty)
    }

    @Test("A truncated animation section stops at its declared end so the morph section after it is still found")
    func truncatedAnimationSectionResumesAtItsEnd() throws {
        var data = Self.mesh()
        Self.animations(&data, [Clip(channels: 0)], end: { $0 - 2 })
        data.removeLast(2)
        Self.morphs(&data, meshFlags: 0)
        let model = try WPEMdlParser.parse(data: data)
        #expect(model.animations.isEmpty)
        #expect(model.meshes.first?.morph?.targets.count == 1)
    }

    @Test("The bone count is a full 32-bit word")
    func boneCountReadsAllFourBytes() {
        var data = Self.mesh()
        Self.skeleton(&data, version: 1, bones: [Self.bone()], count: 0x0001_0001)
        #expect(throws: WPEMdlParserError.implausibleCount(section: "MDLS boneCount", count: 0x0001_0001, limit: 128)) {
            try WPEMdlParser.parse(data: data)
        }
    }

    @Test("A version-2 skeleton missing its IK block, or a version-4 one missing its shape flag, is rejected",
          arguments: [(2, 0), (4, 11)])
    func versionedSkeletonFieldsAreMandatory(version: Int, trailerBytes: Int) throws {
        var data = Self.mesh()
        Self.skeleton(&data, version: version, bones: [Self.bone()], trailer: Array(repeating: 0, count: trailerBytes))
        #expect(try WPEMdlParser.parse(data: data).bones.isEmpty)
    }

    @Test("A parent that is the bone itself, a later bone or outside the table rejects the skeleton", arguments: [1, 2, 7])
    func invalidParentRejectsSkeleton(parent: UInt32) throws {
        var data = Self.mesh()
        Self.skeleton(&data, version: 1, bones: [Self.bone(), Self.bone(parent: parent), Self.bone(parent: 0)])
        #expect(try WPEMdlParser.parse(data: data).bones.isEmpty)
    }

    @Test("A matrix blob longer than 64 bytes keeps its first 64; a shorter one is zero-filled", arguments: [68, 60])
    func matrixBlobIsCopiedAndPadded(byteCount: Int) throws {
        var data = Self.mesh()
        let values = (1 ... 17).map(Float.init)
        let blob = values.flatMap { withUnsafeBytes(of: $0.bitPattern.littleEndian, Array.init) }.prefix(byteCount)
        Self.skeleton(&data, version: 1, bones: [Self.bone(matrix: Array(blob))])
        let bone = try #require(WPEMdlParser.parse(data: data).bones.first)
        #expect(bone.rawMatrix == Array(values.prefix(15)) + [byteCount >= 64 ? 16 : 0])
    }

    @Test("A morph mesh with flag 0x800 has no extra blob between the positions and the next target field")
    func morphFlag800HasNoBlob() throws {
        var data = Self.mesh(flags: 0x800)
        Self.morphs(&data, meshFlags: 0x800)
        #expect(try WPEMdlParser.parse(data: data).meshes.first?.morph?.targets.count == 1)
    }

    @Test("A morph track naming a target the mesh does not have drops the animations")
    func morphTrackBeyondTargetsIsRejected() throws {
        var data = Self.mesh()
        Self.animations(&data, [Clip(channels: 0, morphTarget: 5)])
        Self.morphs(&data, meshFlags: 0)
        let model = try WPEMdlParser.parse(data: data)
        #expect(model.meshes.first?.morph?.targets.count == 1)
        #expect(model.animations.isEmpty)
    }

    @Test("Animation IDs are 64-bit and an unnamed clip reads its mode as the next string")
    func wideIDAndEmptyName() throws {
        var data = Self.mesh()
        Self.animations(&data, [Clip(channels: 0), Clip(id: 5 << 32, name: "", mode: "", channels: 0),
                                Clip(id: 0x1_0000_0007, name: "", mode: "loop", channels: 0)])
        let model = try WPEMdlParser.parse(data: data)
        #expect(model.animations.map(\.id) == [1, 5 << 32, 0x1_0000_0007])
        #expect(model.animations.map(\.name) == ["clip", "", ""])
        #expect(model.animations.map(\.mode) == ["loop", "", "loop"])
    }

    @Test("A static one-key pose, a 10000-frame clip and a zero rate are accepted", arguments: [
        (UInt32(0), Float(4)), (10000, 4), (1, 0),
    ])
    func frameCountsAndRates(frames: UInt32, fps: Float) throws {
        var data = Self.mesh()
        Self.skeleton(&data, version: 1, bones: [Self.bone()])
        Self.animations(&data, [Clip(fps: fps, frames: frames, channels: 1)])
        let animation = try #require(WPEMdlParser.parse(data: data).animations.first)
        #expect(animation.frameCount == Int(frames))
        #expect(animation.channels.first?.keyframes.count == Int(frames) + 1)
    }

    @Test("Bone and morph tracks may carry trailing bytes after their keys")
    func paddedTracksAreAccepted() throws {
        var data = Self.mesh()
        Self.skeleton(&data, version: 1, bones: [Self.bone(), Self.bone(parent: 0)])
        Self.animations(&data, [Clip(channels: 2, trackPadding: 2, morphTarget: 0)])
        Self.morphs(&data, meshFlags: 0)
        let animation = try #require(WPEMdlParser.parse(data: data).animations.first)
        #expect(animation.channels.map(\.keyframes.count) == [2, 2])
        #expect(animation.tail?.morphTracks == [[WPEPuppetMorphTrack(targetIndex: 0, values: [0, 1])]])
    }

    @Test("A blend curve shorter than the clip's key count drops the animations")
    func shortBlendCurveIsRejected() throws {
        var data = Self.mesh()
        Self.skeleton(&data, version: 1, bones: [Self.bone()])
        Self.animations(&data, [Clip(channels: 1, blendCurveKeys: 1)])
        #expect(try WPEMdlParser.parse(data: data).animations.isEmpty)
    }

    @Test("A model handed over as a slice of a larger buffer parses like the rebased copy")
    func sliceWithNonzeroStartIndex() throws {
        var data = Self.mesh()
        Self.animations(&data, [Clip(channels: 0)])
        let slice = (Data([0xAA, 0xBB, 0xCC]) + data).dropFirst(3)
        #expect(slice.startIndex == 3)
        #expect(try WPEMdlParser.parse(data: slice) == WPEMdlParser.parse(data: data))
    }

    @Test("A root-motion clip reads its motion bone before the events")
    func rootMotionBoneIsRead() throws {
        var data = Self.mesh()
        Self.skeleton(&data, version: 1, bones: [Self.bone(), Self.bone(parent: 0)])
        Self.animations(&data, [Clip(flags: 0x800, channels: 2, motionBone: 1, events: 1)])
        let animation = try #require(WPEMdlParser.parse(data: data).animations.first)
        #expect(animation.tail?.motionBone == 1)
        #expect(animation.tail?.events.map(\.payload) == ["{}"])
    }

    @Test("A root-motion bone outside the skeleton drops the animations")
    func rootMotionBoneOutsideSkeleton() throws {
        var data = Self.mesh()
        Self.skeleton(&data, version: 1, bones: [Self.bone()])
        Self.animations(&data, [Clip(flags: 0x800, channels: 1, motionBone: 1)])
        #expect(try WPEMdlParser.parse(data: data).animations.isEmpty)
    }

    @Test("A zero-channel subclip keeps its parent clip and frame range")
    func referenceClipWithoutChannels() throws {
        var data = Self.mesh()
        Self.skeleton(&data, version: 1, bones: [Self.bone()])
        Self.animations(&data, [Clip(frames: 4, channels: 1),
                                Clip(id: 2, flags: 1, frames: 2, channels: 0,
                                     reference: (parent: 0, start: 1, end: 3, extra: 1, motionBone: .max))])
        let model = try WPEMdlParser.parse(data: data)
        try #require(model.animations.count == 2)
        #expect(model.animations[1].channels.isEmpty)
        #expect(model.animations[1].tail?.reference == WPEPuppetAnimationReference(parent: 0, start: 1, end: 3, extra: 1))
        #expect(model.animations[1].tail?.motionBone == nil)
    }

    @Test("A subclip whose range runs past its parent drops the animations")
    func referenceClipPastParent() throws {
        var data = Self.mesh()
        Self.skeleton(&data, version: 1, bones: [Self.bone()])
        Self.animations(&data, [Clip(frames: 2, channels: 1),
                                Clip(id: 2, flags: 1, frames: 2, channels: 0,
                                     reference: (parent: 0, start: 1, end: 3, extra: 0, motionBone: .max))])
        #expect(try WPEMdlParser.parse(data: data).animations.isEmpty)
    }

    @Test("A valid segment table restores flag 2 and keeps the per-key segments and per-segment hierarchy")
    func segmentTableIsDecoded() throws {
        var data = Self.mesh(modelFlags: 1)
        Self.skeleton(&data, version: 1, bones: [Self.bone(), Self.bone(parent: 0)])
        let table: [UInt16] = [2, 0, 1, 0xFFFF, 0, 0, 1, 1, 0xFFFF, 1, 0]
        Self.animations(&data, [Clip(channels: 2, blocks: [(2, 1, table)])], version: 7)
        let animation = try #require(WPEMdlParser.parse(data: data).animations.first)
        #expect(animation.flags & 2 != 0)
        let segments = WPEPuppetAnimationSegments(keySegments: [0, 1], parents: [[nil, 0], [1, nil]], order: [[0, 1], [1, 0]])
        #expect(animation.tail?.segments == segments)
    }

    @Test("A segment table whose key names a missing segment, or whose order visits a child first, drops the animations",
          arguments: [[UInt16(1), 0, 1, 0xFFFF, 0, 0, 1], [1, 0, 0, 0xFFFF, 0, 1, 0]])
    func invalidSegmentTableIsRejected(table: [UInt16]) throws {
        var data = Self.mesh()
        Self.skeleton(&data, version: 1, bones: [Self.bone(), Self.bone(parent: 0)])
        Self.animations(&data, [Clip(channels: 2, blocks: [(2, 1, table)])], version: 7)
        #expect(try WPEMdlParser.parse(data: data).animations.isEmpty)
    }

    @Test("A simulated bone that roots no IK chain has its channel disabled; a chain root keeps it", arguments: [false, true])
    func simulatedBoneWithoutChainIsDisabled(rootsChain: Bool) throws {
        var data = Self.mesh()
        var trailer: [UInt8] = [0, 0, 0, 0, 0, 0, 0, 0, 0]
        trailer += rootsChain ? [1, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0] : [0, 0]
        Self.skeleton(&data, version: 2, bones: [Self.bone(), Self.bone(simulation: 2, parent: 0)], trailer: trailer + [0, 0])
        Self.animations(&data, [Clip(channels: 2, channelFlags: [0, 0])])
        let animation = try #require(WPEMdlParser.parse(data: data).animations.first)
        #expect(animation.channels.map(\.flags) == (rootsChain ? [0, 0] : [0, 3]))
    }

    @Test("An ordinary clip whose channel count differs from the skeleton's bone count drops the animations",
          arguments: [(2, 1), (1, 2), (0, 1)])
    func ordinaryClipChannelsMatchBones(bones: Int, channels: Int) throws {
        var data = Self.mesh()
        if bones > 0 {
            Self.skeleton(&data, version: 1, bones: Array(repeating: Self.bone(), count: bones))
        }
        Self.animations(&data, [Clip(channels: channels)])
        let model = try WPEMdlParser.parse(data: data)
        #expect(model.bones.count == bones)
        #expect(model.animations.isEmpty)
    }

    @Test("A skeleton with more than 128 bones rejects the whole model; 128 bones load")
    func boneCountAbove128RejectsModel() throws {
        var data = Self.mesh()
        Self.skeleton(&data, version: 1, bones: Array(repeating: Self.bone(), count: 129))
        #expect(throws: WPEMdlParserError.implausibleCount(section: "MDLS boneCount", count: 129, limit: 128)) {
            try WPEMdlParser.parse(data: data)
        }
        var limit = Self.mesh()
        Self.skeleton(&limit, version: 1, bones: Array(repeating: Self.bone(), count: 128))
        #expect(try WPEMdlParser.parse(data: limit).bones.count == 128)
    }

    @Test("A version-2 or version-3 skeleton missing a bone-table flag, or with a short table, is rejected",
          arguments: [(2, [UInt8](repeating: 0, count: 12)), (3, [UInt8](repeating: 0, count: 13)),
                      (2, [UInt8](repeating: 0, count: 12) + [1, 0, 0, 0, 0])])
    func boneTableFlagsAreMandatory(version: Int, trailer: [UInt8]) throws {
        var data = Self.mesh()
        Self.skeleton(&data, version: version, bones: [Self.bone(), Self.bone(parent: 0)], trailer: trailer)
        #expect(try WPEMdlParser.parse(data: data).bones.isEmpty)
    }

    @Test("A disabled bone or IK target track marks its clip with flag 0x80000000", arguments: [
        ([UInt32(0), 0], UInt32(0), false), ([0, 1], 0, true), ([0, 0], 1, true), ([0, 2], 2, false),
    ])
    func disabledTrackMarksClip(channelFlags: [UInt32], targetFlags: UInt32, marked: Bool) throws {
        var data = Self.mesh()
        let identity: [Float] = [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]
        var trailer = Data()
        trailer.le([1] as [UInt16])
        trailer.cString("t")
        trailer.le([0, 0] as [UInt32])
        trailer.le(identity)
        trailer.append(0)
        trailer.le([0] as [UInt32])
        trailer.le([0, 0] as [UInt16])
        trailer.append(contentsOf: [0, 0])
        Self.skeleton(&data, version: 2, bones: [Self.bone(), Self.bone(parent: 0)], trailer: Array(trailer))
        Self.animations(&data, [Clip(channels: 2, channelFlags: channelFlags, targetFlags: [targetFlags])])
        let animation = try #require(WPEMdlParser.parse(data: data).animations.first)
        #expect((animation.flags & 0x8000_0000 != 0) == marked)
    }

    @Test("An animation block whose type is not 1, 2 or 3 drops the animations", arguments: [UInt32(0), 4])
    func unknownBlockTypeIsRejected(type: UInt32) throws {
        var data = Self.mesh()
        Self.skeleton(&data, version: 1, bones: [Self.bone()])
        Self.animations(&data, [Clip(channels: 1, blocks: [(type, 0, [])])], version: 7)
        #expect(try WPEMdlParser.parse(data: data).animations.isEmpty)
    }

    @Test("A model whose flag 1 disagrees with its clips' segment-table flag 2 is rejected", arguments: [nil, UInt32(1)])
    func segmentFlagMustMatchModelFlag(modelFlags: UInt32?) {
        var data = Self.mesh(modelFlags: modelFlags)
        Self.skeleton(&data, version: 1, bones: [Self.bone(), Self.bone(parent: 0)])
        let table: [UInt16] = [1, 0, 0, 0xFFFF, 0, 0, 1]
        Self.animations(&data, [Clip(channels: 2, blocks: modelFlags == nil ? [(2, 1, table)] : [])], version: 7)
        #expect(throws: WPEMdlParserError.invalidHeader) {
            try WPEMdlParser.parse(data: data)
        }
    }

    struct Clip {
        var id: UInt64 = 1
        var name = "clip"
        var mode = "loop"
        var fps: Float = 4
        var flags: UInt32 = 0
        var frames: UInt32 = 1
        var channels: Int
        var channelFlags: [UInt32] = []
        var targetFlags: [UInt32] = []
        var trackPadding = 0
        var morphTarget: UInt16?
        var blendCurveKeys: Int?
        var motionBone: UInt32?
        var reference: (parent: UInt16, start: UInt32, end: UInt32, extra: UInt32, motionBone: UInt32)?
        var events = 0
        var blocks: [(UInt32, UInt32, [UInt16])] = []
    }

    static func mesh(flags: UInt32 = 0, modelFlags: UInt32? = nil) -> Data {
        var data = Data((modelFlags == nil ? "MDLV0020" : "MDLV0026").utf8)
        data.append(0)
        data.le([0, 1, 1] as [UInt32])
        data.cString("materials/a.json")
        data.le([flags] as [UInt32])
        data.le([0, 0, 0, 1, 1, 0] as [Float])
        data.le([0x10001, 3 * 28] as [UInt32])
        for _ in 0 ..< 3 {
            data.le([1, 2, 3, 1, 2, 3, 1] as [Float])
        }
        data.le([6] as [UInt32])
        data.le([0, 1, 2] as [UInt16])
        if let modelFlags {
            data.append(contentsOf: [0, 0])
            data.le([0, modelFlags, 0] as [UInt32])
        }
        return data
    }

    static func section(_ data: inout Data, _ tag: String, end: ((Int) -> Int)? = nil, body: (inout Data) -> Void) {
        data.append(contentsOf: Array(tag.utf8) + [0])
        let endOffset = data.count
        data.le([0] as [UInt32])
        body(&data)
        let value = UInt32(end?(data.count) ?? data.count)
        withUnsafeBytes(of: value.littleEndian) { data.replaceSubrange(endOffset ..< endOffset + 4, with: $0) }
    }

    static func bone(simulation: UInt32 = 0, parent: UInt32 = .max, matrix: [UInt8]? = nil) -> [UInt8] {
        let identity: [Float] = [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]
        let blob = matrix ?? identity.flatMap { withUnsafeBytes(of: $0.bitPattern.littleEndian, Array.init) }
        var record = Data()
        record.cString("b")
        record.le([simulation, parent, UInt32(blob.count)] as [UInt32])
        record.append(contentsOf: blob)
        record.cString("")
        return Array(record)
    }

    static func skeleton(_ data: inout Data, version: Int = 4, bones: [[UInt8]], count: UInt32? = nil,
                         trailer: [UInt8]? = nil, end: ((Int) -> Int)? = nil) {
        section(&data, "MDLS000\(version)", end: end) { body in
            body.le([count ?? UInt32(bones.count)] as [UInt32])
            for bone in bones {
                body.append(contentsOf: bone)
            }
            if let trailer {
                body.append(contentsOf: trailer)
            } else if version >= 2 {
                body.append(contentsOf: [UInt8](repeating: 0, count: 13 + (version >= 3 ? 1 : 0)))
            }
        }
    }

    static func morphs(_ data: inout Data, meshFlags: UInt32) {
        section(&data, "MDMP0001") { body in
            body.le([1] as [UInt16])
            body.le([16] as [Float])
            body.le([1, 0, 0] as [UInt32])
            body.cString("shift")
            body.le([6] as [UInt32])
            body.le([100, 0, 0] as [Int16])
            if meshFlags & 0x1000 != 0 {
                body.le([2] as [UInt32])
                body.le([0] as [Int16])
            }
        }
    }

    static func animations(_ data: inout Data, _ clips: [Clip], version: Int = 6, end: ((Int) -> Int)? = nil) {
        section(&data, "MDLA000\(version)", end: end) { body in
            body.le([UInt32(clips.count)] as [UInt32])
            for clip in clips {
                let keys = Int(clip.frames) + (clip.flags & 0xC == 0 ? 1 : 0)
                body.le([clip.id] as [UInt64])
                body.cString(clip.name)
                body.cString(clip.mode)
                body.le([clip.fps] as [Float])
                body.le([clip.frames, clip.flags, UInt32(clip.channels)] as [UInt32])
                for channel in 0 ..< clip.channels {
                    let flags = clip.channelFlags.indices.contains(channel) ? clip.channelFlags[channel] : 0
                    body.le([flags, UInt32(keys * 36 + clip.trackPadding)] as [UInt32])
                    for key in 0 ..< keys {
                        body.le([Float(key), 0, 0, 0, 0, 0, 1, 1, 1] as [Float])
                    }
                    body.append(contentsOf: [UInt8](repeating: 0, count: clip.trackPadding))
                }
                for flags in clip.targetFlags {
                    body.le([flags, UInt32(keys * 36)] as [UInt32])
                    for _ in 0 ..< keys {
                        body.le([0, 0, 0, 0, 0, 0, 1, 1, 1] as [Float])
                    }
                }
                body.le([0] as [UInt32])
                if let blendKeys = clip.blendCurveKeys {
                    body.append(1)
                    for _ in 0 ..< clip.channels {
                        body.le([0, UInt32(blendKeys * 4)] as [UInt32])
                        body.le([Float](repeating: 1, count: blendKeys))
                    }
                } else {
                    body.append(0)
                }
                if let target = clip.morphTarget {
                    body.append(1)
                    body.le([1, 0] as [UInt32])
                    body.le([1, target] as [UInt16])
                    body.le([UInt32(keys * 4 + clip.trackPadding)] as [UInt32])
                    body.le((0 ..< keys).map(Float.init))
                    body.append(contentsOf: [UInt8](repeating: 0, count: clip.trackPadding))
                } else {
                    body.append(0)
                }
                body.le([0, 0, 0, 0, 0, 0] as [Float])
                body.append(0)
                if let motionBone = clip.motionBone {
                    body.le([motionBone] as [UInt32])
                }
                if let reference = clip.reference {
                    body.le([reference.parent] as [UInt16])
                    body.le([reference.start, reference.end, reference.extra, reference.motionBone] as [UInt32])
                }
                body.le([UInt32(clip.events)] as [UInt32])
                for _ in 0 ..< clip.events {
                    body.le([0.5] as [Float])
                    body.cString("{}")
                }
                if version >= 7 {
                    body.le([UInt32(clip.blocks.count)] as [UInt32])
                    for (type, argument, values) in clip.blocks {
                        body.le([type, argument, UInt32(values.count * 2)] as [UInt32])
                        body.le(values)
                    }
                }
            }
            if version >= 7 {
                body.le([0, 0, 0] as [UInt32])
            }
        }
    }
}

private extension Data {
    mutating func le(_ values: [some FixedWidthInteger]) {
        for value in values {
            Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
        }
    }

    mutating func le(_ values: [Float]) {
        le(values.map(\.bitPattern))
    }

    mutating func cString(_ string: String) {
        append(contentsOf: Array(string.utf8) + [0])
    }
}
