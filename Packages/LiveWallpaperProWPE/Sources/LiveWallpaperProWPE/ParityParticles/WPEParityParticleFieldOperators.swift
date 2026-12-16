import simd

/// turbulence (defaults 1401beb80.c:20-126). Reads the birth u, draws nothing.
struct WPEParityParticleTurbulence: Equatable, Sendable {
    var mask: SIMD3<Float>
    var scale: Float
    var speedMin: Float
    var speedMax: Float
    var phaseMin: Float
    var phaseMax: Float
    var timeScale: Float
    var audio: WPEParityParticleAudioResponse

    init(_ entry: WPEParityParticleEntry, is3D: Bool) {
        audio = WPEParityParticleAudioResponse(entry)
        mask = entry.vector("mask", is3D ? SIMD3(1, 1, 1) : SIMD3(1, 1, 0))
        scale = entry.number("scale", is3D ? 0.5 : 0.01)
        speedMin = entry.number("speedmin", is3D ? 1 : 500)
        speedMax = entry.number("speedmax", is3D ? 5 : 1000)
        phaseMin = entry.number("phasemin", 0)
        phaseMax = entry.number("phasemax", 0)
        timeScale = entry.number("timescale", is3D ? 1 : 20)
    }
}

/// controlpointattract (1401bdee0.c:20-140).
struct WPEParityParticleAttract: Equatable, Sendable {
    var controlPoint: Int
    var scale: Float
    var threshold: Float
    var deleteThresholdSquared: Float
    var flags: Int
    var maxDownwardSpeed: Float
    var lift: Float
    var marksStaticCollision = false

    init(_ entry: WPEParityParticleEntry, is3D: Bool) {
        controlPoint = entry.controlPoint("controlpoint")
        scale = entry.number("scale", is3D ? 20 : 512)
        threshold = entry.number("threshold", is3D ? 5 : 512)
        let deleteThreshold = entry.number("deletethreshold", is3D ? 0.5 : 15)
        deleteThresholdSquared = deleteThreshold * deleteThreshold
        flags = entry.integer("flags", 2)
        let maxDownwardSpeed = entry.number("maxdownwardspeed", 0)
        self.maxDownwardSpeed = maxDownwardSpeed > 0 ? maxDownwardSpeed : 0
        lift = entry.number("lift", 0)
    }
}

/// vortex (1401bef00.c:19-142).
struct WPEParityParticleVortex: Equatable, Sendable {
    var controlPoint: Int
    var offset: SIMD3<Float>
    var axis: SIMD3<Float>
    var inner: Float
    var outer: Float
    var speedInner: Float
    var speedOuter: Float
    var flags: Int
    var audio: WPEParityParticleAudioResponse

    init(_ entry: WPEParityParticleEntry, is3D: Bool) {
        audio = WPEParityParticleAudioResponse(entry)
        controlPoint = entry.controlPoint("controlpoint")
        offset = entry.vector("offset", .zero)
        axis = Self.normalizedAxis(entry.vector("axis", SIMD3(0, 0, 1)))
        inner = entry.number("distanceinner", is3D ? 1 : 500)
        outer = entry.number("distanceouter", is3D ? 2 : 650)
        speedInner = entry.number("speedinner", is3D ? 1 : 2500)
        speedOuter = entry.number("speedouter", 0)
        flags = entry.integer("flags", 0)
    }

    /// A degenerate axis falls back to +Z at parse.
    static func normalizedAxis(_ axis: SIMD3<Float>) -> SIMD3<Float> {
        simd_length(axis) < 1e-6 ? SIMD3(0, 0, 1) : simd_normalize(axis)
    }
}

/// vortex_v2 (1401bf2d0.c:21-146).
struct WPEParityParticleVortexRing: Equatable, Sendable {
    var controlPoint: Int
    var axis: SIMD3<Float>
    var inner: Float
    var outer: Float
    var speedInner: Float
    var speedOuter: Float
    var ringRadius: Float
    var ringWidth: Float
    var ringPullDistance: Float
    var ringPullForce: Float
    var centerForce: Float
    var flags: Int
    var audio: WPEParityParticleAudioResponse

    init(_ entry: WPEParityParticleEntry, is3D: Bool) {
        audio = WPEParityParticleAudioResponse(entry)
        controlPoint = entry.controlPoint("controlpoint")
        axis = WPEParityParticleVortex.normalizedAxis(entry.vector("axis", SIMD3(0, 0, 1)))
        inner = entry.number("distanceinner", is3D ? 1 : 500)
        outer = entry.number("distanceouter", is3D ? 2 : 650)
        speedInner = entry.number("speedinner", is3D ? 1 : 2500)
        speedOuter = entry.number("speedouter", 0)
        ringRadius = entry.number("ringradius", is3D ? 1 : 300)
        ringWidth = entry.number("ringwidth", is3D ? 0.2 : 50)
        ringPullDistance = entry.number("ringpulldistance", is3D ? 0.25 : 50)
        ringPullForce = entry.number("ringpullforce", is3D ? 0.05 : 10)
        flags = entry.integer("flags", 0)
        centerForce = flags & 2 != 0 ? entry.number("centerforce", 1) : 0
    }
}

/// boids (1401bf700.c:18-122).
struct WPEParityParticleBoids: Equatable, Sendable {
    var separationThreshold: Float
    var neighborThreshold: Float
    var maxSpeed: Float
    var separationFactor: Float
    var alignmentFactor: Float
    var cohesionFactor: Float
    var flags: Int

    init(_ entry: WPEParityParticleEntry, is3D: Bool) {
        separationThreshold = entry.number("separationthreshold", is3D ? 0.02 : 20)
        neighborThreshold = entry.number("neighborthreshold", is3D ? 0.2 : 50)
        maxSpeed = entry.number("maxspeed", is3D ? 1 : 500)
        separationFactor = entry.number("separationfactor", 15)
        alignmentFactor = entry.number("alignmentfactor", 1)
        cohesionFactor = entry.number("cohesionfactor", 2)
        flags = entry.integer("flags", 1)
    }
}

struct WPEParityParticleCollisionResponse: Equatable, Sendable {
    enum Behavior: String, Sendable {
        case bounce, slide, stop, delete
    }

    /// −(1 + bouncefactor), as WPE stores it.
    var bounce: Float
    var flags: Int
    var behavior: Behavior

    init(_ entry: WPEParityParticleEntry) {
        bounce = -(1 + entry.number("bouncefactor", 0.5))
        flags = entry.integer("flags", 0)
        // 1c03f0 uses exact string comparisons; all unknown spellings take behavior 0 (bounce).
        behavior = WPEParityParticleJSON.string(entry.json["collisionbehavior"]).flatMap(Behavior.init(rawValue:))
            ?? .bounce
    }
}

struct WPEParityParticleCollision: Equatable, Sendable {
    var vector: SIMD3<Float>
    var scalar: Float
    var controlPoint: Int
    var response: WPEParityParticleCollisionResponse

    init(_ entry: WPEParityParticleEntry, sphere: Bool, is3D: Bool) {
        if sphere {
            vector = entry.vector("origin", is3D ? .zero : SIMD3(0, -200, 0))
            scalar = entry.number("radius", is3D ? 1 : 50)
        } else {
            vector = entry.vector("plane", SIMD3(0, 1, 0))
            scalar = entry.number("distance", is3D ? 0 : -150)
        }
        controlPoint = entry.controlPoint("controlpoint")
        response = WPEParityParticleCollisionResponse(entry)
    }
}

struct WPEParityParticleCollisionQuad: Equatable, Sendable {
    var origin: SIMD3<Float>
    var normal: SIMD3<Float>
    var forward: SIMD3<Float>
    var side: SIMD3<Float>
    var halfSize: SIMD2<Float>
    var controlPoint: Int
    var response: WPEParityParticleCollisionResponse

    init(_ entry: WPEParityParticleEntry, is3D: Bool) {
        origin = entry.vector("origin", is3D ? .zero : SIMD3(0, -150, 0))
        normal = simd_normalize(entry.vector("plane", SIMD3(0, 1, 0)))
        side = simd_normalize(simd_cross(normal, simd_normalize(entry.vector("forward", SIMD3(0, 0, 1)))))
        forward = simd_normalize(simd_cross(side, normal))
        let size = entry.vector("size", is3D ? SIMD3(1, 1, 0) : SIMD3(200, 200, 0))
        halfSize = SIMD2(size.x, size.y) * 0.5
        controlPoint = entry.controlPoint("controlpoint")
        response = WPEParityParticleCollisionResponse(entry)
    }
}

extension WPEParityParticleSystem {
    /// v += dt·mask·sp·N(…) with the coordinates rotated per axis (S599181-599420).
    mutating func applyTurbulence(_ field: WPEParityParticleTurbulence, slot: Int, weight: Float, dt: Float) {
        typealias Noise = WPEParityParticleNoise
        let u = birthU[slot]
        let phase = frameContext.time * field.timeScale + u * (field.phaseMax - field.phaseMin)
        let speed = (field.speedMin + u * (field.speedMax - field.speedMin)) * audioLevel(field.audio)
        let point = (position[slot] + phase) * field.scale
        let gain = dt * speed * weight
        if field.mask.x != 0 {
            velocity[slot].x += gain * field.mask.x * Noise.simplex3(point.x, point.y, point.z)
        }
        if field.mask.y != 0 {
            velocity[slot].y += gain * field.mask.y * Noise.simplex3(point.z, point.x, point.y)
        }
        if field.mask.z != 0 {
            velocity[slot].z += gain * field.mask.z * Noise.simplex3(point.y, point.z, point.x)
        }
    }

    /// Pull toward the point inside `threshold`; flags&1 ends a particle whose path this frame passes the point.
    mutating func applyAttract(_ field: WPEParityParticleAttract, slot: Int, weight: Float, dt: Float) {
        if field.flags & 4 != 0 {
            applyRayAttract(field, slot: slot, weight: weight, dt: dt)
            return
        }
        let center = controlPointTranslation(field.controlPoint)
        let delta = position[slot] - center
        let distance = simd_length(delta)
        if distance > .leastNormalMagnitude, distance < field.threshold {
            var force = dt * field.scale * (1 - distance / field.threshold)
            if field.flags & 2 != 0 {
                force = min(force, distance)
            }
            velocity[slot] -= delta / distance * force * weight
        }
        if field.flags & 1 != 0 {
            let start = previousPosition[slot], path = position[slot] - start
            let length = simd_length_squared(path)
            let along = length > 0 ? WPEParityParticleMath.saturate(simd_dot(center - start, path) / length) : 0
            if simd_length_squared(start + along * path - center) < field.deleteThresholdSquared {
                age[slot] = lifetime[slot]
            }
        }
    }

    private func cursorRay() -> (origin: SIMD3<Float>, direction: SIMD3<Float>)? {
        guard let cursor = frameContext.cursor else { return nil }
        let toClip = frameContext.worldSpace ? frameContext.viewProjection
            : frameContext.viewProjection * frameContext.objectMatrix
        let inverse = toClip.inverse
        func unprojected(_ depth: Float) -> SIMD4<Float> {
            inverse * SIMD4(2 * cursor.x - 1, 1 - 2 * cursor.y, depth, 1)
        }
        let origin: SIMD3<Float>, direction: SIMD3<Float>
        if toClip.columns.0.w != 0 || toClip.columns.1.w != 0 || toClip.columns.2.w != 0 {
            let eye = inverse * SIMD4(0, 0, 1, 0)
            origin = SIMD3(eye.x, eye.y, eye.z) / eye.w
            let target = unprojected(0.5)
            direction = SIMD3(target.x, target.y, target.z) - origin * target.w
        } else {
            let back = unprojected(1), front = unprojected(0)
            origin = SIMD3(back.x, back.y, back.z) / back.w
            direction = SIMD3(front.x, front.y, front.z) / front.w - origin
        }
        let lengthSquared = simd_length_squared(direction)
        guard lengthSquared > 0, lengthSquared.isFinite else { return nil }
        return (origin, direction / lengthSquared.squareRoot())
    }

    private mutating func applyRayAttract(_ field: WPEParityParticleAttract, slot: Int, weight: Float, dt: Float) {
        guard let (origin, direction) = cursorRay() else { return }
        let floor = field.maxDownwardSpeed > 0 ? -field.maxDownwardSpeed : -Float.greatestFiniteMagnitude
        guard velocity[slot].y > floor else { return }
        func split(_ point: SIMD3<Float>) -> (along: Float, perpendicular: SIMD3<Float>) {
            let offset = point - origin
            let along = direction.z * offset.z + direction.x * offset.x + direction.y * offset.y
            return (along, offset - direction * along)
        }
        let (along, perpendicular) = split(position[slot])
        if field.flags & 1 != 0 {
            let (previousAlong, previousPerpendicular) = split(previousPosition[slot])
            let segment = perpendicular - previousPerpendicular
            let segmentSquared = simd_length_squared(segment)
            var fraction = min(1, max(0, -simd_dot(segment, previousPerpendicular)
                    / (segmentSquared > 0 ? segmentSquared : 1)))
            let alongChange = along - previousAlong
            if alongChange * fraction + previousAlong < 0 {
                fraction = -previousAlong / (alongChange != 0 ? alongChange : 1)
            }
            let closest = segment * fraction + previousPerpendicular
            if max(previousAlong, along) >= 0, simd_length_squared(closest) <= field.deleteThresholdSquared {
                age[slot] = lifetime[slot]
            }
        }
        let threshold = max(field.threshold, 0)
        let distanceSquared = simd_length_squared(perpendicular)
        guard along >= 0, distanceSquared < threshold * threshold else { return }
        let distance = distanceSquared.squareRoot()
        let falloff = max(0, 1 - distance / max(threshold, .leastNormalMagnitude))
        var force = dt * field.scale * falloff
        if field.flags & 2 != 0 {
            force = min(force, distance)
        }
        let inverse = 1 / (distance > 0 ? distance : 1)
        let before = velocity[slot]
        velocity[slot].x -= perpendicular.x * inverse * force * weight
        velocity[slot].y += (dt * field.lift * falloff - force * perpendicular.y * inverse) * weight
        if field.marksStaticCollision, velocity[slot] != before, age[slot] < lifetime[slot], lifetime[slot] > 0 {
            staticCollisionMarks.insert(slot)
        }
    }

    /// No guard at r = 0: the normal is NaN there, as in WPE.
    mutating func applyVortex(_ field: WPEParityParticleVortex, slot: Int, weight: Float, dt: Float) {
        var radial = position[slot] - (controlPointTranslation(field.controlPoint) + field.offset)
        if field.flags & 1 != 0 {
            radial -= simd_dot(radial, field.axis) * field.axis
        }
        let normal = radial / simd_length(radial)
        let s = WPEParityParticleMath.saturate((simd_length(radial) - field.inner) / (field.outer - field.inner))
        let speed = (field.speedInner + s * (field.speedOuter - field.speedInner)) * audioLevel(field.audio)
        velocity[slot] += simd_cross(normal, field.axis) * dt * speed * weight
    }

    /// S599760-600000: swirl plus a radial correction that keeps the next-step radius, and the ring pull.
    mutating func applyVortexRing(_ field: WPEParityParticleVortexRing, slot: Int, weight: Float, dt: Float) {
        let center = controlPointTranslation(field.controlPoint)
        let axis = simd_normalize(controlPointBasis(field.controlPoint) * field.axis)
        let offset = position[slot] - center
        let height = field.flags & 1 != 0 ? simd_dot(offset, axis) : 0
        let radial = offset - height * axis
        let radius = simd_length(radial)
        let normal = radial / radius
        let s: Float, pull: Float
        if field.flags & 4 != 0 {
            let gap = field.ringRadius - radius
            s = WPEParityParticleMath.saturate((abs(gap) - field.ringWidth) / field.ringPullDistance)
            let direction: Float = gap > 0 ? 1 : (gap < 0 ? -1 : 0)
            pull = direction * (s != 0 ? 1 - s : 0) * field.ringPullForce * dt
        } else {
            s = WPEParityParticleMath.saturate((radius - field.inner) / (field.outer - field.inner))
            pull = 0
        }
        let ahead = position[slot] + velocity[slot] * dt - center - height * axis
        let correction = (radius / simd_length(ahead) - 1) * field.centerForce / dt + pull
        let speed = (field.speedInner + s * (field.speedOuter - field.speedInner)) * audioLevel(field.audio)
        velocity[slot] += (dt * speed * simd_cross(normal, axis) + correction * ahead) * weight
    }

    /// One slot block of 4 in every G = ⌊slots/200⌋ + 1 runs per frame, with G·dt (S600519-600855).
    /// A block reads its neighbours before writing, as WPE's 4-wide SIMD pass does.
    mutating func applyBoids(_ field: WPEParityParticleBoids, blend: WPEParityParticleBlend?, dt: Float) {
        let groups = capacity / 200 + 1
        let gain = Float(groups) * dt
        let maxSpeedSquared = field.maxSpeed * field.maxSpeed
        var block = boidsFrame % groups
        while block * 4 < highWater {
            var next = (SIMD4<Float>(), SIMD4<Float>(), SIMD4<Float>())
            for lane in 0 ..< 4 {
                let slot = block * 4 + lane
                guard slot < highWater, lifetime[slot] != 0 else { continue }
                let target = boidsVelocity(field, slot: slot, gain: gain, maxSpeedSquared: maxSpeedSquared)
                let weight = blend?.weight(t: age[slot] / lifetime[slot]) ?? 1
                let blended = velocity[slot] + (target - velocity[slot]) * weight
                (next.0[lane], next.1[lane], next.2[lane]) = (blended.x, blended.y, blended.z)
            }
            for lane in 0 ..< 4 {
                let slot = block * 4 + lane
                if slot < highWater, lifetime[slot] != 0 {
                    velocity[slot] = SIMD3(next.0[lane], next.1[lane], next.2[lane])
                }
            }
            block += groups
        }
    }

    private func boidsVelocity(
        _ field: WPEParityParticleBoids, slot: Int, gain: Float, maxSpeedSquared: Float
    ) -> SIMD3<Float> {
        let here = position[slot], own = velocity[slot]
        var separation = SIMD3<Float>.zero, velocitySum = SIMD3<Float>.zero, positionSum = SIMD3<Float>.zero
        var separated: Float = 0, neighbours: Float = 0
        for other in 0 ..< highWater where lifetime[other] != 0 {
            let offset = here - position[other]
            let distance = simd_length(offset)
            if distance < field.separationThreshold, distance != 0 {
                separation += (field.separationThreshold / distance - 1) * offset
                separated += 1
            }
            // The particle itself counts as a neighbour.
            if distance < field.neighborThreshold {
                velocitySum += velocity[other]
                positionSum += position[other]
                neighbours += 1
            }
        }
        var change = SIMD3<Float>.zero
        if separated > 0 {
            change += separation / separated * field.separationFactor
        }
        if neighbours > 0 {
            change += (velocitySum / neighbours - own) * field.alignmentFactor
            change += (positionSum / neighbours - here) * field.cohesionFactor
        }
        var next = own + change * gain
        let speedSquared = simd_length_squared(next)
        if field.flags & 1 != 0, speedSquared > max(simd_length_squared(own), maxSpeedSquared) {
            next *= field.maxSpeed / speedSquared.squareRoot()
        }
        return next
    }

    /// Follows the point's last move, then pulls toward `distance` through M = inverse(CP 3×3) (S598357-598520).
    mutating func applyMaintainDistance(
        controlPoint: Int, distance: Float, variableStrength: Float, slot: Int, weight: Float, dt: Float
    ) {
        let center = controlPointTranslation(controlPoint)
        let moved = position[slot] + (center - previousControlPointTranslation(controlPoint))
        let offset = moved - center
        let strength = variableStrength != 0 ? WPEParityParticleMath.saturate(variableStrength * dt) : 1
        let local = controlPointBasis(controlPoint).inverse * offset
        let target = moved + strength * (distance / simd_length(local) - 1) * offset
        position[slot] += (target - position[slot]) * weight
    }

    /// Keeps the particle's place along A0→B0 and its perpendicular offset on the moved segment A→B (S598712-598880).
    mutating func applyMaintainBetween(start: Int, end: Int, slot: Int, weight: Float) {
        let a = controlPointTranslation(start), b = controlPointTranslation(end)
        let a0 = previousControlPointTranslation(start), b0 = previousControlPointTranslation(end)
        let previous = b0 - a0
        guard simd_length_squared(b - a) > 1.42e-14, simd_length_squared(previous) > 1.42e-14 else { return }
        let length = simd_length(previous)
        let direction = previous / length
        let along = simd_dot(position[slot] - a0, direction)
        let s = WPEParityParticleMath.saturate(along / length)
        let target = a + s * (b - a) + (position[slot] - a0 - along * direction)
        position[slot] += (target - position[slot]) * weight
    }

    mutating func applyReduceMovement(
        controlPoint: Int, inner: Float, outer: Float, reductionInner: Float, reductionDelta: Float,
        slot: Int, weight: Float, dt: Float
    ) {
        let distance = simd_length(position[slot] - controlPointTranslation(controlPoint))
        let s = WPEParityParticleMath.saturate((distance - inner) / (outer - inner))
        let reduction = WPEParityParticleMath.saturate((reductionInner + s * reductionDelta) * dt)
        velocity[slot] *= 1 - reduction * weight
    }

    /// Plane bounce (14024f5e0.c:20-120): below the plane, push back onto it and reflect v·n.
    mutating func applyCollisionPlane(_ field: WPEParityParticleCollision, slot: Int, weight _: Float) {
        var normal = field.vector, distance = field.scalar
        if field.response.flags & 1 != 0 {
            normal = controlPointBasis(field.controlPoint) * field.vector
            distance = simd_dot(normal, controlPointTranslation(field.controlPoint))
        }
        if field.response.flags & 4 != 0 {
            applyRadiusCollisionPlane(field, slot: slot, normal: normal, distance: distance)
            return
        }
        let height = simd_dot(position[slot], normal)
        if height < distance, field.response.flags & 2 != 0 {
            // 24f5e0→252140 receives System+258; +40/+48/+50 are the angular velocity SoA pointers.
            angularVelocity[slot] = .zero
        }
        guard height < distance else { return }
        respond(to: field.response, slot: slot, normal: normal, depth: height - distance,
                approach: simd_dot(velocity[slot], normal))
    }

    private mutating func applyRadiusCollisionPlane(
        _ field: WPEParityParticleCollision, slot: Int, normal: SIMD3<Float>, distance: Float
    ) {
        let length = (normal.y * normal.y + normal.x * normal.x + normal.z * normal.z).squareRoot()
        guard length > 0, length.isFinite else { return }
        let scale = 1 / length
        let unit = normal * scale
        let floor = abs(size[slot]) * 0.5 + scale * distance
        let p = position[slot], v = velocity[slot]
        let height = p.y * unit.y + p.x * unit.x + p.z * unit.z
        let approach = min(v.y * unit.y + v.x * unit.x + v.z * unit.z, 0)
        guard height < floor || height == floor && approach < 0 else { return }
        if field.response.flags & 2 != 0 {
            angularVelocity[slot] = .zero
        }
        respond(to: field.response, slot: slot, normal: unit, depth: height - floor, approach: approach)
    }

    mutating func applyCollisionSphere(_ field: WPEParityParticleCollision, slot: Int) {
        let response = field.response
        let center = response.flags & 1 != 0 ? controlPointTranslation(field.controlPoint) : field.vector
        let offset = position[slot] - center
        let lengthSquared = simd_length_squared(offset)
        let distance = lengthSquared.squareRoot()
        var normal = offset / (distance == 0 ? 1 : distance)
        if lengthSquared == 0 {
            let speed = simd_length(velocity[slot])
            normal = speed == 0 ? SIMD3(repeating: 1) : -velocity[slot] / speed
        }
        guard response.flags & 4 != 0 else {
            guard lengthSquared < field.scalar * field.scalar else { return }
            if response.flags & 2 != 0 {
                angularVelocity[slot] = .zero
            }
            respond(to: response, slot: slot, normal: normal, depth: distance - field.scalar,
                    approach: simd_dot(velocity[slot], normal))
            return
        }
        let reach = abs(size[slot]) * 0.5 + abs(field.scalar)
        let approach = min(simd_dot(normal, velocity[slot]), 0)
        guard lengthSquared < reach * reach || lengthSquared == reach * reach && approach < 0 else { return }
        if response.flags & 2 != 0 {
            angularVelocity[slot] = .zero
        }
        respond(to: response, slot: slot, normal: normal, depth: distance - reach, approach: approach)
    }

    mutating func applyCollisionQuad(_ field: WPEParityParticleCollisionQuad) {
        var origin = field.origin, normal = field.normal, forward = field.forward, side = field.side
        if field.response.flags & 1 != 0 {
            let basis = controlPointBasis(field.controlPoint)
            origin = controlPointTranslation(field.controlPoint)
            normal = basis * normal
            forward = basis * forward
            side = basis * side
        }
        if field.response.flags & 4 != 0 {
            applySweptCollisionQuad(field.response, halfSize: field.halfSize, origin: origin, normal: normal,
                                    forward: forward, side: side)
            return
        }
        for slot in 0 ..< highWater where lifetime[slot] != 0 {
            let offset = position[slot] - origin
            let height = simd_dot(offset, normal)
            guard height <= 0, simd_dot(previousPosition[slot] - origin, normal) > 0,
                  abs(simd_dot(offset, forward)) < field.halfSize.y, abs(simd_dot(offset, side)) < field.halfSize.x
            else { continue }
            if field.response.flags & 2 != 0 {
                angularVelocity[slot] = .zero
            }
            respond(to: field.response, slot: slot, normal: normal, depth: 1.05 * height,
                    approach: simd_dot(velocity[slot], normal))
        }
    }

    private mutating func applySweptCollisionQuad(
        _ response: WPEParityParticleCollisionResponse, halfSize: SIMD2<Float>, origin: SIMD3<Float>,
        normal: SIMD3<Float>, forward: SIMD3<Float>, side: SIMD3<Float>
    ) {
        let determinant = simd_dot(simd_cross(side, normal), forward)
        guard determinant != 0, determinant.isFinite, halfSize.y > 0, halfSize.x > 0 else { return }
        let along = simd_cross(side, normal) * (halfSize.y / determinant)
        let across = simd_cross(normal, forward) * (halfSize.x / abs(determinant))
        let extent = abs(along) + abs(across)
        guard (0 ..< 3).allSatisfy({ origin[$0].isFinite && extent[$0].isFinite }) else { return }
        let corners = [origin - along - across, origin + along - across, origin + along + across,
                       origin - along + across]
        for slot in 0 ..< highWater where lifetime[slot] != 0 && !(lifetime[slot] <= age[slot]) {
            let start = previousPosition[slot], motion = position[slot] - start
            guard let contact = Self.sweptPolygonContact(start: start, motion: motion, radius: abs(size[slot]) * 0.5,
                                                         corners: corners) else { continue }
            respondToSweep(response, slot: slot, start: start, motion: motion, contact: contact, push: contact.normal)
        }
    }

    mutating func respondToSweep(
        _ response: WPEParityParticleCollisionResponse, slot: Int, start: SIMD3<Float>, motion: SIMD3<Float>,
        contact: (time: Float, depth: Float, normal: SIMD3<Float>), push: SIMD3<Float>
    ) {
        let normal = contact.normal
        if response.flags & 2 != 0 {
            angularVelocity[slot] = .zero
        }
        switch response.behavior {
        case .bounce, .slide:
            let remaining = motion * (1 - contact.time) - contact.depth * normal
            position[slot] -= push * min(simd_dot(remaining, normal), 0)
            let gain = response.behavior == .bounce ? response.bounce : -1
            velocity[slot] += push * (min(simd_dot(velocity[slot], normal), 0) * gain)
        case .stop:
            position[slot] = start + contact.time * motion + contact.depth * normal
            velocity[slot] = .zero
        case .delete:
            age[slot] = lifetime[slot]
            position[slot] = start + contact.time * motion + contact.depth * normal
        }
    }

    static func sweptPolygonContact(start: SIMD3<Float>, motion: SIMD3<Float>, radius: Float, corners: [SIMD3<Float>])
        -> (time: Float, depth: Float, normal: SIMD3<Float>)? {
        let face = simd_cross(corners[1] - corners[0], corners[2] - corners[0])
        let faceLength = simd_length(face)
        guard faceLength > 0, faceLength.isFinite else { return nil }
        let normal = face / faceLength
        let height = simd_dot(normal, start - corners[0])
        let approach = simd_dot(normal, motion)
        guard height >= 0, min(approach, 0) + height <= radius else { return nil }
        func inside(_ point: SIMD3<Float>) -> Bool {
            corners.indices.allSatisfy {
                simd_dot(simd_cross(corners[($0 + 1) % corners.count] - corners[$0], point - corners[$0]), normal) >= 0
            }
        }
        if inside(start), height <= radius {
            return approach <= 0 && (approach != 0 || height != radius) ? (0, radius - height, normal) : nil
        }
        var closest = SIMD3<Float>(repeating: .infinity)
        for index in corners.indices {
            let edge = corners[(index + 1) % corners.count] - corners[index]
            let along = WPEParityParticleMath.saturate(simd_dot(start - corners[index], edge) / simd_length_squared(edge))
            let point = corners[index] + along * edge
            if simd_distance_squared(start, point) < simd_distance_squared(start, closest) {
                closest = point
            }
        }
        let gap = simd_distance(start, closest)
        if gap < radius {
            let outward = (start - closest) / gap
            return gap > 0 && simd_dot(motion, outward) <= 0 ? (0, radius - gap, outward) : nil
        }
        var best: (time: Float, depth: Float, normal: SIMD3<Float>)?
        func record(_ time: Float, normal: SIMD3<Float>) {
            guard time >= 0, time <= 1, time < best?.time ?? .infinity else { return }
            best = (time, 0, normal)
        }
        func consider(_ time: Float, touching point: SIMD3<Float>) {
            let separation = start + time * motion - point
            let length = simd_length(separation)
            record(time, normal: length > 0 ? separation / length : separation)
        }
        if approach < 0 {
            let time = (height - radius) / -approach
            if inside(start + time * motion) {
                record(time, normal: normal)
            }
        }
        func entry(_ offset: SIMD3<Float>, _ path: SIMD3<Float>) -> Float? {
            let a = simd_length_squared(path), b = simd_dot(path, offset)
            let discriminant = b * b - a * (simd_length_squared(offset) - radius * radius)
            guard a > 0, discriminant >= 0 else { return nil }
            return (-b - discriminant.squareRoot()) / a
        }
        for index in corners.indices where radius > 0 {
            let corner = corners[index], edge = corners[(index + 1) % corners.count] - corner
            if let time = entry(start - corner, motion) {
                consider(time, touching: corner)
            }
            let edgeSquared = simd_length_squared(edge)
            func across(_ vector: SIMD3<Float>) -> SIMD3<Float> {
                vector - edge * (simd_dot(vector, edge) / edgeSquared)
            }
            if let time = entry(across(start - corner), across(motion)) {
                let along = simd_dot(start + time * motion - corner, edge) / edgeSquared
                if along >= 0, along <= 1 {
                    consider(time, touching: corner + along * edge)
                }
            }
        }
        return best
    }

    mutating func applyCollisionBounds(_ response: WPEParityParticleCollisionResponse) {
        let scene = frameContext.sceneSize
        let object = frameContext.worldSpace ? matrix_identity_float4x4 : frameContext.objectMatrix
        guard response.flags & 4 == 0 else {
            applySizedCollisionBounds(response, scene: scene, object: object)
            return
        }
        let local = object.inverse
        func turned(_ vector: SIMD4<Float>) -> SIMD3<Float> {
            let column = local * vector
            return SIMD3(column.x, column.y, column.z)
        }
        let normals = [SIMD4<Float>(1, 0, 0, 0), SIMD4(0, 1, 0, 0), SIMD4(-1, 0, 0, 0), SIMD4(0, -1, 0, 0)]
            .map(turned)
        let low = turned(SIMD4(0, 0, 0, 1)), high = turned(SIMD4(scene.x, scene.y, 0, 1))
        let distances = [simd_dot(low, normals[0]), simd_dot(low, normals[1]),
                         simd_dot(high, normals[2]), simd_dot(high, normals[3])]
        for slot in 0 ..< highWater where lifetime[slot] != 0 {
            var crossed: Int?
            for edge in 0 ..< 4 where simd_dot(position[slot], normals[edge]) < distances[edge] {
                crossed = edge
            }
            guard let crossed else { continue }
            let normal = normals[crossed]
            respond(to: response, slot: slot, normal: normal,
                    depth: simd_dot(position[slot], normal) - distances[crossed],
                    approach: simd_dot(velocity[slot], normal))
        }
    }

    private mutating func applySizedCollisionBounds(
        _ response: WPEParityParticleCollisionResponse, scene: SIMD2<Float>, object: simd_float4x4
    ) {
        func axis(_ column: SIMD4<Float>) -> SIMD3<Float> {
            SIMD3(column.x, column.y, column.z)
        }
        let linear = simd_float3x3(axis(object.columns.0), axis(object.columns.1), axis(object.columns.2))
        let determinant = linear.determinant
        guard determinant != 0, determinant.isFinite else { return }
        let inverse = linear.inverse
        for dimension in 0 ..< 2 {
            let row = SIMD3(linear[0][dimension], linear[1][dimension], linear[2][dimension])
            let scale = simd_length(row), shift = object[3][dimension], direction = inverse[dimension]
            let extent = scene[dimension], half = 0.5 * scene[dimension]
            for slot in 0 ..< highWater where lifetime[slot] != 0 {
                let radius = abs(size[slot]) * 0.5 * scale
                let along = simd_dot(row, position[slot]) + shift
                let inset = min(radius, half), far = extent - inset
                let clamped = min(max(along, inset), far)
                let speed = simd_dot(velocity[slot], row)
                let hits = along <= inset && speed < 0 || far <= along && speed > 0
                let oversized = half < radius
                guard hits || oversized || clamped != along else { continue }
                respond(to: response, slot: slot, normal: direction, depth: along - clamped,
                        approach: hits ? speed : 0)
                if oversized, response.behavior != .delete {
                    velocity[slot] -= simd_dot(velocity[slot], row) * direction
                }
            }
        }
    }

    mutating func respond(
        to response: WPEParityParticleCollisionResponse, slot: Int, normal: SIMD3<Float>, depth: Float,
        approach: Float
    ) {
        switch response.behavior {
        case .bounce:
            position[slot] -= depth * normal
            velocity[slot] += response.bounce * approach * normal
        case .slide:
            position[slot] -= depth * normal
            velocity[slot] -= approach * normal
        case .stop:
            position[slot] -= depth * normal
            velocity[slot] = .zero
        case .delete:
            age[slot] = lifetime[slot]
        }
    }
}
