import simd

public struct WPEParityLightConfig: Sendable, Equatable {
    public var directional: Int32 = 0
    public var directionalShadow: Int32 = 0

    public init(general: WPESceneJSONValue?, shadowQuality: Int32 = 0) {
        let config = general?["lightconfig"]
        func count(_ key: String, _ limit: Int64) -> Int32 {
            guard case let .number(value)? = config?[key], value >= 0,
                  value <= Double(UInt32.max), value.rounded(.towardZero) == value else { return 0 }
            return Int32(min(Int64(value), limit))
        }
        directional = count("directional", 15)
        if shadowQuality != 0 {
            directionalShadow = count("directionalshadow", 1)
        }
    }

    public func apply(to flags: inout WPEEngineComboFlags) {
        flags.directionalLights = directional
        flags.directionalShadowLights = directionalShadow
    }
}

public struct WPEParityUniformLights: Sendable, Equatable {
    public struct ClusterView: Sendable, Equatable {
        public var viewProjection: simd_float4x4
        public var depthRange: SIMD2<Float>?
        public var viewport: SIMD2<Int>

        public init(viewProjection: simd_float4x4, depthRange: SIMD2<Float>?, viewport: SIMD2<Int>) {
            self.viewProjection = viewProjection
            self.depthRange = depthRange
            self.viewport = viewport
        }

        public init(camera: WPEParityCamera) {
            self.init(viewProjection: camera.projection * camera.view,
                      depthRange: camera.scenePerspective.map { SIMD2($0.near, $0.far) },
                      viewport: SIMD2(Int(camera.renderTargetSize.x), Int(camera.renderTargetSize.y)))
        }
    }

    public struct ClusterData: Sendable, Equatable {
        struct Bounds: Sendable, Equatable {
            var x: Range<Int>
            var y: Range<Int>
            var z: Range<Int>
        }

        var grid: SIMD2<Int> = .zero
        var bounds: [Bounds] = []
        var cells: [UInt32] = []
        public private(set) var count = 0

        init() {}

        init(grid: SIMD2<Int>, slices: Int, bounds: [Bounds], pointSpot: Int) {
            var cells = [UInt32](repeating: 0, count: grid.x * grid.y * slices)
            for (index, range) in bounds.enumerated() {
                Self.forEachCell(range, grid: grid) { cell in
                    if (cells[cell] & 0xFF) + (cells[cell] >> 8) < 16 {
                        cells[cell] += index < pointSpot ? 1 : 0x100
                    }
                }
            }
            self.grid = grid
            self.bounds = bounds
            self.cells = cells
            count = cells.reduce(cells.count) { $0 + Int($1 & 0xFF) + Int($1 >> 8) }
        }

        public func fill(_ words: UnsafeMutableBufferPointer<UInt32>, cursors: inout [UInt32]) {
            cursors.removeAll(keepingCapacity: true)
            var offset = UInt32(cells.count)
            for (cell, packed) in cells.enumerated() {
                words[cell] = ((packed >> 8) << 6 | packed & 0xFF) << 20 | offset
                cursors.append(offset)
                offset += (packed & 0xFF) + (packed >> 8)
            }
            for (index, range) in bounds.enumerated() {
                Self.forEachCell(range, grid: grid) { cell in
                    let header = words[cell]
                    if cursors[cell] < (header >> 20 & 0x3F) + (header >> 26) + (header & 0xFFFFF) {
                        words[Int(cursors[cell])] = UInt32(index)
                        cursors[cell] += 1
                    }
                }
            }
        }

        private static func forEachCell(_ range: Bounds, grid: SIMD2<Int>, _ body: (Int) -> Void) {
            for z in range.z {
                for y in range.y {
                    for x in range.x {
                        body(x + (z * grid.y + y) * grid.x)
                    }
                }
            }
        }
    }

    public struct ShadowCaster: Sendable, Equatable {
        public enum Kind: Sendable, Equatable {
            case point, spot, directional
        }

        public var light: WPESceneLightObject
        public var kind: Kind
        public var slot: Int
        public var index: Int
    }

    public var ambient: SIMD3<Float>
    public var skylight: SIMD3<Float>
    public var clusterOrigin: [SIMD4<Float>] = []
    public var clusterColor: [SIMD4<Float>] = []
    public var clusterDirection: [SIMD4<Float>] = []
    public var clusterExtra: [SIMD4<Float>] = []
    public var clusterProjection: [simd_float4x4] = []
    public var clusterProjectionTransform: [SIMD4<Float>] = []
    public var clusterPointProjection: [SIMD4<Float>] = []
    public var counts: SIMD4<Float> = .zero
    public var viewProjection = simd_float4x4()
    public var gridParams: SIMD4<Float> = .zero
    public var zParams: SIMD4<Float> = .zero
    public var directionalColor: [SIMD4<Float>] = []
    public var directionalDirection: [SIMD3<Float>] = []
    public var shadowProjection: [simd_float4x4] = []
    public var shadowProjectionTransform: [SIMD4<Float>] = []
    public var shadowParams: [SIMD4<Float>] = []
    public var shadowAtlasTexel: SIMD4<Float>?
    public var clusterData = ClusterData()
    public var shadowCasters: [ShadowCaster] = []
    public var cookieLight: String?
    public var legacyPosition = Array(repeating: SIMD3<Float>(0, 100, 0), count: 4)
    public var legacyColorRadius = Array(repeating: SIMD4<Float>(0, 0, 0, 1), count: 4)

    public init(ambient: SIMD3<Float>, skylight: SIMD3<Float>) {
        self.ambient = ambient
        self.skylight = skylight
    }

    public init(document: WPESceneDocument) {
        func color(_ name: String) -> SIMD3<Float> {
            let raw = document.resolvedGeneralJSON[name]
            let value = raw?["value"] ?? raw
            // 140199780 binds both colours to 1a4230; do not use the generic vector parser here.
            switch value {
            case let .number(number)?: return SIMD3(repeating: Float(number))
            case let .string(text)?: return WPEParityNumericConversion.asciiSpaceVector3(text)
            default: return .zero
            }
        }
        // 140186c90 initializes absent ambient/skylight to zero. The generic parser's legacy white fallback must
        // not create light in parity scenes.
        self.init(ambient: color("ambientcolor"), skylight: color("skylightcolor"))
    }

    /// Rebuilds from one live state snapshot. Ancestor visibility, light fields and general colours are consumed
    /// together, so rebuilding moving lights cannot restore static ambient/skylight over a script write.
    public init(document: WPESceneDocument, transforms: WPEParityLayerTransformSet, state: WPEParitySceneState?,
                shadowQuality: Int32 = 0, view: ClusterView) {
        self.init(document: document)
        for (name, keyPath) in [("ambientcolor", \Self.ambient), ("skylightcolor", \Self.skylight)] {
            if case let .vector(value)? = state?.scriptField(name, of: "") {
                self[keyPath: keyPath] = SIMD3(value.x, value.y, value.z)
            }
        }
        viewProjection = view.viewProjection
        let (width, height) = (view.viewport.x, view.viewport.y)
        guard max(width, height) > 0 else { return }
        let grid = width < height
            ? SIMD2(min(max((height / 2 + width * 24) / height, 1), 24), 24)
            : SIMD2(24, min(max((width / 2 + height * 24) / width, 1), 24))
        let slices = view.depthRange == nil ? 1 : 8
        gridParams = SIMD4(Float(grid.x), Float(grid.y), Float(width), Float(height))
        var near: Float = 1e-6
        if let range = view.depthRange {
            near = max(range.x, 1e-6)
            let far = near + near <= range.y ? range.y : near + near
            let scale = Float(slices) / log(far / near)
            zParams = SIMD4(scale, -log(near) * scale, 7, 0)
        }
        let rows = view.viewProjection.transpose
        let axisX = simd_length(Self.xyz(rows.columns.0)), axisY = simd_length(Self.xyz(rows.columns.1))
        let axisW = simd_length(Self.xyz(rows.columns.3))
        if axisW == 0 {
            near = 1e-6
        }
        func cells(_ center: SIMD3<Float>, _ radius: Float) -> ClusterData.Bounds? {
            let position = SIMD4(center, 1)
            let w = simd_dot(rows.columns.3, position)
            guard near < radius * axisW + w else { return nil }
            let wMin = max(w - radius * axisW, near), wMax = max(radius * axisW + w, near)
            let clipX = simd_dot(rows.columns.0, position), clipY = simd_dot(rows.columns.1, position)
            let uNear = clipX / wMin * 0.5 + 0.5 - radius * axisX / wMin * 0.5
            let uFar = clipX / wMax * 0.5 + 0.5 - radius * axisX / wMax * 0.5
            let uMin = uNear <= uFar ? uNear : uFar
            let uMax = max(clipX / wMax * 0.5 + 0.5 + radius * axisX / wMax * 0.5,
                           clipX / wMin * 0.5 + 0.5 + radius * axisX / wMin * 0.5)
            let vNear = clipY / wMin * -0.5 + 0.5 - radius * axisY / wMin * 0.5
            let vFar = clipY / wMax * -0.5 + 0.5 - radius * axisY / wMax * 0.5
            let vMin = vNear <= vFar ? vNear : vFar
            let vMax = max(clipY / wMax * -0.5 + 0.5 + radius * axisY / wMax * 0.5,
                           clipY / wMin * -0.5 + 0.5 + radius * axisY / wMin * 0.5)
            guard uMax >= 0, uMin <= 1, vMax >= 0, vMin <= 1 else { return nil }
            func tile(_ value: Float, _ count: Int) -> Int {
                let scaled = Float(count) * value, last = Float(count - 1)
                let clamped = last <= scaled ? last : scaled
                return clamped >= 0 ? Int(clamped) : 0
            }
            func slice(_ w: Float) -> Int {
                let value = log(w) * zParams.x + zParams.y
                return min(max(value >= -2_147_483_648 && value < 2_147_483_648 ? Int(value) : 0, 0), slices - 1)
            }
            func span(_ lower: Int, _ upper: Int) -> Range<Int> {
                lower ..< max(lower, upper + 1)
            }
            return ClusterData.Bounds(x: span(tile(uMin, grid.x), tile(uMax, grid.x)),
                                      y: span(tile(vMin, grid.y), tile(vMax, grid.y)),
                                      z: slices == 1 ? 0 ..< 1 : span(slice(wMin), slice(wMax)))
        }

        let visible = document.lightObjects.filter { state?.isVisible($0.id) ?? $0.visible }
        func scalar(_ name: String, _ light: WPESceneLightObject, _ fallback: Double) -> Float {
            if case let .vector(value)? = state?.scriptField(name, of: light.id) {
                return value.x
            }
            return Float(fallback)
        }
        func penumbra(_ light: WPESceneLightObject) -> Float {
            scalar("penumbra", light, light.penumbra) * 0.7 * (light.type == .point ? 0.5 : 1)
        }
        func color(_ light: WPESceneLightObject) -> SIMD3<Float> {
            (state?.object(light.id)?.color ?? SIMD3<Float>(light.color)) * scalar("intensity", light, light.intensity)
        }
        let legacyTypes: [WPESceneLightType] = [.unknown("point"), .unknown("spot"), .unknown("directional")]
        for (index, light) in visible.filter({ legacyTypes.contains($0.type) }).enumerated() {
            let slot = index < 4 ? index : 0
            legacyPosition[slot] = Self.xyz(transforms.world(light.id).columns.3)
            legacyColorRadius[slot] = SIMD4(color(light), scalar("radius", light, light.radius))
        }
        let degrees: Float = 0.017453292
        var bounds: [ClusterData.Bounds] = []
        var budget = shadowQuality != 0 ? 3 : 0
        var slots = 0
        for light in visible where light.type == .point || light.type == .spot {
            guard bounds.count < 256 else { break }
            let world = transforms.world(light.id)
            let origin = Self.xyz(world.columns.3)
            let radius = scalar("radius", light, light.radius)
            let axis = simd_normalize(Self.xyz(world.columns.0))
            let outer = scalar("outercone", light, light.outerConeDegrees)
            var (center, extent) = (origin, radius)
            if light.type == .spot, outer < 90 {
                let angle = outer * degrees
                if Float(bitPattern: 0x3F49_0FDB) <= angle {
                    (center, extent) = (origin + axis * (cos(angle) * radius), sin(angle) * radius)
                } else {
                    let half = radius / (cos(angle) + cos(angle))
                    (center, extent) = (origin + axis * half, half)
                }
            }
            guard let range = cells(center, extent) else { continue }
            let index = bounds.count
            bounds.append(range)
            clusterColor.append(SIMD4(color(light), scalar("exponent", light, light.exponent)))
            clusterOrigin.append(SIMD4(origin, radius))
            let casts = budget > 0 && light.castShadow
            let cookie = if case let .vector(value)? = state?.scriptField("usecookie", of: light.id) {
                light.type == .spot && value.x != 0
            } else {
                light.type == .spot && light.useCookie
            }
            if cookie {
                cookieLight = light.id
            }
            let slot = (casts || cookie) && slots <= 15 ? slots : nil
            var flags = 0
            if light.type == .spot {
                let cosine = cos(outer * degrees)
                let cotangent = cosine / max(1 - cosine * cosine, 1e-6).squareRoot() / Float(bitPattern: 0x3FDD_B3D7)
                let spread = min(max(cotangent, 0), 1) * penumbra(light)
                if let slot {
                    let spot = WPEParityShadowLayout.spotProjection(world: world, radius: radius, outerCone: outer,
                                                                    orthographic: view.depthRange == nil)
                    clusterProjection.setSlot(slot, spot.projection * spot.view, capacity: 16, zero: simd_float4x4())
                    flags = 4 | (cookie ? 2 : 0) | (casts ? 1 : 0)
                    if casts {
                        shadowCasters.append(ShadowCaster(light: light, kind: .spot, slot: slot, index: index))
                    }
                }
                if slot != nil, cookie {
                    clusterDirection.append(SIMD4(axis, 0))
                    clusterExtra.append(SIMD4(1, 0, 0, spread))
                } else {
                    let inner = cos(scalar("innercone", light, light.innerConeDegrees) * degrees)
                    let scale = 1 / max(inner - cosine, 0.001)
                    clusterDirection.append(SIMD4(axis, scale))
                    clusterExtra.append(SIMD4(-cosine * scale, 0, 0, spread))
                }
            } else {
                clusterDirection.append(.zero)
                clusterExtra.append(SIMD4(1, 0, 0, penumbra(light)))
                if let slot {
                    flags = 1
                    shadowCasters.append(ShadowCaster(light: light, kind: .point, slot: slot, index: index))
                }
            }
            if let slot {
                budget -= casts ? 1 : 0
                slots += 1
                clusterExtra[index].z = Float(slot)
            }
            clusterExtra[index].y = Float(flags)
        }
        let pointSpot = bounds.count
        for light in visible where light.type == .tube {
            guard bounds.count < 256 else { break }
            let world = transforms.world(light.id)
            // 140190c80.c:832–893: the second endpoint is W · (controlpoint, 1), not an axis or direction.
            let point: SIMD3<Float> = if case let .vector(value)? = state?.scriptField("controlpoint", of: light.id) {
                SIMD3(value.x, value.y, value.z)
            } else if let values = light.fieldBindings["controlpoint"]?.resolvedValue?.vectorValue {
                SIMD3(values.indices.contains(0) ? Float(values[0]) : 0,
                      values.indices.contains(1) ? Float(values[1]) : 0,
                      values.indices.contains(2) ? Float(values[2]) : 0)
            } else if let value = light.fieldBindings["controlpoint"]?.resolvedValue?.numberValue {
                SIMD3(repeating: Float(value))
            } else {
                SIMD3(2, 0, 0)
            }
            let origin = Self.xyz(world.columns.3)
            let end = Self.xyz(world * SIMD4(point, 1))
            let radius = scalar("radius", light, light.radius)
            guard let range = cells((end + origin) * 0.5, simd_length(end - origin) * 0.5 + radius) else { continue }
            bounds.append(range)
            clusterColor.append(SIMD4(color(light), scalar("exponent", light, light.exponent)))
            clusterOrigin.append(SIMD4(origin, radius))
            clusterDirection.append(SIMD4(end, 0))
            clusterExtra.append(SIMD4(1, 0, 0, 0))
        }
        counts = SIMD4(Float(pointSpot), Float(bounds.count - pointSpot), Float(slots), 0)
        clusterData = ClusterData(grid: grid, slices: slices, bounds: bounds, pointSpot: pointSpot)

        let config = WPEParityLightConfig(general: document.resolvedGeneralJSON, shadowQuality: shadowQuality)
        let directional = Int(config.directional)
        let directionalShadow = shadowQuality != 0 ? min(Int(config.directionalShadow), directional) : 0
        directionalColor = Array(repeating: .zero, count: directional)
        directionalDirection = Array(repeating: SIMD3(0, 1, 0), count: directional)
        var shadowed = 0, plain = directionalShadow
        for light in visible where light.type == .directional {
            guard shadowed + plain - directionalShadow < directional else { break }
            let casts = shadowQuality != 0 && light.castShadow && directionalShadow != 0
            guard casts ? shadowed < directionalShadow : plain < directional else { continue }
            let slot = casts ? shadowed : plain
            directionalColor[slot] = SIMD4(color(light), 0)
            directionalDirection[slot] = -Self.xyz(transforms.world(light.id).columns.0)
            if casts {
                let distances = SIMD3<Float>(light.cascadeDistances)
                let ratios = [distances.y * 4 / distances.x, 4, max(distances.z * 1.5, distances.y * 4) / distances.z]
                shadowParams += ratios.map { SIMD4(penumbra(light), $0, 0, 0) }
                shadowCasters.append(ShadowCaster(light: light, kind: .directional, slot: shadowed, index: slot))
                shadowed += 1
            } else {
                plain += 1
            }
        }
    }

    public mutating func apply(_ shadows: WPEParityShadowLayout) {
        for entry in shadows.entries {
            let projection = entry.projection
            let depth = SIMD4(projection.columns.2.z, projection.columns.3.z, projection.columns.2.w, projection.columns.3.w)
            switch entry.caster.kind {
            case .point:
                clusterDirection[entry.caster.index].x = projection.columns.0.x
                clusterDirection[entry.caster.index].y = projection.columns.1.y
                clusterPointProjection.setSlot(entry.slot, depth, capacity: 16, zero: .zero)
                clusterProjectionTransform.setSlot(entry.slot, entry.rect, capacity: 16, zero: .zero)
            case .spot:
                clusterProjection.setSlot(entry.slot, entry.viewProjection, capacity: 16, zero: simd_float4x4())
                clusterPointProjection.setSlot(entry.slot, depth, capacity: 16, zero: .zero)
                clusterProjectionTransform.setSlot(entry.slot, entry.rect, capacity: 16, zero: .zero)
            case .directional:
                shadowProjection.setSlot(entry.slot, entry.viewProjection, capacity: 48, zero: simd_float4x4())
                shadowProjectionTransform.setSlot(entry.slot, entry.rect, capacity: 48, zero: .zero)
            }
        }
        if shadows.atlasSize != .zero {
            let size = SIMD2<Float>(Float(shadows.atlasSize.x), Float(shadows.atlasSize.y))
            shadowAtlasTexel = SIMD4(1 / size.x, 1 / size.y, size.x, size.y)
        }
    }

    public var values: [String: WPECBufferValue] {
        var values: [String: WPECBufferValue] = [
            "g_LightAmbientColor": .vector([ambient.x, ambient.y, ambient.z]),
            "g_LightSkylightColor": .vector([skylight.x, skylight.y, skylight.z]),
            "g_LCluster_Counts": .vector([counts.x, counts.y, counts.z, counts.w]),
            "g_LCluster_ViewProjection": .wpeTransposed(viewProjection),
            "g_LCluster_GridParams": .vector([gridParams.x, gridParams.y, gridParams.z, gridParams.w]),
            "g_LCluster_ZParams": .vector([zParams.x, zParams.y, zParams.z, zParams.w]),
        ]
        let arrays = [
            ("g_LCluster_Origin", clusterOrigin), ("g_LCluster_Color", clusterColor),
            ("g_LCluster_Direction", clusterDirection), ("g_LCluster_Extra", clusterExtra),
            ("g_LCluster_ProjectionTransform", clusterProjectionTransform),
            ("g_LCluster_PointProjection", clusterPointProjection), ("g_LDirectional_Color", directionalColor),
            ("g_LFeature_ShadowProjectionTransform", shadowProjectionTransform), ("g_LFeature_ShadowParams", shadowParams),
        ]
        for (name, array) in arrays where !array.isEmpty {
            values[name] = .array(array.map { .vector([$0.x, $0.y, $0.z, $0.w]) })
        }
        for (name, array) in [("g_LCluster_Projection", clusterProjection), ("g_LFeature_ShadowProjection", shadowProjection)]
            where !array.isEmpty {
            values[name] = .array(array.map { .wpeTransposed($0) })
        }
        values["g_LightsPosition"] = .array(legacyPosition.map { .vector([$0.x, $0.y, $0.z]) })
        values["g_LightsColorRadius"] = .array(legacyColorRadius.map { .vector([$0.x, $0.y, $0.z, $0.w]) })
        if !directionalDirection.isEmpty {
            values["g_LDirectional_Direction"] = .array(directionalDirection.map { .vector([$0.x, $0.y, $0.z]) })
        }
        if let texel = shadowAtlasTexel {
            values["g_TextureShadowAtlasTexel"] = .vector([texel.x, texel.y, texel.z, texel.w])
        }
        return values
    }

    private static func xyz(_ column: SIMD4<Float>) -> SIMD3<Float> {
        SIMD3(column.x, column.y, column.z)
    }
}
