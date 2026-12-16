import Foundation
import simd

public struct WPEParityParticlePath: Sendable {
    public var path: WPEParityPath
    public var world: simd_float4x4

    public init(path: WPEParityPath, world: simd_float4x4) {
        self.path = path
        self.world = world
    }
}

struct WPEParityParticlePathSpace {
    let path: WPEParityPath
    let matrix: simd_float4x4
    let length: Float

    init?(_ input: WPEParityParticlePath, objectMatrix: simd_float4x4, worldSpace: Bool) {
        length = input.path.length
        guard length.isFinite, length > 1e-6 else { return nil }
        matrix = worldSpace ? input.world : objectMatrix.inverse * input.world
        let columns = [matrix.columns.0, matrix.columns.1, matrix.columns.2, matrix.columns.3]
        guard columns.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite && $0.w.isFinite }) else {
            return nil
        }
        path = input.path
    }

    var closed: Bool {
        path.closed
    }

    func axis(_ index: Int) -> SIMD3<Float> {
        let column = matrix[index]
        return SIMD3(column.x, column.y, column.z)
    }

    func point(_ local: SIMD3<Float>) -> SIMD3<Float> {
        let moved = matrix * SIMD4(local, 1)
        return SIMD3(moved.x, moved.y, moved.z)
    }

    func direction(_ local: SIMD3<Float>) -> SIMD3<Float> {
        let turned = matrix * SIMD4(local, 0)
        return SIMD3(turned.x, turned.y, turned.z)
    }

    func sample(at t: Float) -> (position: SIMD3<Float>, tangent: SIMD3<Float>, localTangent: SIMD3<Float>)? {
        let local = path.sample(at: t, wrap: false)
        let position = point(local.position)
        let tangent = direction(local.tangent)
        let squared = simd_length_squared(tangent)
        guard WPEParityParticlePathSpace.finite(position), squared.isFinite, squared > 1e-12 else { return nil }
        return (position, tangent / squared.squareRoot(), local.tangent)
    }

    func closestPoint(to target: SIMD3<Float>, start: Float, end: Float) -> Float? {
        let samples = path.samples
        guard Self.finite(target), samples.count > 1 else { return nil }
        let low = min(start, end) * length
        let high = max(start, end) * length
        var best = Float.greatestFiniteMagnitude
        var found: Float?
        var from = point(samples[0].position)
        for index in 1 ..< samples.count {
            let a = samples[index - 1].distance, b = samples[index].distance
            let to = point(samples[index].position)
            defer { from = to }
            guard low <= b, a <= high, a < b else { continue }
            let chord = to - from
            let squared = simd_length_squared(chord)
            var u: Float = squared > 1e-12 ? simd_dot(target - from, chord) / squared : 0
            let span = b - a
            let lower = (low - a) / span
            let floor: Float = lower <= 0 ? 0 : lower
            u = floor > u ? floor : u
            var ceiling = (high - a) / span
            if ceiling >= 1 {
                ceiling = 1
            }
            u = ceiling < u ? ceiling : u
            let distance = simd_length_squared(target - (chord * u + from))
            if distance < best {
                best = distance
                found = (span * u + a) / length
            }
        }
        return found
    }

    static func finite(_ value: SIMD3<Float>) -> Bool {
        value.x.isFinite && value.y.isFinite && value.z.isFinite
    }
}

private func unitClamped(_ value: Float) -> Float {
    value >= 1 ? 1 : value >= 0 ? value : 0
}

struct WPEParityParticleLayerPath: Equatable, Sendable {
    var start: Float
    var end: Float
    var exponent: Float
    var sequenceCount: Float
    var direction: SIMD3<Float>
    var sequential: Bool
    var mirror: Bool

    init(_ json: WPESceneJSONValue) {
        let entry = WPEParityParticleEntry(json)
        start = unitClamped(entry.number("start", 0))
        end = unitClamped(entry.number("end", 1))
        let exponent = entry.number("exponent", 1)
        self.exponent = exponent > 1e-4 ? exponent : 1e-4
        let count = entry.number("sequencecount", 32)
        sequenceCount = count <= 1 ? 1 : count
        let authored = entry.vector("direction", SIMD3(1, 0, 0))
        let squared = simd_length_squared(authored)
        direction = squared.isFinite && squared > Float(bitPattern: 0x3400_0000)
            ? authored / squared.squareRoot() : SIMD3(1, 0, 0)
        if case let .bool(value)? = json["sequential"] {
            sequential = value
        } else {
            sequential = WPEParityParticleJSON.flag(json["sequential"])
        }
        mirror = WPEParityParticleJSON.string(json["limitbehavior"]) == "mirror"
    }

    var steps: Double {
        guard sequenceCount.isFinite else { return 1 }
        let rounded = Double(sequenceCount).rounded(.up)
        return rounded > 1 ? rounded : 1
    }
}

struct WPEParityParticleMovementPath: Equatable, Sendable {
    var gravity: SIMD3<Float>
    var drag: Float
    var flags: Int
    var start: Float
    var end: Float
    var speedMin: Float
    var speedRange: Float
    var laps: Float
    var travelMode: Int
    var mode: Int
    var endBehavior: Int

    init(_ entry: WPEParityParticleEntry) {
        gravity = entry.vector("gravity", .zero)
        drag = min(entry.number("drag", 0), 0.999_999_9)
        flags = entry.integer("flags", 0)
        start = unitClamped(entry.number("start", 0))
        end = unitClamped(entry.number("end", 1))
        speedMin = entry.number("speedmin", 100)
        speedRange = entry.number("speedmax", 100) - speedMin
        laps = entry.number("laps", 1)
        travelMode = min(max(entry.integer("travelmode", 0), 0), 2)
        mode = min(max(entry.integer("mode", 0), 0), 1)
        endBehavior = min(max(entry.integer("endbehavior", 0), 0), 5)
    }
}

struct WPEParityParticleForcePath: Equatable, Sendable {
    var strength: Float
    var attraction: Float
    var damping: Float
    var radius: Float
    var start: Float
    var end: Float

    init(_ entry: WPEParityParticleEntry) {
        strength = entry.number("strength", 10)
        attraction = entry.number("attraction", 10)
        let damping = entry.number("damping", 0)
        self.damping = damping > 0 ? damping : 0
        let radius = entry.number("radius", 0)
        self.radius = radius > 0 ? radius : 0
        start = unitClamped(entry.number("start", 0))
        end = unitClamped(entry.number("end", 1))
    }
}

struct WPEParityParticleMovementPathState {
    var t: [Float] = []
    var speed: [Float] = []
    var lastPath: [SIMD3<Float>] = []
    var flags: [UInt32] = []
    var saved: [SIMD3<Float>] = []

    mutating func grow(by count: Int) {
        t.append(contentsOf: repeatElement(0, count: count))
        speed.append(contentsOf: repeatElement(0, count: count))
        lastPath.append(contentsOf: repeatElement(.zero, count: count))
        flags.append(contentsOf: repeatElement(0, count: count))
        saved.append(contentsOf: repeatElement(.zero, count: count))
    }

    mutating func clear() {
        t.withUnsafeMutableBufferPointer { $0.update(repeating: 0) }
        speed.withUnsafeMutableBufferPointer { $0.update(repeating: 0) }
        lastPath.withUnsafeMutableBufferPointer { $0.update(repeating: .zero) }
        flags.withUnsafeMutableBufferPointer { $0.update(repeating: 0) }
        saved.withUnsafeMutableBufferPointer { $0.update(repeating: .zero) }
    }
}

extension WPEParityParticleSystem {
    func pathSpace() -> WPEParityParticlePathSpace? {
        frameContext.path.flatMap {
            WPEParityParticlePathSpace($0, objectMatrix: frameContext.objectMatrix, worldSpace: frameContext.worldSpace)
        }
    }

    func layerPathLaunch(_ emitter: WPEParityParticleEmitterConfig, _ layer: WPEParityParticleLayerPath,
                         space: WPEParityParticlePathSpace, sequence: inout Double)
        -> (position: SIMD3<Float>, velocity: SIMD3<Float>, t: Float)? {
        let steps = layer.steps
        let wraps = !layer.mirror && space.closed && abs(layer.end - layer.start) >= Float(bitPattern: 0x3F7F_FFEF)
        sequence = min(steps - 1, max(0, sequence))
        var u: Float
        if layer.sequential {
            let divisor = steps - (wraps ? 0 : 1)
            u = Float(divisor > 1 ? sequence / divisor : sequence)
        } else {
            u = powf(rng.unit(), layer.exponent)
        }
        u = min(1, max(0, u))
        let t = (1 - u) * layer.start + u * layer.end
        guard let sample = space.sample(at: t) else { return nil }
        var side = simd_cross(space.axis(2), sample.tangent)
        if simd_length_squared(side) <= 1e-12 {
            side = simd_cross(space.axis(1), sample.tangent)
        }
        guard simd_length_squared(side) > 1e-12 else { return nil }
        side = simd_normalize(side)
        let normal = simd_cross(sample.tangent, side)
        let speed = rng.unit() * (emitter.speedMax - emitter.speedMin) + emitter.speedMin
        let velocity = (sample.tangent * layer.direction.x + side * layer.direction.y + normal * layer.direction.z)
            * speed
        guard WPEParityParticlePathSpace.finite(velocity) else { return nil }
        return (sample.position, velocity, t)
    }

    static func advanceLayerPath(_ layer: WPEParityParticleLayerPath, sequence: inout Double, step: inout Float) {
        let steps = layer.steps
        guard layer.sequential, steps > 1 else { return }
        sequence += Double(step)
        if layer.mirror {
            if sequence >= steps - 1 {
                step = -1
            } else if sequence <= 0 {
                step = 1
            }
        } else if sequence >= steps {
            sequence = 0
        }
    }

    mutating func startMovementPath(slot: Int, pathT: Float) {
        guard let index = firstMovementPath, case let .movementPath(field) = config.operators[index].kind else {
            return
        }
        let speed = (rng.unit() * field.speedRange + field.speedMin) * speedScale
        movementPathStates[index]?.flags[slot] = 0
        movementPathStates[index]?.t[slot] = pathT.isFinite ? pathT : -1
        movementPathStates[index]?.speed[slot] = speed
        movementPathStates[index]?.lastPath[slot] = position[slot]
    }

    mutating func resetPathHistory(_ slot: Int) {
        previousPosition[slot] = position[slot]
        guard trailSegments > 0 else { return }
        for index in 0 ..< trailSegments {
            trailPoints[slot * trailSegments + index] = position[slot]
        }
        trailCount[slot] = 1
        trailHead[slot] = 0
    }

    mutating func applyMovementPath(_ field: WPEParityParticleMovementPath, index: Int, dt: Float, dragDt: Float) {
        guard dt > 0, var state = movementPathStates.removeValue(forKey: index) else { return }
        defer { movementPathStates[index] = state }
        let space = pathSpace()
        let gravity = rotatedGravity(field.gravity, flags: field.flags)
        let low = min(field.start, field.end), high = max(field.start, field.end)
        let range = high - low
        let closed = space?.closed ?? false
        let fullLoop = closed && low == 0 && high == 1
        let endBehavior = field.endBehavior == 0 ? (closed ? 2 : 1) : field.endBehavior
        for slot in 0 ..< highWater where lifetime[slot] > 0 && state.flags[slot] & 0x20 == 0 {
            var flags = state.flags[slot]
            let released = flags & 2 != 0
            if field.mode == 1 || released {
                WPEParityParticleMath.move(position: &position[slot], velocity: &velocity[slot], acceleration: gravity,
                                           drag: field.drag, dt: dt, dragDt: dragDt)
            }
            guard !released else { continue }
            if field.mode != 1 {
                velocity[slot] = .zero
            }
            guard let space else { continue }
            if flags & 1 == 0 {
                guard initializeMovementPath(field, slot: slot, space: space, low: low, high: high, state: &state) else {
                    continue
                }
                flags = state.flags[slot]
            }
            var speed = state.speed[slot]
            var step: Float = switch field.travelMode {
            case 0: speed / space.length
            case 1: speed * 0.01
            default: speed
            }
            if flags & 8 != 0 {
                step = 0
            }
            let previousT = state.t[slot]
            let motion = step * dt
            var t = motion + previousT
            guard t.isFinite else { continue }
            var wrapped = false
            var releasing = false
            if range > 1.192_092_9e-07 {
                if t >= high && motion > 0 || t <= low && motion < 0 {
                    switch endBehavior {
                    case 2:
                        var r = fmodf(t - low, range)
                        if r < 0 {
                            r += range
                        }
                        t = r == 0 && motion < 0 ? high : r + low
                        wrapped = !fullLoop
                    case 3:
                        let span = range + range
                        var r = fmodf(t - low, span)
                        if r < 0 {
                            r += span
                        }
                        t = (r > range ? span - r : r) + low
                        if r == range && motion > 0 || r == 0 && motion < 0 || r > range {
                            speed = -speed
                            state.speed[slot] = speed
                        }
                    case 4:
                        age[slot] = lifetime[slot]
                        flags |= 0x20
                        t = min(max(t, low), high)
                    case 5:
                        t = min(max(t, low), high)
                        releasing = true
                    default:
                        t = min(max(t, low), high)
                        flags |= 8
                    }
                }
            } else {
                t = low
                flags |= 8
            }
            state.flags[slot] = flags
            guard let sample = space.sample(at: t) else { continue }
            let last = state.lastPath[slot]
            let pathVelocity: SIMD3<Float>
            if releasing || wrapped {
                guard let previous = space.sample(at: previousT) else { continue }
                pathVelocity = space.direction(sample.localTangent) * (step * space.length)
                    + (previous.position - last) * (1 / dt)
            } else {
                pathVelocity = (sample.position - last) / dt
            }
            let moved = field.mode == 1 ? position[slot] - last + sample.position : sample.position
            guard WPEParityParticlePathSpace.finite(moved), WPEParityParticlePathSpace.finite(pathVelocity) else {
                continue
            }
            position[slot] = moved
            state.t[slot] = t
            state.lastPath[slot] = sample.position
            if field.mode != 1 {
                velocity[slot] = pathVelocity
            } else if releasing {
                velocity[slot] += pathVelocity
            } else if pathVelocity != .zero {
                state.saved[slot] = pathVelocity
                flags |= 0x10
            }
            if releasing {
                flags |= 2
            }
            state.flags[slot] = flags
            if wrapped {
                resetPathHistory(slot)
            }
        }
    }

    private mutating func initializeMovementPath(_ field: WPEParityParticleMovementPath, slot: Int,
                                                 space: WPEParityParticlePathSpace, low: Float, high: Float,
                                                 state: inout WPEParityParticleMovementPathState) -> Bool {
        var t = state.t[slot]
        if t < 0 {
            guard let nearest = space.closestPoint(to: state.lastPath[slot], start: low, end: high) else {
                return false
            }
            t = nearest
        }
        let raised = t > low ? t : low
        t = raised < high ? raised : high
        state.t[slot] = t
        guard let sample = space.sample(at: t) else { return false }
        var speed = state.speed[slot]
        if field.travelMode == 2 {
            let span = !space.closed && !(2 ... 3).contains(field.endBehavior)
                ? field.end - t : (field.end - field.start) * field.laps
            let remaining = lifetime[slot] - age[slot]
            speed = span / (remaining > 0.001 ? remaining : 0.001)
        } else if !(field.start <= field.end) {
            speed = -speed
        }
        state.speed[slot] = abs(speed) <= .greatestFiniteMagnitude ? speed : 0
        state.lastPath[slot] = sample.position
        state.flags[slot] |= 1
        if field.mode == 0 {
            position[slot] = sample.position
            resetPathHistory(slot)
        }
        return true
    }

    mutating func restorePathVelocity(operator index: Int) {
        guard var state = movementPathStates.removeValue(forKey: index) else { return }
        for slot in 0 ..< highWater where state.flags[slot] & 4 != 0 {
            if lifetime[slot] > 0, state.flags[slot] & 0x20 == 0 {
                velocity[slot] = state.saved[slot]
            }
            state.flags[slot] &= ~4
        }
        movementPathStates[index] = state
    }

    mutating func addPathVelocity(operator index: Int) {
        guard var state = movementPathStates.removeValue(forKey: index) else { return }
        for slot in 0 ..< highWater where state.flags[slot] & 0x10 != 0 {
            state.flags[slot] &= ~0x10
            if lifetime[slot] > 0 {
                let pathVelocity = state.saved[slot]
                state.saved[slot] = velocity[slot]
                velocity[slot] += pathVelocity
                state.flags[slot] |= 4
            }
        }
        movementPathStates[index] = state
    }

    mutating func applyForcePath(_ field: WPEParityParticleForcePath, dragDt: Float) {
        guard let space = pathSpace() else { return }
        let strength = (field.start <= field.end ? 1 : -1) * field.strength
        for slot in 0 ..< highWater where lifetime[slot] > 0 {
            guard let t = space.closestPoint(to: position[slot], start: field.start, end: field.end),
                  let nearest = space.sample(at: t) else { continue }
            let offset = nearest.position - position[slot]
            var weight: Float = 1
            if field.radius > 0 {
                let distance = simd_length(offset)
                guard distance < field.radius else { continue }
                weight = 1 - distance / field.radius
            }
            weight *= dragDt
            let current = velocity[slot]
            let next = ((nearest.tangent * strength + offset * field.attraction) - current * field.damping) * weight
                + current
            guard WPEParityParticlePathSpace.finite(next) else { continue }
            velocity[slot] = next
        }
    }
}
