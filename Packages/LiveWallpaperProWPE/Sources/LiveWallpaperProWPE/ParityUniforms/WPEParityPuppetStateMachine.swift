import Foundation
import simd

public enum WPEParityPuppetBlendTree {
    public static func weights(_ blend: WPEPuppetBlendAnimation, parameters: [WPEPuppetBlendParameter],
                               values: [Float]) -> [(sample: Int, weight: Float)] {
        let picks = Array(selection(blend, parameters: parameters, values: values).enumerated().filter { $0.element.weight > 1e-6 })
        let total = picks.reduce(0) { $0 + $1.element.weight }
        return picks.sorted { ($0.element.weight, $0.offset) > ($1.element.weight, $1.offset) }
            .map { ($0.element.sample, $0.element.weight / total) }
    }

    private static func selection(_ blend: WPEPuppetBlendAnimation, parameters: [WPEPuppetBlendParameter],
                                  values: [Float]) -> [(sample: Int, weight: Float)] {
        func normalized(_ index: Int) -> Float {
            let parameter = parameters[index]
            return (values[index] - parameter.minimum) / (parameter.maximum - parameter.minimum)
        }
        let samples = blend.samples.map(\.position)
        let x = normalized(blend.parameterX)
        guard let parameterY = blend.parameterY else {
            guard let last = samples.indices.last, samples[0].x < x else { return [(0, 1)] }
            guard x < samples[last].x else { return [(last, 1)] }
            let upper = samples.indices.dropFirst().first { samples[$0].x >= x } ?? last
            let s = min(max((x - samples[upper - 1].x) / (samples[upper].x - samples[upper - 1].x), 0), 1)
            return [(upper - 1, 1 - s), (upper, s)]
        }
        let point = SIMD2(x, normalized(parameterY))
        for triangle in blend.triangles {
            let origin = samples[triangle.x]
            let toThird = samples[triangle.z] - origin
            let toSecond = samples[triangle.y] - origin
            var determinant = toThird.y * toSecond.x - toThird.x * toSecond.y
            guard determinant != 0 else { continue }
            determinant = 1 / determinant
            let offset = point - origin
            let third = (offset.y * toSecond.x - offset.x * toSecond.y) * determinant
            let second = (offset.x * toThird.y - offset.y * toThird.x) * determinant
            let first = 1 - second - third
            let tolerance: Float = -1e-5
            if first >= tolerance, second >= tolerance, third >= tolerance {
                return [(triangle.x, max(first, 0)), (triangle.y, max(second, 0)), (triangle.z, max(third, 0))]
            }
        }
        var nearest: (a: Int, b: Int, s: Float)?
        var nearestDistance = Float.greatestFiniteMagnitude
        for edge in blend.edges {
            let start = samples[edge.x]
            let direction = samples[edge.y] - start
            let lengthSquared = simd_length_squared(direction)
            let s = lengthSquared <= 0 ? 0 : min(max(simd_dot(point - start, direction) / lengthSquared, 0), 1)
            let distance = simd_length_squared(point - (start + direction * s))
            if distance < nearestDistance {
                nearestDistance = distance
                nearest = (edge.x, edge.y, s)
            }
        }
        guard let nearest else { return [(0, 1)] }
        return [(nearest.a, 1 - nearest.s), (nearest.b, nearest.s)]
    }
}

public struct WPEParityPuppetStateMachinePlayer: Sendable {
    struct Request: Sendable {
        var target: Int
        var blend: Float
        var taken = false
    }

    public let machine: WPEPuppetStateMachine
    private let clips: [WPEPuppetAnimation]
    private let blends: [WPEPuppetBlendAnimation]
    public private(set) var state: Int
    public private(set) var target: Int
    public private(set) var time: Float = 0
    public private(set) var previous: (state: Int, time: Float)?
    private var loops: UInt32 = 0
    private var finished = false
    private var request: Request?
    private var chosen: Int?
    private var fadeElapsed: Float = 0
    private var fadeDuration: Float = 0
    private var fadeCurve: UInt32 = 0
    private var events: [String] = []

    public init(machine: WPEPuppetStateMachine, clips: [WPEPuppetAnimation], blends: [WPEPuppetBlendAnimation]) {
        self.machine = machine
        self.clips = clips
        self.blends = blends
        target = machine.initialTarget
        state = machine.targets[machine.initialTarget].state
        loops = machine.states[state].loops.lowerBound
    }

    public var pendingTarget: Int? {
        request?.target
    }

    public var fadeWeight: Float {
        guard previous != nil else { return 1 }
        let t = min(max(fadeElapsed / fadeDuration, 0), 1)
        return switch fadeCurve {
        case 0: t
        case 0x20: t * t
        case 0x40: (2 - t) * t
        default: (3 - 2 * t) * t * t
        }
    }

    public func clip(of state: Int) -> WPEPuppetAnimation {
        let entry = machine.states[state]
        guard entry.playsBlendAnimation else { return clips[entry.motion] }
        let blend = blends[entry.motion]
        return clips[blend.samples[blend.referenceSample].animation]
    }

    public func length(of state: Int) -> Float {
        let clip = clip(of: state)
        return Float(clip.frameCount) / clip.fps
    }

    @discardableResult
    public mutating func request(target: Int, force: Bool, blend: Float) -> Bool {
        self.target = target
        if force {
            request = nil
            chosen = nil
            let next = machine.targets[target].state
            enter(next, via: nil, blend: max(blend, 0), emitsEvents: next != state)
            return true
        }
        if request?.target == target {
            return true
        }
        request = Request(target: target, blend: blend)
        chosen = nil
        return step(phase: finished ? (loops == 0 ? 2 : 1) : 0) != 2
    }

    public mutating func advance(_ dt: Float) {
        if let old = previous {
            fadeElapsed += dt
            previous = fadeElapsed >= fadeDuration ? nil
                : (old.state, min(old.time + dt * machine.states[old.state].speed, length(of: old.state)))
        }
        var remaining = max(dt, 0) * machine.states[state].speed
        var exitReached = false
        for _ in 0 ... machine.states.count {
            guard remaining > 0, !finished else { return }
            let length = length(of: state)
            let exit = exitReached ? nil : exitPoint().flatMap { $0 >= time ? min($0, length) : nil }
            let stop = exit ?? length
            guard time + remaining >= stop else {
                time += remaining
                return
            }
            remaining -= stop - time
            time = stop
            let entered = state
            if exit != nil, step(phase: 3) == 2 {
                return
            }
            exitReached = state == entered
            guard state == entered, time >= length else { continue }
            if request != nil {
                let result = step(phase: loops == 0 ? 2 : 1)
                if result == 2 {
                    return
                }
                if result == 1 {
                    continue
                }
            }
            if loops > 0 {
                loops -= 1
                time = 0
                continue
            }
            let automatic = transitions(from: state, target: -1)
            guard !automatic.isEmpty else {
                finished = true
                return
            }
            let transition = machine.transitions[choose(automatic)]
            let blend = request.map { $0.taken && $0.blend >= 0 ? $0.blend : transition.blend } ?? transition.blend
            enter(transition.destination, via: transition, blend: blend)
            if step(phase: 0) == 2 {
                return
            }
        }
    }

    private func exitPoint() -> Float? {
        guard let request else { return nil }
        let candidates = transitions(from: state, target: request.target)
        guard let index = chosen ?? candidates.first, candidates.contains(index) else { return nil }
        let transition = machine.transitions[index]
        let length = length(of: state)
        let trigger = transition.flags & 0x1F
        if trigger == 0x10 {
            let point = transition.exitPoint
            return point.isFinite && point >= 0 && point <= length ? point : length
        }
        guard trigger == 4 || trigger == 8 else { return nil }
        let current = max(min(time, length), 0)
        let destination = clip(of: transition.destination)
        let destinationLength = Float(destination.frameCount) / destination.fps
        var best: (time: Float, distance: Float)?
        for event in clip(of: state).tail?.syncEvents ?? [] {
            let named = trigger == 8 ? event.payload == transition.eventName
                : destination.tail?.syncEvents.contains { other in
                    other.payload == event.payload && other.time.isFinite && other.time >= 0
                        && other.time <= destinationLength
                } == true
            guard named, event.time.isFinite, event.time >= 0, event.time <= length else { continue }
            let distance = event.time >= current ? event.time - current : length - current + event.time
            if best.map({ distance < $0.distance }) ?? true {
                best = (event.time, distance)
            }
        }
        return best?.time ?? length
    }

    private func transitions(from state: Int, target: Int) -> [Int] {
        machine.states[state].transitions.filter { machine.transitions[$0].target == target }
    }

    private func choose(_ candidates: [Int]) -> Int {
        guard candidates.count > 1 else { return candidates[0] }
        let total = candidates.reduce(Float(0)) { $0 + machine.transitions[$1].weight }
        let roll = Float.random(in: 0 ..< 1) * total
        var sum: Float = 0
        for index in candidates {
            sum += machine.transitions[index].weight
            if roll < sum {
                return index
            }
        }
        return candidates[candidates.count - 1]
    }

    private mutating func step(phase start: Int) -> Int {
        var result = 0
        var phase = start
        var hops = 0
        while let pending = request {
            if pending.taken, machine.targets[pending.target].state == state {
                finishRequest()
                return result
            }
            let candidates = transitions(from: state, target: pending.target)
            guard !candidates.isEmpty else {
                if machine.targets[pending.target].state == state {
                    finishRequest()
                }
                return result
            }
            let index = chosen ?? choose(candidates)
            chosen = index
            let transition = machine.transitions[index]
            let trigger = transition.flags & 0x1F
            let ready = switch trigger {
            case 0: true
            case 1: phase == 1 || phase == 2
            case 2: phase == 2
            case 4, 8, 0x10: phase == 3
            default: false
            }
            guard ready else { return result }
            request?.taken = true
            let blend = pending.blend < 0 ? transition.blend : pending.blend
            if trigger == 0, transition.destination == state {
                if transition.flags & 0x1000 != 0 {
                    finishRequest()
                }
                return result
            }
            chosen = nil
            enter(transition.destination, via: transition, blend: blend)
            if transition.flags & 0x1000 != 0 {
                finishRequest()
                return 1
            }
            hops += 1
            if hops > machine.states.count {
                return 2
            }
            result = 1
            phase = 0
        }
        return result
    }

    private mutating func finishRequest() {
        request = nil
        chosen = nil
    }

    mutating func takeEvents() -> [String] {
        defer { events.removeAll() }
        return events
    }

    private mutating func enter(_ next: Int, via transition: WPEPuppetStateMachine.Transition?, blend: Float,
                                emitsEvents: Bool = true) {
        if emitsEvents {
            events += machine.states[state].exitEvents + machine.states[next].enterEvents
        }
        let previousLength = length(of: state)
        let wrapped = time.truncatingRemainder(dividingBy: previousLength)
        let phase = previousLength > 0 && previousLength.isFinite && time.isFinite
            ? (wrapped < 0 ? wrapped + previousLength : wrapped) / previousLength : 0
        let length = length(of: next)
        let duration = min(blend, 0.5 * length / machine.states[next].speed)
        if duration > 0 {
            previous = (state, time)
            fadeElapsed = 0
            fadeDuration = duration
            fadeCurve = (transition?.flags ?? 0) & 0xE0
        } else {
            previous = nil
        }
        state = next
        loops = machine.states[next].loops.lowerBound
        finished = false
        let offset = transition?.exitTime ?? 0
        time = switch (transition?.flags ?? 0) & 0xF00 {
        case 0x100: min(max(offset, 0), length)
        case 0x200: min(max(offset, 0), 1) * length
        case 0x400: phase * length
        default: 0
        }
    }
}
