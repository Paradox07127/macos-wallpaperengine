import Foundation

/// WPE property keyframes sampled on an integer-frame cache and driven by a shared root clock.
public final class WPEParityPropertyAnimation {
    /// The four property types that WPE permits keyframes to override.
    public enum ValueType: Int, Sendable {
        case float = 1, vec2, vec3, vec4
    }

    /// options.name; the script lookup (14018db00) matches it, parent resolution does not.
    public let name: String?
    /// The authored parent binding key, if present.
    public let parentKey: String?
    /// Current root time in seconds.
    public var time: Float {
        root?.clockTime ?? clockTime
    }

    /// Current root playback direction, either 1 or -1.
    public var direction: Float {
        root?.clockDirection ?? clockDirection
    }

    /// Whether the root has reached the end of a single animation.
    public var finished: Bool {
        root?.clockFinished ?? clockFinished
    }

    /// 140170860: neither paused nor finished, on this binding's own flags.
    public var isPlaying: Bool {
        !paused && !clockFinished
    }

    /// 140170880 / 1401708a0: this binding's own time in frames, through the stored 1/fps; setting does not clamp.
    public var frame: Float {
        get { clockTime / (1 / framesPerSecond) }
        set { clockTime = (1 / framesPerSecond) * newValue }
    }

    /// 140170770: 1 / the stored 1/fps.
    public var fps: Float {
        1 / (1 / framesPerSecond)
    }

    public var frameCount: Int {
        length
    }

    /// Seconds: length / fps.
    public let duration: Float

    /// The sampled components, or nil when the authored channels cannot override the property.
    public var value: SIMD4<Float>? {
        let time = time
        // WPE divides by a stored 1/fps for both; t·fps rounds differently near frame boundaries.
        let frameDuration = 1 / framesPerSecond
        let frame = min(length - 1, max(0, Self.truncate(time / frameDuration)))
        return value(frame: frame, next: min(frame + 1, length), fraction: fmodf(time, frameDuration) / frameDuration)
    }

    func value(frame: Int, next: Int, fraction: Float) -> SIMD4<Float>? {
        guard samples.count == valueType.rawValue else { return nil }
        var result = SIMD4<Float>.zero
        for channel in samples.indices {
            result[channel] = samples[channel][frame] * (1 - fraction) + samples[channel][next] * fraction
        }
        return result
    }

    /// An authored `options.events` entry; WPE sends each crossing to the scripts as event 6 (140171440.c:857-883).
    public struct Event: Sendable, Equatable {
        public let name: String
        /// Original event 6 carries the complete authored event object, including extension fields.
        public let payloadJSON: String
        /// The authored frame; it fires at `frame / fps` seconds.
        public let frame: Float
        let time: Float
    }

    /// The events the most recent advance crossed, in 1401a9f60's order: the step's span, then after a loop wrap
    /// the span from the start. A child binding runs on its root's clock and fires none of its own.
    public private(set) var firedEvents: [Event] = []

    /// binding+0xf8: multiplies the root's dt (14017fa70.c:727-734); WPE leaves it 1 unless something sets it.
    public var rate: Float = 1

    private enum Mode { case loop, mirror, single }

    private struct Keyframe {
        var frame: Int
        var value: Float
        var back: SIMD2<Float>
        var front: SIMD2<Float>
        var step: Bool
    }

    private let root: WPEParityPropertyAnimation?
    private let valueType: ValueType
    private let framesPerSecond: Float
    private let length: Int
    private let mode: Mode
    private let timeOfDay: Bool
    private var timeOfDayAligned = false
    /// Flag bit29; options.startpaused seeds it.
    private var paused: Bool
    private let samples: [[Float]]
    private let events: [Event]
    private var clockTime: Float = 0
    private var clockDirection: Float = 1
    private var clockFinished = false
    private var lastFrameStamp: UInt64?
    private var collectsEvents = true

    /// Parses a raw property; a supplied `parent` puts it on that parent's root clock, nil keeps its own clock.
    public init?(property: WPESceneJSONValue, valueType: ValueType,
                 parent: WPEParityPropertyAnimation? = nil,
                 sharingClock: WPEParityPropertyAnimation? = nil) {
        guard let animation = property["animation"],
              let options = animation["options"],
              let authoredFPS = Self.number(options["fps"]),
              let authoredLength = Self.integer(options["length"]),
              authoredFPS > 0, authoredLength > 0, authoredLength < Int.max,
              (Float(authoredLength) / authoredFPS).isFinite,
              Float(authoredLength) / authoredFPS > 0 else { return nil }

        name = WPEParityProgramScene.string(options["name"])
        parentKey = WPEParityProgramScene.string(options["parent"]?["key"])
        if let sharingClock {
            guard parent == nil, parentKey == nil else { return nil }
            root = sharingClock.root ?? sharingClock
        } else {
            root = parent.map { $0.root ?? $0 }
        }
        self.valueType = valueType
        framesPerSecond = root?.framesPerSecond ?? authoredFPS
        length = root?.length ?? authoredLength
        duration = Float(length) / framesPerSecond
        switch WPEParityProgramScene.string(options["mode"]) {
        case "mirror": mode = .mirror
        case "single": mode = .single
        default: mode = .loop
        }
        timeOfDay = WPEParityProgramScene.string(options["mode"]) == "timeofday"
            && animation["scope"] != .string("global") && parentKey == nil
        paused = !timeOfDay && options["startpaused"] == .bool(true)

        var offsets = [Float](repeating: 0, count: 4)
        if animation["relative"] == .bool(true), case let .string(value) = property["value"] {
            let components = value.split(whereSeparator: { $0.isWhitespace })
            if components.count >= 3 {
                for index in 0 ..< 3 {
                    offsets[index] = Float(components[index]) ?? 0
                }
            }
        }
        var caches: [[Float]] = []
        for channel in 0 ..< 4 {
            guard case let .array(entries) = animation["c\(channel)"] else { break }
            var keys: [Keyframe] = []
            for entry in entries {
                guard let frame = Self.integer(entry["frame"]),
                      let value = Self.number(entry["value"]),
                      keys.last.map({ frame > $0.frame }) ?? true else { continue }
                let step = entry["step"] == .bool(true)
                keys.append(Keyframe(frame: frame, value: value + offsets[channel],
                                     back: step ? .zero : Self.tangent(entry["back"]),
                                     front: step ? .zero : Self.tangent(entry["front"]), step: step))
            }
            if options["wraploop"] == .bool(true), let first = keys.first {
                keys.append(Keyframe(frame: length, value: first.value,
                                     back: -first.front, front: -first.back, step: first.step))
            }
            guard !keys.isEmpty else { caches = []; break }
            var upperKey = 1
            caches.append((0 ... length).map { Self.sample(frame: $0, keys: keys, upperKey: &upperKey) })
        }
        samples = caches
        var parsedEvents: [Event] = []
        if case let .array(entries) = options["events"] {
            for entry in entries {
                guard let frame = Self.number(entry["frame"]),
                      let name = WPEParityProgramScene.string(entry["name"]) else { continue }
                // 1401a9410: serialize the complete entry; its time is frame * stored frameDuration.
                parsedEvents.append(Event(name: name, payloadJSON: WPEParityScriptEngine.jsonText(entry),
                                          frame: frame, time: frame * (1 / framesPerSecond)))
            }
        }
        events = parsedEvents
        firedEvents.reserveCapacity(parsedEvents.count)
    }

    /// Advances without allocation; pass the same frame stamp to all bindings sharing a root.
    public func advance(dt: Float, daytime: Float = 0, frameStamp: UInt64? = nil, collectEvents: Bool = true) {
        if let root {
            root.advance(dt: dt, daytime: daytime, frameStamp: frameStamp, collectEvents: collectEvents)
            return
        }
        if let frameStamp, lastFrameStamp == frameStamp {
            return
        }
        lastFrameStamp = frameStamp
        firedEvents.removeAll(keepingCapacity: true)
        collectsEvents = collectEvents
        guard timeOfDay else {
            step(rate * dt)
            return
        }
        let target = duration * daytime
        if timeOfDayAligned {
            var delta = target - clockTime
            if delta < duration * -0.5 {
                delta += duration
            } else if delta > duration * 0.5 {
                delta -= duration
            }
            if delta != 0 {
                step(delta)
            }
        }
        clockTime = target
        timeOfDayAligned = true
    }

    /// Camera queue item reuse (1401f2ad0:2b95–2ba9): clear finished and reset time, retaining reverse/paused state.
    public func resetFinished() {
        if let root {
            root.resetFinished()
            return
        }
        guard clockFinished else { return }
        clockTime = 0
        clockFinished = false
        lastFrameStamp = nil
        firedEvents.removeAll(keepingCapacity: true)
    }

    /// 1401707f0: a finished clock restarts at 0; clears paused and finished but keeps the direction.
    public func play() {
        if clockFinished {
            clockTime = 0
        }
        paused = false
        clockFinished = false
    }

    /// 140170820.
    public func pause() {
        paused = true
    }

    /// 140170830: pauses, clears finished and reverse, and rewinds to 0.
    public func stop() {
        paused = true
        clockFinished = false
        clockDirection = 1
        clockTime = 0
    }

    /// FUN_1401a9f60: events fire on the unwrapped step before the clock wraps, reflects or clamps.
    private func step(_ delta: Float) {
        guard !paused, !clockFinished, !(mode == .single && duration <= clockTime), duration > 0 else { return }
        let signed = clockDirection < 0 ? -delta : delta
        let start = clockTime
        let next = signed + start
        if signed <= 0 {
            fire { next < $0 && $0 <= start }
        } else {
            fire { start <= $0 && $0 < next }
        }
        clockTime = next
        switch mode {
        case .loop:
            if clockTime < 0 {
                clockTime = fmodf(clockTime + duration, duration)
                if clockTime >= 0 {
                    let wrapped = clockTime
                    fire { wrapped < $0 && $0 <= duration }
                }
            }
            guard clockTime >= duration else { return }
            clockTime = fmodf(clockTime, duration)
            guard clockTime < duration else { return }
            let wrapped = clockTime
            fire { $0 >= 0 && $0 < wrapped }
        case .mirror:
            if clockDirection > 0, next >= duration {
                clockTime = duration - fmodf(next, duration)
                clockDirection = -1
            } else if clockDirection < 0, next <= 0 {
                clockTime = -fmodf(next, duration)
                clockDirection = 1
            }
        case .single:
            if next >= duration {
                clockTime = duration
                clockFinished = true
            }
        }
    }

    private func fire(_ crossed: (Float) -> Bool) {
        guard collectsEvents else { return }
        for event in events where crossed(event.time) {
            firedEvents.append(event)
        }
    }

    /// cvttss2si: NaN and values outside Int32 give Int32.min, which the frame clamp turns into 0.
    private static func truncate(_ value: Float) -> Int {
        value >= -2_147_483_648 && value < 2_147_483_648 ? Int(value) : Int(Int32.min)
    }

    private static func number(_ raw: WPESceneJSONValue?) -> Float? {
        guard case let .number(value) = raw, Float(value).isFinite else { return nil }
        return Float(value)
    }

    private static func integer(_ raw: WPESceneJSONValue?) -> Int? {
        guard case let .number(value) = raw, value.isFinite,
              value >= Double(Int.min), value < Double(Int.max) else { return nil }
        return Int(value)
    }

    private static func tangent(_ raw: WPESceneJSONValue?) -> SIMD2<Float> {
        guard case .object = raw, raw?["enabled"] != .bool(false) else { return .zero }
        return SIMD2(number(raw?["x"]) ?? 0, number(raw?["y"]) ?? 0)
    }

    private static func sample(frame: Int, keys: [Keyframe], upperKey: inout Int) -> Float {
        guard let first = keys.first, let last = keys.last else { return 0 }
        if frame <= first.frame {
            return first.value
        }
        if frame >= last.frame {
            return last.value
        }
        // The cache is built in frame order. The endpoint checks also handle the synthetic wrap key.
        while frame > keys[upperKey].frame {
            upperKey += 1
        }
        let a = keys[upperKey - 1]
        let b = keys[upperKey]
        if frame == b.frame {
            return b.value
        }
        if b.step {
            return a.value
        }
        let halfSpan = 0.5 * (Float(b.frame) - Float(a.frame))
        let x = SIMD4(Float(a.frame), Float(a.frame) + halfSpan * a.front.x,
                      Float(b.frame) + halfSpan * b.back.x, Float(b.frame))
        let y = SIMD4(a.value, a.value + a.front.y, b.value + b.back.y, b.value)
        var u: Float = 0
        var step: Float = 0.4995
        for _ in 0 ..< 1000 {
            let position = cubic(x, u)
            if abs(position - Float(frame)) < 0.01 {
                break
            }
            if position > Float(frame) {
                u -= step
            } else {
                u += step
            }
            step *= 0.5
        }
        return cubic(y, min(1, max(0, u)))
    }

    private static func cubic(_ points: SIMD4<Float>, _ u: Float) -> Float {
        let v = 1 - u
        return v * v * v * points.x + 3 * v * v * u * points.y
            + 3 * v * u * u * points.z + u * u * u * points.w
    }
}
