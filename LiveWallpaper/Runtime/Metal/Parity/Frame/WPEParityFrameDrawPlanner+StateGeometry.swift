#if !LITE_BUILD
import LiveWallpaperProWPE
import Metal

extension WPEParityFrameDrawPlanner {
    // MARK: State and geometry

    static func blend(_ description: WPEParityFrameDraw) -> WPEParityBlendState {
        switch description {
        case let .scene(draw):
            draw.blendState
        case let .post(draw):
            switch draw.blend {
            case .normal: .wpe(.normal, modifiers: .writeAlpha)
            case .translucent: .wpe(.translucent)
            case .additive: .wpe(.additive)
            }
        }
    }

    struct Vertex {
        var position: SIMD3<Float>
        var texcoord: SIMD2<Float>
        var blendIndices = SIMD4<UInt32>.zero
        var blendWeights = SIMD4<Float>.zero
        var normal = SIMD3<Float>(0, 0, 1)
        var tangent = SIMD4<Float>.zero
        var texcoord1 = SIMD2<Float>.zero
    }

    /// One model sub-mesh using the preserved MDLV stream; u32 meshes upload R32 indices (14009a880.c:58-68).
    static func modelGeometry(_ mesh: WPEPuppetMesh, inputs: [WPEStageReflection.StageAttribute],
                              device: MTLDevice) throws(WPEParityFrameSkip)
        -> (vertices: MTLBuffer, indices: MTLBuffer, indexCount: Int, indexType: MTLIndexType)? {
        switch mesh.indexElementWidth {
        case .uint16:
            guard let buffers = try modelGeometry(mesh, indices: WPEParityScenePuppet.indices(of: mesh),
                                                  inputs: inputs, device: device) else { return nil }
            return (buffers.vertices, buffers.indices, buffers.indexCount, .uint16)
        case .uint32:
            guard let buffers = try modelGeometry(mesh, indices: mesh.indices, inputs: inputs, device: device)
            else { return nil }
            return (buffers.vertices, buffers.indices, buffers.indexCount, .uint32)
        }
    }

    private static func modelGeometry(
        _ mesh: WPEPuppetMesh, indices: [some FixedWidthInteger], inputs: [WPEStageReflection.StageAttribute], device: MTLDevice
    ) throws(WPEParityFrameSkip) -> (vertices: MTLBuffer, indices: MTLBuffer, indexCount: Int)? {
        if let stream = mesh.vertexStream {
            return try rawGeometry(stream, indices: indices, inputs: inputs, uvMax: .one, device: device)
        }
        return geometry(mesh.vertices.map {
            Vertex(position: $0.position, texcoord: $0.uv, blendIndices: SIMD4(truncatingIfNeeded: $0.skinBlendIndices),
                   blendWeights: $0.skinBlendWeights, normal: $0.normal)
        }, indices: indices, inputs: inputs, device: device)
    }

    /// Mesh0 of a puppet layer, or one of its clip segments, with its texcoords scaled by `uvMax`.
    static func puppetGeometry(_ puppet: WPEParityScenePuppet, segment: Int? = nil, uvMax: SIMD2<Float>,
                               inputs: [WPEStageReflection.StageAttribute],
                               device: MTLDevice) throws(WPEParityFrameSkip)
        -> (vertices: MTLBuffer, indices: MTLBuffer, indexCount: Int)? {
        let indices = segment.map { Array(puppet.clipIndices[puppet.clipSegments[$0]]) } ?? puppet.indices
        if let stream = puppet.vertexStream {
            return try rawGeometry(stream, indices: indices, inputs: inputs, uvMax: uvMax, device: device)
        }
        return geometry(puppet.vertices.map {
            Vertex(position: $0.position, texcoord: $0.uv * uvMax,
                   blendIndices: SIMD4(truncatingIfNeeded: $0.skinBlendIndices), blendWeights: $0.skinBlendWeights)
        }, indices: indices, inputs: inputs, device: device)
    }

    static func rawVertexWordCount(_ stream: WPEPuppetVertexStream,
                                   inputs: [WPEStageReflection.StageAttribute]) throws(WPEParityFrameSkip) -> Int {
        var width = 0
        for input in inputs {
            guard (1 ... 4).contains(input.columns) else { throw .pipeline("invalid vertex input width") }
            let added = width.addingReportingOverflow(input.columns)
            guard !added.overflow else { throw .pipeline("vertex input width exceeds addressable storage") }
            width = added.partialValue
        }
        let count = stream.vertexCount.multipliedReportingOverflow(by: width)
        guard !count.overflow else { throw .pipeline("vertex input stream exceeds addressable storage") }
        return count.partialValue
    }

    /// Maps the native stream straight into its Metal upload in MSC reflection order, preserving uint
    /// BLENDINDICES and float NaN payloads. D3D11 missing components are zero except W=1 in the source type.
    static func writeRawVertexWords(_ stream: WPEPuppetVertexStream, inputs: [WPEStageReflection.StageAttribute],
                                    uvMax: SIMD2<Float> = .one,
                                    to destination: UnsafeMutableBufferPointer<UInt32>) throws(WPEParityFrameSkip) {
        guard !stream.layout.hasSyntheticPosition else {
            throw .pipeline("MDLV vertex format is missing authored POSITION0")
        }
        guard stream.layout.stride > 0, stream.data.count % stream.layout.stride == 0,
              stream.layout.unsupportedFlags == 0 else {
            throw .pipeline("unsupported or malformed MDLV vertex format 0x\(String(stream.layout.format, radix: 16))")
        }
        struct Input {
            let attribute: WPEPuppetVertexAttribute
            let columns: Int
            /// Only the puppet's first UV pair is adjusted for its albedo image; UV.zw/UV1+ survive.
            let scalesUV: Bool
        }
        var resolved: [Input] = []
        for input in inputs.sorted(by: { $0.index < $1.index }) {
            guard (1 ... 4).contains(input.columns),
                  ["float", "int", "sint", "uint", "uint32"].contains(input.elementType.lowercased()) else {
                throw .pipeline("unsupported vertex input \(input.name):\(input.elementType)[\(input.columns)]")
            }
            let name = input.name.uppercased()
            let semantic = String(name.reversed().drop(while: { $0.isNumber }).reversed())
            let suffix = name.dropFirst(semantic.count)
            let index = suffix.isEmpty ? 0 : Int(suffix) ?? -1
            let attributes = stream.layout.attributes(semantic: semantic, index: index)
            guard attributes.count == 1, let attribute = attributes.first else {
                throw .pipeline("MDLV input \(input.name) has \(attributes.count) native elements")
            }
            resolved.append(Input(attribute: attribute, columns: input.columns,
                                  scalesUV: attribute.semantic == "TEXCOORD" && attribute.semanticIndex == 0
                                      && attribute.componentType == .float32))
        }
        let count = try rawVertexWordCount(stream, inputs: inputs)
        guard destination.count >= count else {
            throw .pipeline("vertex upload is shorter than its reflected input stream")
        }
        var output = 0
        stream.data.withUnsafeBytes { bytes in
            for vertex in 0 ..< stream.vertexCount {
                for input in resolved {
                    let attribute = input.attribute
                    for lane in 0 ..< input.columns {
                        var word: UInt32 = lane == 3
                            ? (attribute.componentType == .float32 ? Float(1).bitPattern : 1) : 0
                        if lane < attribute.componentCount, attribute.componentType == .unorm8 {
                            let byte = bytes[vertex * stream.layout.stride + attribute.byteOffset + lane]
                            word = (Float(byte) / 255).bitPattern
                        } else if lane < attribute.componentCount {
                            let offset = vertex * stream.layout.stride + attribute.byteOffset + lane * 4
                            word = UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
                            if input.scalesUV, lane < 2, uvMax[lane] != 1 {
                                word = (Float(bitPattern: word) * uvMax[lane]).bitPattern
                            }
                        }
                        destination[output] = word
                        output += 1
                    }
                }
            }
        }
    }

    private static func rawGeometry<Index: FixedWidthInteger>(_ stream: WPEPuppetVertexStream, indices: [Index],
                                                              inputs: [WPEStageReflection.StageAttribute],
                                                              uvMax: SIMD2<Float>,
                                                              device: MTLDevice) throws(WPEParityFrameSkip)
        -> (vertices: MTLBuffer, indices: MTLBuffer, indexCount: Int)? {
        let count = try rawVertexWordCount(stream, inputs: inputs)
        guard let vertices = device.makeBuffer(length: max(16, count * 4), options: .storageModeShared),
              let indexBuffer = device.makeBuffer(bytes: indices, length: indices.count * MemoryLayout<Index>.stride,
                                                  options: .storageModeShared) else { return nil }
        try writeRawVertexWords(
            stream, inputs: inputs, uvMax: uvMax,
            to: UnsafeMutableBufferPointer(start: vertices.contents().assumingMemoryBound(to: UInt32.self), count: count)
        )
        return (vertices, indexBuffer, indices.count)
    }

    /// One glyph list of a text layer, or its background quad from (0, 0) to the FBO size with the glyph quads'
    /// corner order and indices.
    static func textMesh(_ text: WPEParitySceneText,
                         _ geometry: WPEParitySceneDraw.Geometry) -> (vertices: [Vertex], indices: [UInt16])? {
        switch geometry {
        case let .textGlyphs(list):
            guard let mesh = text.layout.mesh else { return nil }
            let glyphs = list == .mono ? mesh.mono : mesh.color
            return (glyphs.vertices.map { Vertex(position: SIMD3($0.x, $0.y, $0.z), texcoord: SIMD2($0.u, $0.v)) },
                    glyphs.indices)
        case .textBackground:
            let size = SIMD2(Float(text.layout.fboSize.x), Float(text.layout.fboSize.y))
            let corners: [SIMD2<Float>] = [SIMD2(0, 1), SIMD2(1, 1), SIMD2(0, 0), SIMD2(1, 0)]
            return (corners.map { Vertex(position: SIMD3($0 * size, 0), texcoord: SIMD2($0.x, 1 - $0.y)) },
                    [0, 2, 1, 1, 2, 3])
        default:
            return nil
        }
    }

    static func geometry<Index: FixedWidthInteger>(
        _ vertices: [Vertex], indices: [Index], inputs: [WPEStageReflection.StageAttribute], device: MTLDevice
    ) -> (vertices: MTLBuffer, indices: MTLBuffer, indexCount: Int)? {
        guard let vertexBuffer = vertexBuffer(vertices, inputs: inputs, device: device),
              let indexBuffer = device.makeBuffer(bytes: indices, length: indices.count * MemoryLayout<Index>.stride,
                                                  options: .storageModeShared)
        else { return nil }
        return (vertexBuffer, indexBuffer, indices.count)
    }

    /// The vertices packed as the vertex reflection lists its inputs; BLENDINDICES stay integers.
    private static func vertexBuffer(_ vertices: [Vertex], inputs: [WPEStageReflection.StageAttribute],
                                     device: MTLDevice) -> MTLBuffer? {
        let layout = inputs.sorted { $0.index < $1.index }
            .map { (source: VertexSource(name: $0.name.lowercased()), columns: min($0.columns, 4)) }
        let wordCount = vertices.count * layout.reduce(0) { $0 + $1.columns }
        // An input-less vertex stage still gets a buffer at the MSC vertex bind point.
        let length = max(16, wordCount * MemoryLayout<UInt32>.stride)
        guard let buffer = device.makeBuffer(length: length, options: .storageModeShared) else { return nil }
        let words = buffer.contents().bindMemory(to: UInt32.self, capacity: length / MemoryLayout<UInt32>.stride)
        var cursor = 0
        for vertex in vertices {
            for (source, columns) in layout {
                let value: SIMD4<UInt32> = switch source {
                case .position: unsafeBitCast(SIMD4(vertex.position, 1), to: SIMD4<UInt32>.self)
                case .texcoord0: unsafeBitCast(SIMD4(lowHalf: vertex.texcoord, highHalf: .zero), to: SIMD4<UInt32>.self)
                case .normal: unsafeBitCast(SIMD4(vertex.normal, 0), to: SIMD4<UInt32>.self)
                case .tangent: unsafeBitCast(vertex.tangent, to: SIMD4<UInt32>.self)
                case .texcoord1: unsafeBitCast(SIMD4(lowHalf: vertex.texcoord1, highHalf: .zero), to: SIMD4<UInt32>.self)
                case .blendWeights: unsafeBitCast(vertex.blendWeights, to: SIMD4<UInt32>.self)
                case .color: unsafeBitCast(SIMD4<Float>(repeating: 1), to: SIMD4<UInt32>.self)
                case .blendIndices: vertex.blendIndices
                case .zero: .zero
                }
                for column in 0 ..< columns {
                    words[cursor + column] = value[column]
                }
                cursor += columns
            }
        }
        return buffer
    }

    private enum VertexSource {
        case position, texcoord0, texcoord1, normal, tangent, blendWeights, color, blendIndices, zero

        init(name: String) {
            self = if name.hasPrefix("blendindices") {
                .blendIndices
            } else if name.hasPrefix("position") {
                .position
            } else if name == "texcoord0" {
                .texcoord0
            } else if name == "texcoord1" {
                .texcoord1
            } else if name.hasPrefix("normal") {
                .normal
            } else if name.hasPrefix("tangent") {
                .tangent
            } else if name.hasPrefix("blendweight") {
                .blendWeights
            } else if name.hasPrefix("color") {
                .color
            } else {
                .zero
            }
        }
    }
}
#endif
