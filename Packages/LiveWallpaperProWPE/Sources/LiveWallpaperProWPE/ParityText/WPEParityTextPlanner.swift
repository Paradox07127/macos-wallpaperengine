/// Lays out text and packs glyphs through one atlas/ref owner: bitmap keys include point size, prepared distance
/// keys share the font (1401b0410.c:274-349). FreeType faces retain actual sizes and one serial owner.
public final class WPEParityTextPlanner {
    let fonts: WPEParityFontLibrary
    fileprivate struct HeldGlyphs {
        let atlas: String
        let chain: WPEParityFontLibrary.ChainKey?
        let mono: [UInt32]
        let color: [UInt32]
        let monoReset: UInt64
        let colorReset: UInt64?
        let colorScale: Int
    }

    /// Value state only. Atlas dictionaries, shelves, entries and pixel arrays are Swift COW values;
    /// the one font library/FT faces remain on this planner and never enter a prepared snapshot.
    fileprivate struct State {
        var atlases: [String: WPEParityGlyphAtlasInstance] = [:]
        var held: [String: HeldGlyphs] = [:]
    }

    private var state = State()
    #if DEBUG
    /// Failure-path injection only. The actual face stays owned here and the callback is used synchronously.
    var fieldForTesting: ((WPEParityFontFace, UInt32) -> WPEParityGlyphField?)?
    #endif

    /// One candidate value snapshot, not another atlas or font owner. Dropping it leaves the active layouts,
    /// references and pixels unchanged; the pipeline's prepared update guards which snapshot may be accepted.
    public struct PreparedPlan {
        public let layout: WPEParityTextLayout
        public let atlasKey: String
        fileprivate let state: State

        public var atlases: [String: WPEParityGlyphAtlasInstance] {
            state.atlases
        }
    }

    /// Keyed by the existing atlas instance key.
    public var atlases: [String: WPEParityGlyphAtlasInstance] {
        get { state.atlases }
        set { state.atlases = newValue }
    }

    public init(assets: WPEParityProgramAssets) {
        fonts = WPEParityFontLibrary(assets: assets)
    }

    /// The layout of `object` without packing its glyphs.
    public func layout(_ object: WPEParityTextObject, effectCount: Int,
                       glyphMode: WPEParityTextGlyphMode = .bitmap) throws -> WPEParityTextLayout {
        var input = object.layoutInput(effectCount: effectCount)
        input.glyphMode = glyphMode
        return try WPEParityTextLayoutEngine.layout(input, fonts: fonts)
    }

    /// Takes over `layout`, planned for `objectID` against `atlases`, whose glyph references it already holds.
    public func adopt(objectID: String, layout: WPEParityTextLayout, atlasKey: String) {
        Self.hold(objectID: objectID, mesh: layout.mesh, atlasKey: atlasKey, chain: nil, state: &state)
    }

    /// The layout of `object` with every quad's UVs taken from its atlas instance, and that instance's key. Glyphs
    /// already in the atlas are not rasterised again.
    public func plan(_ object: WPEParityTextObject, effectCount: Int) throws -> (layout: WPEParityTextLayout, atlasKey: String) {
        var next = state
        let result = try pack(object, layout: layout(object, effectCount: effectCount), glyphMode: .bitmap, state: &next)
        state = next
        fonts.removeChains(keeping: Set(state.held.values.compactMap(\.chain)))
        return result
    }

    /// Explicit preparation for a caller that will atomically admit the matching font PSO, constants and
    /// texture binding. The existing pipeline does not enable this merely because JSON requests MSDF.
    /// Unsupported COLOR scales/zero-area inputs fail without publishing previous reference/atlas changes.
    public func plan(_ object: WPEParityTextObject, effectCount: Int, glyphMode: WPEParityTextGlyphMode)
        throws -> (layout: WPEParityTextLayout, atlasKey: String) {
        try accept(prepare(object, effectCount: effectCount, glyphMode: glyphMode))
    }

    /// Stages through the very same layout and pack path, without publishing any atlas/ref mutation.
    /// FT metadata/scratch may be reused on this serial owner; no FT pointer is stored in the candidate.
    public func prepare(_ object: WPEParityTextObject, effectCount: Int,
                        glyphMode: WPEParityTextGlyphMode = .bitmap) throws -> PreparedPlan {
        try prepare(object, effectCount: effectCount, glyphMode: glyphMode, continuing: nil)
    }

    /// Continues the pipeline's ordered batch on `prepared`'s value state. No intermediate active accept.
    func prepare(_ object: WPEParityTextObject, effectCount: Int, glyphMode: WPEParityTextGlyphMode,
                 continuing prepared: PreparedPlan?) throws -> PreparedPlan {
        if glyphMode == .distanceField, !object.usesGlyphEffects {
            throw WPEParityTextPreparationError.distanceFieldNotRequested
        }
        if glyphMode == .distanceField,
           WPEParityTextDrawParameters(object: object, pointSize: object.pointSize) == nil {
            throw WPEParityTextPreparationError.nonfiniteDrawParameters
        }
        let layout = try layout(object, effectCount: effectCount, glyphMode: glyphMode)
        if glyphMode == .distanceField, let mesh = layout.mesh {
            let chain = fonts.chain(fontPath: object.font, pointSize: mesh.pointSize)
            for key in Set(mesh.mono.glyphKeys + mesh.color.glyphKeys) {
                let index = Int(key >> 24)
                // Product qualification currently covers one actual primary face, not mixed fallback groups.
                guard index == 0 else { throw WPEParityTextPreparationError.unqualifiedDistanceFieldGroup }
                guard index < chain.faces.count,
                      let glyph = chain.faces[index].layoutGlyph(key & 0xFFFFFF, mode: .distanceField),
                      !glyph.isColor || glyph.box.hasArea else {
                    throw WPEParityTextPreparationError.zeroAreaDistanceGlyph
                }
                guard glyph.isColor == mesh.color.glyphKeys.contains(key) else {
                    throw WPEParityTextPreparationError.distanceFieldGenerationFailed
                }
            }
        }
        var next = prepared?.state ?? state
        let result = try pack(object, layout: layout, glyphMode: glyphMode, state: &next)
        return PreparedPlan(layout: result.layout, atlasKey: result.atlasKey, state: next)
    }

    /// Publishes a plan staged against the current state. All fallible GPU preparation must precede this call.
    @discardableResult
    public func accept(_ prepared: PreparedPlan) -> (layout: WPEParityTextLayout, atlasKey: String) {
        state = prepared.state
        fonts.removeChains(keeping: Set(state.held.values.compactMap(\.chain)))
        return (prepared.layout, prepared.atlasKey)
    }

    private func pack(_ object: WPEParityTextObject, layout: WPEParityTextLayout,
                      glyphMode: WPEParityTextGlyphMode, state: inout State)
        throws -> (layout: WPEParityTextLayout, atlasKey: String) {
        var layout = layout
        let pointSize = layout.mesh?.pointSize ?? WPEParityFontLibrary.clampedPointSize(object.pointSize)
        let key = WPEParityGlyphAtlasInstance.key(fontPath: object.font, pointSize: pointSize, glyphMode: glyphMode)
        // Release against the stored instance before copying it. Releasing the dictionary after the copy would
        // be lost when the same-key instance is written back. Empty text must release its previous mesh too.
        let released = Self.release(objectID: object.id, state: &state)
        defer {
            if let released, state.atlases[released]?.glyphMode == .bitmap,
               !state.held.values.contains(where: { $0.atlas == released }) {
                state.atlases[released] = nil
            }
        }
        guard var mesh = layout.mesh else { return (layout, key) }
        let chain = fonts.chain(fontPath: object.font, pointSize: pointSize)
        if glyphMode == .distanceField {
            mesh.fieldPrimaryFaceIsColor = chain.faces.first?.isColorFace
        }
        var instance = state.atlases[key] ?? WPEParityGlyphAtlasInstance(fontPath: object.font, pointSize: pointSize,
                                                                         glyphMode: glyphMode)
        precondition(instance.glyphMode == glyphMode)
        let mono = try Self.pack(mesh.mono, .mono, chain: chain, into: &instance, field: glyphField)
        let color = try Self.pack(mesh.color, .color, chain: chain, into: &instance, field: glyphField)
        mesh.colorAtlasScale = glyphMode == .distanceField ? color.colorScale : nil
        mesh.mono.removeQuads(mono.skipped)
        mesh.color.removeQuads(color.skipped)
        mesh.mono.atlasResetGeneration = instance.mono.resetGeneration
        mesh.color.atlasResetGeneration = instance.colorGroups[color.colorScale ?? 1]?.resetGeneration
        state.atlases[key] = instance
        Self.hold(objectID: object.id, mesh: mesh, atlasKey: key,
                  chain: WPEParityFontLibrary.ChainKey(fontPath: object.font, pointSizeBits: chain.pointSize.bitPattern),
                  state: &state)

        Self.fillUVs(&mesh.mono, from: instance.mono)
        Self.fillUVs(&mesh.color, from: instance.colorGroups[color.colorScale ?? 1])
        layout.mesh = mesh
        return (layout, key)
    }

    private static func hold(objectID: String, mesh: WPEParityTextMesh?, atlasKey: String,
                             chain: WPEParityFontLibrary.ChainKey?, state: inout State) {
        state.held[objectID] = HeldGlyphs(atlas: atlasKey, chain: chain, mono: mesh?.mono.glyphKeys ?? [],
                                          color: mesh?.color.glyphKeys ?? [],
                                          monoReset: mesh?.mono.atlasResetGeneration
                                              ?? state.atlases[atlasKey]?.mono.resetGeneration ?? 0,
                                          colorReset: mesh?.color.atlasResetGeneration
                                              ?? state.atlases[atlasKey]?.colorGroups[mesh?.colorAtlasScale ?? 1]?.resetGeneration,
                                          colorScale: mesh?.colorAtlasScale ?? 1)
    }

    private static func release(objectID: String, state: inout State) -> String? {
        guard let previous = state.held.removeValue(forKey: objectID) else { return nil }
        if state.atlases[previous.atlas]?.mono.resetGeneration == previous.monoReset {
            state.atlases[previous.atlas]?.mono.release(previous.mono)
        }
        if state.atlases[previous.atlas]?.colorGroups[previous.colorScale]?.resetGeneration == previous.colorReset {
            state.atlases[previous.atlas]?.colorGroups[previous.colorScale]?.release(previous.color)
        }
        return previous.atlas
    }

    /// Re-reads UVs from active state, or from one prepared value snapshot for a staged shared-reader update.
    public func refreshUVs(_ layout: inout WPEParityTextLayout, atlasKey: String) {
        Self.refreshUVs(&layout, atlasKey: atlasKey, atlases: state.atlases)
    }

    func refreshUVs(_ layout: inout WPEParityTextLayout, atlasKey: String, prepared: PreparedPlan) {
        Self.refreshUVs(&layout, atlasKey: atlasKey, atlases: prepared.atlases)
    }

    private static func refreshUVs(_ layout: inout WPEParityTextLayout, atlasKey: String,
                                   atlases: [String: WPEParityGlyphAtlasInstance]) {
        guard var mesh = layout.mesh, let instance = atlases[atlasKey] else { return }
        fillUVs(&mesh.mono, from: instance.mono)
        fillUVs(&mesh.color, from: instance.colorGroups[mesh.colorAtlasScale ?? 1])
        layout.mesh = mesh
    }

    private func glyphField(_ face: WPEParityFontFace, _ glyph: UInt32) -> WPEParityGlyphField? {
        #if DEBUG
        if let fieldForTesting {
            return fieldForTesting(face, glyph)
        }
        #endif
        return face.glyphField(glyph)
    }

    /// Inserts the glyphs the atlas lacks. On a full atlas the first round resets it and repacks; the second skips
    /// the glyphs that still do not fit (1401b0410.c:933-940, :1095-1214). Bitmap retains that skip policy;
    /// prepared fields reject the whole Mac candidate on any missing output instead of publishing blank quads.
    private static func pack(_ glyphs: WPEParityTextGlyphMesh, _ list: WPEParityGlyphAtlasInstance.Atlas,
                             chain: WPEParityFontChain,
                             into instance: inout WPEParityGlyphAtlasInstance,
                             field: (WPEParityFontFace, UInt32) -> WPEParityGlyphField?)
        throws -> (skipped: Set<Int>, colorScale: Int?) {
        var skipped: Set<Int> = []
        var colorScale: Int? = list == .color
            ? (instance.glyphMode == .bitmap ? 1 : instance.colorScale(recordPointSize: chain.pointSize)) : nil
        let counts = glyphs.glyphKeys.reduce(into: [UInt32: Int]()) { $0[$1, default: 0] += 1 }
        for round in 0 ..< 2 {
            skipped = []
            var full = false
            // Protect the new mesh's existing glyphs before the first insert, and new glyphs immediately after
            // insertion. Otherwise a later glyph in this very mesh can evict one of its earlier glyphs.
            var protected: Set<UInt32> = []
            for (key, count) in counts where entry(key, in: list, colorScale: colorScale, instance: instance) != nil {
                retain(key, count: count, in: list, colorScale: colorScale, instance: &instance)
                protected.insert(key)
            }
            for (quad, key) in glyphs.glyphKeys.enumerated() {
                guard entry(key, in: list, colorScale: colorScale, instance: instance) == nil else { continue }
                let face = Int(key >> 24)
                guard face < chain.faces.count else {
                    if instance.glyphMode == .distanceField {
                        throw WPEParityTextPreparationError.distanceFieldGenerationFailed
                    }
                    skipped.insert(quad)
                    continue
                }
                let inserted: Bool
                if instance.glyphMode == .distanceField {
                    if list == .mono {
                        if chain.faces[face].layoutGlyph(key & 0xFFFFFF, mode: .distanceField)?.box.hasArea == false {
                            // Zero content extents plus the 24 px border; no field is generated (0x1401ae080.c:266-294, :585).
                            inserted = instance.mono.reserve(key: key, width: 24, height: 24) != nil
                        } else {
                            guard let generated = field(chain.faces[face], key & 0xFFFFFF), !generated.isColor else {
                                throw WPEParityTextPreparationError.distanceFieldGenerationFailed
                            }
                            inserted = instance.insertDistanceField(key: key, field: generated) != nil
                        }
                    } else {
                        let newlySelectedGroup = colorScale == nil
                        guard let generated = try chain.faces[face].colorGlyphField(key & 0xFFFFFF, companionScaleForBox: { box in
                            let scale = try instance.selectColorScale(recordPointSize: chain.pointSize, box: box)
                            colorScale = scale
                            return scale
                        }) else { throw WPEParityTextPreparationError.distanceFieldGenerationFailed }
                        // A newly selected record may share a group whose entries predate this mesh.
                        // Protect them once before any insertion can evict one of this mesh's later glyphs.
                        if newlySelectedGroup {
                            for (key, count) in counts where !protected.contains(key)
                                && entry(key, in: list, colorScale: colorScale, instance: instance) != nil {
                                retain(key, count: count, in: list, colorScale: colorScale, instance: &instance)
                                protected.insert(key)
                            }
                        }
                        inserted = instance.insertColorField(key: key, field: generated) != nil
                    }
                } else {
                    guard let bitmap = chain.faces[face].rasterize(key & 0xFFFFFF),
                          (bitmap.pixelMode == .bgra) == (list == .color) else {
                        skipped.insert(quad)
                        continue
                    }
                    inserted = instance.insert(key: key, bitmap: bitmap) != nil
                }
                if !inserted {
                    skipped.insert(quad)
                    if round == 0 {
                        full = true
                        break
                    }
                } else {
                    if protected.insert(key).inserted {
                        retain(key, count: counts[key] ?? 1, in: list, colorScale: colorScale, instance: &instance)
                    }
                }
            }
            guard full else { break }
            if list == .mono {
                instance.mono.reset()
            } else {
                if let colorScale {
                    instance.colorGroups[colorScale]?.reset()
                }
            }
        }
        if instance.glyphMode == .distanceField, !skipped.isEmpty {
            throw WPEParityTextPreparationError.distanceFieldAtlasAdmissionFailed
        }
        return (skipped, colorScale)
    }

    private static func entry(_ key: UInt32, in list: WPEParityGlyphAtlasInstance.Atlas,
                              colorScale: Int?,
                              instance: WPEParityGlyphAtlasInstance) -> WPEParityGlyphAtlasEntry? {
        if list == .mono {
            return instance.mono.entry(forKey: key)
        }
        guard let colorScale else { return nil }
        return instance.colorGroups[colorScale]?.entry(forKey: key)
    }

    private static func retain(_ key: UInt32, count: Int, in list: WPEParityGlyphAtlasInstance.Atlas,
                               colorScale: Int?,
                               instance: inout WPEParityGlyphAtlasInstance) {
        if list == .mono {
            instance.mono.retain(repeatElement(key, count: count))
        } else if let colorScale {
            instance.colorGroups[colorScale]?.retain(repeatElement(key, count: count))
        }
    }

    /// v0 top left, v1 top right, v2 bottom left, v3 bottom right (1401b0410.c:579-638).
    private static func fillUVs(_ glyphs: inout WPEParityTextGlyphMesh, from atlas: WPEParityGlyphAtlas?) {
        for (quad, key) in glyphs.glyphKeys.enumerated() {
            guard let uv = atlas?.entry(forKey: key)?.uv else { continue }
            let base = quad * 4
            (glyphs.vertices[base].u, glyphs.vertices[base].v) = (uv.x, uv.y)
            (glyphs.vertices[base + 1].u, glyphs.vertices[base + 1].v) = (uv.z, uv.y)
            (glyphs.vertices[base + 2].u, glyphs.vertices[base + 2].v) = (uv.x, uv.w)
            (glyphs.vertices[base + 3].u, glyphs.vertices[base + 3].v) = (uv.z, uv.w)
        }
    }
}

private extension WPEParityGlyphBox {
    var hasArea: Bool {
        xMax > xMin && yMax > yMin
    }
}

private extension WPEParityTextGlyphMesh {
    mutating func removeQuads(_ quads: Set<Int>) {
        guard !quads.isEmpty else { return }
        let kept = glyphKeys.indices.filter { !quads.contains($0) }
        let base = kept.indices.map { UInt16(truncatingIfNeeded: $0 * 4) }
        vertices = kept.flatMap { vertices[$0 * 4 ..< $0 * 4 + 4] }
        indices = base.flatMap { [$0, $0 | 2, $0 | 1, $0 | 1, $0 | 2, $0 | 3] }
        pathRecords = pathRecords.isEmpty ? [] : kept.map { pathRecords[$0] }
        glyphKeys = kept.map { glyphKeys[$0] }
    }
}
