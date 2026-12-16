import simd

public struct WPEParityTextPathInput: Hashable, Sendable {
    public var path: WPEParityPath
    public var mode: Int
    public var progress: Float
    public var alignStart: Bool
    public var alignEnd: Bool
    public var align: Bool
    public var padding: SIMD2<Float>

    public init(path: WPEParityPath, mode: Int, progress: Float = 1, alignStart: Bool = true, alignEnd: Bool = true,
                align: Bool = true, padding: SIMD2<Float> = .zero) {
        self.path = path
        self.mode = mode
        self.progress = progress
        self.alignStart = alignStart
        self.alignEnd = alignEnd
        self.align = align
        self.padding = padding
    }
}

public struct WPEParityTextPathGlyph: Hashable, Sendable {
    public var x0: Float
    public var x1: Float
    public var lineY: Float
}

public struct WPEParityTextPathRecords: Hashable, Sendable {
    public var glyphs: [WPEParityTextPathGlyph]
    public var textMin: Float
    public var textMax: Float
    public var baselineOffset: Float
}

public struct WPEParityTextPathPlacement: Hashable, Sendable {
    public var position: SIMD2<Float>
    public var rotation: SIMD2<Float>
}

public enum WPEParityTextPathLayout {
    public static func placements(_ records: WPEParityTextPathRecords,
                                  input: WPEParityTextPathInput) -> [WPEParityTextPathPlacement?] {
        let path = input.path
        let length = path.length
        let range = path.range(progress: input.progress, length: records.textMax - records.textMin,
                               alignStart: input.alignStart, alignEnd: input.alignEnd)
        let shown = length > 0 && (path.closed
            || !(!input.alignStart && input.progress <= 0 || !input.alignEnd && input.progress >= 1))
        let shift = range.start - records.textMin
        return records.glyphs.map { glyph in
            guard shown, glyph.x0 <= glyph.x1,
                  path.closed || !(glyph.x0 < -shift || glyph.x1 > length - range.end + records.textMax)
            else { return nil }
            let sample = path.sample(at: ((glyph.x0 + glyph.x1) * 0.5 + shift) / length, wrap: true)
            let normal = SIMD2(-sample.tangent.y, sample.tangent.x)
            return WPEParityTextPathPlacement(
                position: SIMD2(sample.position.x, sample.position.y) + normal * glyph.lineY,
                rotation: input.align ? SIMD2(sample.tangent.x, sample.tangent.y) : SIMD2(1, 0)
            )
        }
    }

    public static func boundingBox(_ path: WPEParityPath, radius: Float, padding: SIMD2<Float>) -> SIMD4<Float> {
        guard !path.samples.isEmpty else { return .zero }
        let points = path.samples.map { SIMD2($0.position.x, $0.position.y) }
        let low = points.reduce(SIMD2(repeating: Float.greatestFiniteMagnitude)) { simd_min($0, $1) }
        let high = points.reduce(SIMD2(repeating: -Float.greatestFiniteMagnitude)) { simd_max($0, $1) }
        let reach = SIMD2(repeating: radius) + simd_max(padding - radius, .zero)
        return SIMD4(lowHalf: low - reach, highHalf: high + reach)
    }

    static func radius(_ mesh: WPEParityTextMesh, records: WPEParityTextPathRecords) -> Float {
        var radius: Float = 0
        for list in [mesh.mono, mesh.color] {
            for (quad, record) in list.pathRecords.enumerated() {
                let glyph = records.glyphs[record]
                for vertex in list.vertices[quad * 4 ..< quad * 4 + 4] {
                    radius = max(radius, simd_length(local(vertex, glyph, baselineOffset: records.baselineOffset))
                        + abs(glyph.lineY))
                }
            }
        }
        return radius
    }

    private static func local(_ vertex: WPEParityTextVertex, _ glyph: WPEParityTextPathGlyph,
                              baselineOffset: Float) -> SIMD2<Float> {
        SIMD2(vertex.x - (glyph.x0 + glyph.x1) * 0.5, vertex.y - glyph.lineY + baselineOffset)
    }

    static func layout(_ mesh: inout WPEParityTextMesh, records: WPEParityTextPathRecords,
                       input: WPEParityTextPathInput) throws -> WPEParityTextLayout {
        let box = boundingBox(input.path, radius: radius(mesh, records: records), padding: input.padding)
        let extent = SIMD2(box.z - box.x, box.w - box.y)
        guard extent.x.isFinite, extent.y.isFinite else { throw WPEParityTextPreparationError.invalidLayoutExtent }
        let center = SIMD2((box.x + box.z) * 0.5, (box.y + box.w) * 0.5)
        let placements = placements(records, input: input)
        for list in [\WPEParityTextMesh.mono, \WPEParityTextMesh.color] {
            for (quad, record) in mesh[keyPath: list].pathRecords.enumerated() {
                for index in quad * 4 ..< quad * 4 + 4 {
                    var point = SIMD2<Float>.zero
                    if let placement = placements[record] {
                        let offset = local(mesh[keyPath: list].vertices[index], records.glyphs[record],
                                           baselineOffset: records.baselineOffset)
                        let rotation = placement.rotation
                        point = placement.position + SIMD2(rotation.x * offset.x - rotation.y * offset.y,
                                                           rotation.y * offset.x + rotation.x * offset.y)
                    }
                    mesh[keyPath: list].vertices[index].x = point.x - center.x
                    mesh[keyPath: list].vertices[index].y = point.y - center.y
                }
            }
        }
        let size = simd_max(extent, SIMD2(repeating: 2)).rounded(.up)
        (mesh.minX, mesh.maxX, mesh.bottom, mesh.top) = (size.x * -0.5, size.x * 0.5, size.y * -0.5, size.y * 0.5)
        let target = simd_min(size, SIMD2(repeating: 8192))
        return WPEParityTextLayout(mesh: mesh, blockOffset: center, fboSize: SIMD2(Int(target.x), Int(target.y)))
    }
}
