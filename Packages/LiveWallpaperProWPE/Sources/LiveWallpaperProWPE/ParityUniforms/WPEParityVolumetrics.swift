import simd

public enum WPEParityVolumetrics {
    public enum Shape: Hashable, Sendable {
        case sphere
        case cone
        case box
    }

    public enum Blur: Hashable, Sendable {
        case separable
        case depthAware
        case none
    }

    public struct Frame: Sendable {
        public var constants: [WPEPassIdentity: [String: WPECBufferValue]] = [:]
        public var skipped: Set<WPEPassIdentity> = []
    }

    public static let lightBufferFormat = "rgba16float"

    public static func bufferSize(viewport: SIMD2<Int>, quality: Int32) -> SIMD2<Int> {
        let divisor = quality <= 2 ? 8 : 4
        return SIMD2(max(2, viewport.x / divisor), max(2, viewport.y / divisor))
    }

    public static func blur(quality: Int32) -> Blur {
        switch quality {
        case ...2: .separable
        case 4: .depthAware
        default: .none
        }
    }

    public static func mesh(_ shape: Shape) -> (positions: [SIMD3<Float>], indices: [UInt16]) {
        switch shape {
        case .sphere: sphere
        case .cone: cone
        case .box: box
        }
    }

    private static let sphere: (positions: [SIMD3<Float>], indices: [UInt16]) = {
        var positions: [SIMD3<Float>] = [SIMD3(0, 1, 0), SIMD3(0, -1, 0)]
        let ringStep = Float(bitPattern: 0x3E06_0A92), segmentStep = Float(bitPattern: 0x3E86_0A92)
        for ring in 1 ..< 24 {
            let ringSine = sin(Float(ring) * ringStep), ringCosine = cos(Float(ring) * ringStep)
            for segment in 0 ..< 25 {
                let angle = Float(segment) * segmentStep
                positions.append(SIMD3(cos(angle) * ringSine, ringCosine, sin(angle) * ringSine))
            }
        }
        var indices: [UInt16] = []
        for ring in 0 ..< 22 {
            for segment in 0 ..< 24 {
                let upper = UInt16(2 + ring * 25 + segment), lower = upper + 25
                indices += [upper, upper + 1, lower, upper + 1, lower + 1, lower]
            }
        }
        for segment in UInt16(0) ..< 24 {
            indices += [0, segment + 3, segment + 2, 1, 552 + segment, 553 + segment]
        }
        return (positions, indices)
    }()

    private static let cone: (positions: [SIMD3<Float>], indices: [UInt16]) = {
        let (near, far): (Float, Float) = (1, 0)
        var positions: [SIMD3<Float>] = [SIMD3(0.5, 0.5, near), SIMD3(0.5, 0.5, far)]
        var indices: [UInt16] = []
        let step = Float(bitPattern: 0x3D00_0000) * Float(bitPattern: 0x40C9_0FDB)
        let width = Float(bitPattern: 0x3E49_0FDB)
        for segment in 0 ..< 32 {
            let angle = Float(segment) * step
            let first = SIMD2(sin(angle), -cos(angle)), second = SIMD2(sin(angle + width), -cos(angle + width))
            let base = UInt16(positions.count)
            positions += [SIMD3(first, far), SIMD3(second, far), SIMD3(first, near), SIMD3(second, near)]
            indices += [base + 2, base, base + 1, base + 2, base + 1, base + 3, 1, base + 1, base, 0, base + 2, base + 3]
        }
        return (positions, indices)
    }()

    private static let box: (positions: [SIMD3<Float>], indices: [UInt16]) = {
        let corners: [SIMD2<Float>] = [SIMD2(-1, -1), SIMD2(1, -1), SIMD2(1, 1), SIMD2(-1, 1)]
        return (corners.map { SIMD3($0, 0) } + corners.map { SIMD3($0, 1) },
                [1, 0, 2, 2, 0, 3, 4, 5, 6, 4, 6, 7, 3, 0, 4, 3, 4, 7, 1, 2, 5, 5, 2, 6, 2, 3, 6, 6, 3, 7, 0, 1, 5, 0, 5, 4])
    }()

    public static func cameraInside(_ shape: Shape, eye: SIMD3<Float>, forward: SIMD3<Float>, origin: SIMD3<Float>,
                                    axis: SIMD4<Float>, radius: Float, lightViewProjection: simd_float4x4) -> Bool {
        switch shape {
        case .sphere:
            let offset = eye + forward * Float(bitPattern: 0x3E4C_CCCD) - origin
            return simd_length_squared(offset) < radius * radius
        case .cone:
            let offset = eye + forward * Float(bitPattern: 0x3E4C_CCCD) - origin
            let direction = axis / simd_length(axis)
            let unit = SIMD3(direction.x, direction.y, direction.z)
            let inverse = lightViewProjection.inverse
            func world(_ clip: SIMD4<Float>) -> SIMD3<Float> {
                let point = inverse * clip
                return SIMD3(point.x, point.y, point.z) / point.w
            }
            let farRadius = simd_length(world(SIMD4(0, 1, 0, 1)) - world(SIMD4(0, 0, 0, 1)))
            let along = simd_dot(unit, offset)
            let across = simd_length(offset - unit * along)
            return along > 0 && along <= radius && along / radius * farRadius >= across
        case .box:
            let clip = lightViewProjection * SIMD4(eye + forward * Float(bitPattern: 0x3DCC_CCCD), 1)
            return [clip.w + clip.x, clip.w - clip.x, clip.w + clip.y, clip.w - clip.y, clip.w + clip.z, clip.w - clip.z]
                .allSatisfy { $0 >= 0 }
        }
    }

    public static func renderVars(_ light: WPESceneLightObject, world: simd_float4x4, state: WPEParitySceneState?,
                                  atlasRect: SIMD4<Float>, pointProjection: simd_float4x4) -> [SIMD4<Float>] {
        func value(_ name: String, _ fallback: Double) -> Float {
            scalar(name, light, state, fallback)
        }
        let degrees = Float(bitPattern: 0x3C8E_FA35)
        let origin = SIMD3(world.columns.3.x, world.columns.3.y, world.columns.3.z)
        let color = (state?.object(light.id)?.color ?? SIMD3<Float>(light.color))
            * value("volumetricsscattering", light.volumetricsScattering)
        let projection = pointProjection.columns
        return [
            atlasRect,
            SIMD4(value("radius", light.radius) * Float(bitPattern: 0x3F7D_70A4),
                  cos(value("innercone", light.innerConeDegrees) * degrees),
                  cos(value("outercone", light.outerConeDegrees) * degrees), value("intensity", light.intensity)),
            SIMD4(origin, value("density", light.density)),
            light.type == .point
                ? SIMD4(projection.2.z, projection.3.z, projection.2.w, projection.3.w)
                : world.columns.0,
            SIMD4(color, value("volumetricsexponent", light.volumetricsExponent)),
        ]
    }

    public static func directionalRenderVars(_ light: WPESceneLightObject, state: WPEParitySceneState?,
                                             hasShadowSlot: Bool) -> [SIMD4<Float>] {
        let color = (state?.object(light.id)?.color ?? SIMD3<Float>(light.color))
            * scalar("intensity", light, state, light.intensity)
            * scalar("volumetricsscattering", light, state, light.volumetricsScattering)
        return [
            SIMD4(color, scalar("density", light, state, light.density)),
            SIMD4(scalar("distance", light, state, light.distance), hasShadowSlot ? 1 : 0, 0, 0),
        ]
    }

    public static func frame(lights: [WPEParitySceneVolumetricLight], document: WPESceneDocument,
                             groups: [WPEPassIdentity: [String]], transforms: WPEParityLayerTransformSet,
                             state: WPEParitySceneState?, camera: WPEParityCamera, shadows: WPEParityShadowLayout?,
                             shadowQuality: Int32) -> Frame {
        var frame = Frame()
        var hidden: Set<String> = []
        let objects = Dictionary(document.lightObjects.map { ($0.id, $0) }) { first, _ in first }
        let viewProjection = camera.projection * camera.view
        let shared: [String: WPECBufferValue] = [
            "g_ViewProjectionMatrix": .wpeTransposed(viewProjection),
            "g_EffectModelMatrix": .wpeTransposed(viewProjection.inverse),
        ]
        let forward = WPEParityUniformParallax.viewVectors(view: camera.view).forward
        let orthographic = camera.scenePerspective == nil
        for entry in lights {
            guard let light = objects[entry.id], state?.isVisible(light.id) ?? light.visible else {
                frame.skipped.formUnion([entry.backPass, entry.frontPass, entry.fullscreenPass])
                hidden.insert(entry.id)
                continue
            }
            let world = transforms.world(light.id)
            let shadow = shadows?.entries.first { $0.caster.light.id == light.id }
            func vectors(_ values: [SIMD4<Float>]) -> [String: WPECBufferValue] {
                Dictionary(uniqueKeysWithValues: values.enumerated().map {
                    ("g_RenderVar\($0.offset)", WPECBufferValue.vector([$0.element.x, $0.element.y, $0.element.z, $0.element.w]))
                })
            }
            guard let shape = entry.shape else {
                let directional = directionalRenderVars(light, state: state, hasShadowSlot: shadow != nil)
                frame.constants[entry.fullscreenPass] = shared.merging(vectors(directional)) { $1 }
                continue
            }
            let radius = scalar("radius", light, state, light.radius)
            let origin = SIMD3(world.columns.3.x, world.columns.3.y, world.columns.3.z)
            let pointProjection = WPEParityShadowLayout.pointProjection(
                radius: radius, lightSourceSize: light.lightSourceSize, quality: shadowQuality, orthographic: orthographic
            )
            let lightViewProjection: simd_float4x4
            let volume: simd_float4x4
            if shape == .sphere {
                lightViewProjection = pointProjection
                volume = simd_float4x4(columns: (SIMD4(radius, 0, 0, 0), SIMD4(0, radius, 0, 0), SIMD4(0, 0, radius, 0),
                                                 SIMD4(origin, 1)))
            } else {
                let spot = WPEParityShadowLayout.spotProjection(
                    world: world, radius: radius, outerCone: scalar("outercone", light, state, light.outerConeDegrees),
                    orthographic: orthographic
                )
                lightViewProjection = spot.projection * spot.view
                volume = lightViewProjection.inverse
            }
            let inside = cameraInside(shape, eye: camera.eyePosition, forward: forward, origin: origin,
                                      axis: world.columns.0, radius: radius, lightViewProjection: lightViewProjection)
            frame.skipped.insert(inside ? entry.frontPass : entry.fullscreenPass)
            let alt = ["g_AltViewProjectionMatrix": WPECBufferValue.wpeTransposed(volume)]
            frame.constants[entry.backPass] = shared.merging(alt) { $1 }
            let values = shared.merging(alt) { $1 }
                .merging(["g_AltModelMatrix": .wpeTransposed(lightViewProjection)]) { $1 }
                .merging(vectors(renderVars(light, world: world, state: state, atlasRect: shadow?.rect ?? .zero,
                                            pointProjection: pointProjection))) { $1 }
            frame.constants[entry.frontPass] = values
            frame.constants[entry.fullscreenPass] = values
        }
        for (pass, members) in groups where members.allSatisfy(hidden.contains) {
            frame.skipped.insert(pass)
        }
        return frame
    }

    private static func scalar(_ name: String, _ light: WPESceneLightObject, _ state: WPEParitySceneState?,
                               _ fallback: Double) -> Float {
        if case let .vector(value)? = state?.scriptField(name, of: light.id) {
            return value.x
        }
        return Float(fallback)
    }
}
