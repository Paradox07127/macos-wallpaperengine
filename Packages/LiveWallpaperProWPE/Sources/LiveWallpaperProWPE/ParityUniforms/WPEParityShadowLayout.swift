import simd

public enum WPEParityShadowQuality {
    /// Shadow map edge in texels (14025d3e0.c:8-17).
    static func mapSize(_ quality: Int32) -> Int {
        switch quality {
        case 3: 512
        case 4: 1024
        default: 256
        }
    }
}

public struct WPEParityShadowLayout: Sendable, Equatable {
    public struct Viewport: Sendable, Equatable {
        public var x: Int
        public var y: Int
        public var width: Int
        public var height: Int
    }

    /// A viewport and its g_ViewportViewProjectionMatrices slot, depth bias already applied.
    public struct Draw: Sendable, Equatable {
        public var viewport: Viewport
        public var viewProjection: simd_float4x4
    }

    public struct Entry: Sendable, Equatable {
        public var caster: WPEParityUniformLights.ShadowCaster
        public var slot: Int
        public var size: Int
        /// Top-left texel in the atlas.
        public var origin: SIMD2<Int>
        public var projection: simd_float4x4
        /// P · V; for a point light this is P alone (the face views live in `draws`).
        public var viewProjection: simd_float4x4
        /// (x / W, y / H, s / W, s / H) of the atlas size.
        public var rect: SIMD4<Float>
        public var draws: [Draw]
    }

    /// `_rt_shadowAtlas` size; .zero before any entry was ever placed.
    public var atlasSize: SIMD2<Int>
    public var entries: [Entry] = []
    /// Viewport passes of at most six draws, in submission order.
    public var batches: [[Draw]] = []

    /// `forward` is render context +0x160 and `eye` +0x68; `previousAtlasSize` is last frame's `atlasSize`, since
    /// the atlas only grows (140190c80.c:1533-1549).
    public init(casters: [WPEParityUniformLights.ShadowCaster], transforms: WPEParityLayerTransformSet,
                state: WPEParitySceneState?, quality: Int32, eye: SIMD3<Float>, forward: SIMD3<Float>,
                orthographic: Bool, previousAtlasSize: SIMD2<Int>? = nil) {
        atlasSize = previousAtlasSize ?? .zero
        let size = WPEParityShadowQuality.mapSize(quality)
        for caster in casters {
            let light = caster.light
            func scalar(_ name: String, _ fallback: Double) -> Float {
                if case let .vector(value)? = state?.scriptField(name, of: light.id) {
                    return value.x
                }
                return Float(fallback)
            }
            let world = transforms.world(light.id)
            let radius = scalar("radius", light.radius)
            func entry(_ slot: Int, _ projection: simd_float4x4, _ view: simd_float4x4) -> Entry {
                Entry(caster: caster, slot: slot, size: size, origin: .zero,
                      projection: projection, viewProjection: projection * view, rect: .zero, draws: [])
            }
            switch caster.kind {
            case .point:
                // 14025d420.c:35-62.
                let projection = Self.pointProjection(radius: radius, lightSourceSize: light.lightSourceSize,
                                                      quality: quality, orthographic: orthographic)
                entries.append(Entry(caster: caster, slot: caster.slot, size: size, origin: .zero,
                                     projection: projection, viewProjection: projection, rect: .zero,
                                     draws: Self.pointFaces(projection, origin: Self.xyz(world.columns.3))))
            case .spot:
                // 14025d420.c:64-210: a view down the light's x axis, fov twice the outer cone.
                let spot = Self.spotProjection(world: world, radius: radius,
                                               outerCone: scalar("outercone", light.outerConeDegrees),
                                               orthographic: orthographic)
                entries.append(entry(caster.slot, spot.projection, spot.view))
            case .directional:
                let axis = Self.xyz(world.columns.0), up = Self.xyz(world.columns.1)
                let side = Self.xyz(world.columns.2)
                let distances = SIMD3<Float>(light.cascadeDistances)
                // 14025d370.c:9-19: (radius × 2, depth) per cascade.
                let cascades: [(Float, Float)] = [
                    (distances.x, distances.y * 4), (distances.y, distances.y * 4),
                    (distances.z, max(distances.z * 1.5, distances.y * 4)),
                ]
                let unitAxis = simd_normalize(axis)
                for (cascade, (extent, depth)) in cascades.enumerated() {
                    let half = extent * 0.5
                    // 140190c80.c:938-967: the camera forward with half its light-axis component removed.
                    let bent = forward - unitAxis * (simd_dot(forward, unitAxis) * 0.5)
                    var centre = SIMD3(eye.x + bent.x * half, eye.y + bent.y * half,
                                       orthographic ? 0 : eye.z + bent.z * half)
                    // 140190c80.c:983-992 with elided arguments; assumed snapping to one shadow texel.
                    let texel = 2 * half / Float(size)
                    let alongUp = simd_dot(up, centre), alongSide = simd_dot(side, centre)
                    centre -= up * alongUp.truncatingRemainder(dividingBy: texel)
                    centre -= side * alongSide.truncatingRemainder(dividingBy: texel)
                    let view = Self.view(right: simd_normalize(side), up: simd_normalize(up), back: -unitAxis,
                                         origin: centre)
                    let projection = WPEParityCamera.ortho(left: -half, right: half, bottom: -half, top: half,
                                                           near: -depth / 2, far: depth / 2)
                    entries.append(entry(3 * caster.slot + cascade, projection, view))
                }
            }
        }
        guard !entries.isEmpty else { return }
        let needed = Self.pack(&entries)
        if let previousAtlasSize, previousAtlasSize.x >= needed.x, previousAtlasSize.y >= needed.y {
            atlasSize = previousAtlasSize
        } else {
            atlasSize = needed
        }
        var staged: [Draw] = []
        for index in entries.indices {
            let entry = entries[index]
            let rect = SIMD4(Float(entry.origin.x) / Float(atlasSize.x), Float(entry.origin.y) / Float(atlasSize.y),
                             Float(entry.size) / Float(atlasSize.x), Float(entry.size) / Float(atlasSize.y))
            entries[index].rect = rect
            if entry.caster.kind == .point {
                let half = entry.size / 2, third = entry.size / 3
                for face in entries[index].draws.indices {
                    entries[index].draws[face].viewport = Viewport(x: entry.origin.x + face % 2 * half,
                                                                   y: entry.origin.y + face / 2 * third,
                                                                   width: half, height: third)
                }
                batches.append(entries[index].draws)
                // The six faces overwrite the staging slots without flushing what was staged (140190c80.c:2183-2225).
                staged = Array(entries[index].draws.prefix(staged.count))
            } else {
                var biased = entry.viewProjection
                biased.columns.3.z -= 0.0005
                let draw = Draw(viewport: Viewport(x: entry.origin.x, y: entry.origin.y, width: entry.size,
                                                   height: entry.size), viewProjection: biased)
                entries[index].draws = [draw]
                if staged.count == 6 {
                    batches.append(staged)
                    staged = []
                }
                staged.append(draw)
            }
        }
        if !staged.isEmpty {
            batches.append(staged)
        }
    }

    private static func xyz(_ column: SIMD4<Float>) -> SIMD3<Float> {
        SIMD3(column.x, column.y, column.z)
    }

    static func pointProjection(radius: Float, lightSourceSize: Double, quality: Int32,
                                orthographic: Bool) -> simd_float4x4 {
        let fov: Float = quality <= 2 ? 94 : quality == 3 ? 92 : 91.2
        let near = orthographic ? 1 : max(0.05, Float(lightSourceSize))
        return WPEParityCamera.perspective(fovY: fov * 0.017453292, aspect: 1, near: near, far: max(radius, near + 0.01))
    }

    static func spotProjection(world: simd_float4x4, radius: Float, outerCone: Float,
                               orthographic: Bool) -> (projection: simd_float4x4, view: simd_float4x4) {
        let unit = { (v: SIMD3<Float>) in
            v * WPEParityUniformMatrices.fastInverseSquareRoot(simd_length_squared(v))
        }
        let view = view(right: unit(xyz(world.columns.2)), up: unit(xyz(world.columns.1)),
                        back: unit(-xyz(world.columns.0)), origin: xyz(world.columns.3))
        let near: Float = orthographic ? 1 : 0.05
        let projection = WPEParityCamera.perspective(fovY: (outerCone + outerCone) * 0.017453292, aspect: 1,
                                                     near: near, far: max(radius, near + 0.01))
        return (projection, view)
    }

    private static func view(right: SIMD3<Float>, up: SIMD3<Float>, back: SIMD3<Float>, origin: SIMD3<Float>)
        -> simd_float4x4 {
        simd_float4x4(rows: [
            SIMD4(right, -simd_dot(right, origin)), SIMD4(up, -simd_dot(up, origin)),
            SIMD4(back, -simd_dot(back, origin)), SIMD4(0, 0, 0, 1),
        ])
    }

    /// Face views are the transposed `viewMatrix` literals of CalculateProjectedCoordsPoint (common_pbr_2.h:167-235),
    /// in its viewport-offset order; P's m[3][2] is biased by 0.00333 (140190c80.c:1663).
    private static func pointFaces(_ projection: simd_float4x4, origin o: SIMD3<Float>) -> [Draw] {
        let faces: [[SIMD4<Float>]] = [
            [SIMD4(0, 0, -1, 0), SIMD4(0, 1, 0, 0), SIMD4(1, 0, 0, 0), SIMD4(-o.z, -o.y, o.x, 1)],
            [SIMD4(0, 0, 1, 0), SIMD4(0, 1, 0, 0), SIMD4(-1, 0, 0, 0), SIMD4(o.z, -o.y, -o.x, 1)],
            [SIMD4(1, 0, 0, 0), SIMD4(0, 0, -1, 0), SIMD4(0, 1, 0, 0), SIMD4(-o.x, -o.z, o.y, 1)],
            [SIMD4(1, 0, 0, 0), SIMD4(0, 0, 1, 0), SIMD4(0, -1, 0, 0), SIMD4(-o.x, o.z, -o.y, 1)],
            [SIMD4(-1, 0, 0, 0), SIMD4(0, 1, 0, 0), SIMD4(0, 0, -1, 0), SIMD4(o.x, -o.y, o.z, 1)],
            [SIMD4(1, 0, 0, 0), SIMD4(0, 1, 0, 0), SIMD4(0, 0, 1, 0), SIMD4(-o.x, -o.y, -o.z, 1)],
        ]
        var biased = projection
        biased.columns.3.z -= 0.00333
        return faces.map {
            Draw(viewport: Viewport(x: 0, y: 0, width: 0, height: 0),
                 viewProjection: biased * simd_float4x4(columns: ($0[0], $0[1], $0[2], $0[3])))
        }
    }

    /// 140190c80.c:1417-1532: shelf nodes (x0, x1, y, top) from one 0x2000-wide node, entries in order. A node too
    /// narrow appends a full-width node at its raised top. Returns (max(2, max x + s), max(2, max y + s)).
    private static func pack(_ entries: inout [Entry]) -> SIMD2<Int> {
        var nodes: [(x0: Int, x1: Int, y: Int, top: Int)] = [(0, 0x2000, 0, 0)]
        var extent = SIMD2(2, 2)
        for index in entries.indices {
            let size = entries[index].size
            var node = 0
            while node < nodes.count {
                let top = max(nodes[node].y + size, nodes[node].top)
                nodes[node].top = top
                let (x0, y) = (nodes[node].x0, nodes[node].y)
                if size <= nodes[node].x1 - x0 {
                    entries[index].origin = SIMD2(x0, y)
                    extent = simd_max(extent, SIMD2(x0 + size, y + size))
                    nodes[node].x0 = x0 + size
                    nodes.append((x0, x0 + size, y + size, top))
                    break
                }
                nodes.append((0, 0x2000, top, top))
                node += 1
            }
        }
        return extent
    }
}

extension Array {
    /// A write into a fixed native slot: gaps read as `zero`, slots at or past `capacity` are dropped.
    mutating func setSlot(_ index: Int, _ value: Element, capacity: Int, zero: Element) {
        guard index < capacity else { return }
        if count <= index {
            append(contentsOf: repeatElement(zero, count: index + 1 - count))
        }
        self[index] = value
    }
}
