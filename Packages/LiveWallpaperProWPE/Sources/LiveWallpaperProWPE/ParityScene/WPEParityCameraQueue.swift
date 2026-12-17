import Foundation
import simd

/// One camera object's `path` resource and queue (1401f2030/1401f2ad0). Root `camera.paths` has a separate clock.
/// Confined to the frame owner, like WPEParityPropertyAnimation and the scene's shared random stream.
public final class WPEParityCameraQueue {
    public struct Output: Sendable, Equatable {
        /// Native writes these back to the camera object's local origin/angles, without a parent inverse.
        public let origin: SIMD3<Float>
        public let angles: SIMD3<Float>
    }

    public struct PathLabel: Sendable, Equatable {
        public let name: String
        public let id: String
    }

    public struct Event: Sendable, Equatable {
        public let type: String
        public let path: PathLabel?
        public let payloadJSON: String?

        init(type: String, path: PathLabel?, payloadJSON: String? = nil) {
            self.type = type
            self.path = path
            self.payloadJSON = payloadJSON
        }
    }

    private struct Item {
        let visible: Bool
        let label: PathLabel
        let clock: WPEParityPropertyAnimation
        let timeOfDay: Bool
        /// center xyz, eye xyz, up xyz, zoom, fov. Missing channels keep the current world-derived default.
        let channels: [WPEParityPropertyAnimation?]
        var zoom: Float = 1
        var fov: Float = 50
        var played = false
    }

    public let objectID: String
    public let path: String
    public let disablesAfterCompletion: Bool
    public var hasEligibleItems: Bool {
        !eligible.isEmpty
    }

    public private(set) var selectedIndex: Int?
    public var selectedZoom: Float? {
        selectedIndex.map { items[$0].zoom }
    }

    public var selectedFOV: Float? {
        selectedIndex.map { items[$0].fov }
    }

    public var selectedTime: Float? {
        selectedIndex.map { items[$0].clock.time }
    }

    public private(set) var firedEvents: [Event] = []

    private var items: [Item]
    private var eligible: [Int]
    private var isEligible: [Bool]
    private var reconciledGeneration: Int?
    private var disablePending = false
    private var remaining: [Int]
    private var previousRandom: Int?
    private let authoredMode: String
    private let repeatsSequence: Bool
    private let playsInBackground: Bool
    private var sequenceStarted = false
    private var sequenceFinished = false
    private var requested: Int?
    private var refreshesPose = false
    private var active = false
    /// Original 140077e10 takes an inclusive range and the scene's existing Main+1cd0 MT19937.
    private let randomInteger: (Int32, Int32) -> Int32

    public static func items(path: String, assets: WPEParityProgramAssets)
        -> [(record: WPESceneJSONValue, options: [String: WPESceneJSONValue], clock: WPEParityPropertyAnimation)]? {
        guard let file = assets.json(path), case let .array(records)? = file["paths"] else { return nil }
        return records.compactMap { record in
            guard case .object = record, case let .object(authoredOptions)? = record["options"] else { return nil }
            // Camera items use a standalone native clock. Property-animation parent metadata is not read here.
            var options = authoredOptions
            options.removeValue(forKey: "parent")
            let clockProperty = WPESceneJSONValue.object(["animation": .object(["options": .object(options)])])
            guard let clock = WPEParityPropertyAnimation(property: clockProperty, valueType: .float) else { return nil }
            if case let .number(rate)? = options["rate"], Float(rate).isFinite {
                clock.rate = Float(rate)
            }
            return (record, options, clock)
        }
    }

    /// A missing/nonstring path, unreadable JSON or non-array `paths` produces no queue, as in 1401f2030.
    public init?(header: WPESceneObjectHeader, assets: WPEParityProgramAssets,
                 randomInteger: @escaping (Int32, Int32) -> Int32) {
        guard let objectID = header.id, let path = header.path,
              let records = Self.items(path: path, assets: assets) else { return nil }
        var items: [Item] = []
        for (record, options, clock) in records {
            var channels: [WPEParityPropertyAnimation?] = []
            for name in ["center", "eye", "up", "zoom", "fov"] {
                let count = name == "zoom" || name == "fov" ? 1 : 3
                for axis in 0 ..< count {
                    let raw = count == 1 ? record[name] : record[name]?["c\(axis)"]
                    guard case let .array(keys)? = raw, !keys.isEmpty else {
                        channels.append(nil)
                        continue
                    }
                    let property = WPESceneJSONValue.object(["animation": .object([
                        "options": .object(options), "c0": .array(keys),
                    ])])
                    channels.append(WPEParityPropertyAnimation(property: property, valueType: .float, sharingClock: clock))
                }
            }
            let visible = record["visible"]?["value"] ?? record["visible"]
            let id = if case let .number(number)? = record["id"] {
                WPEAuthoredInteger.exact(number, as: Int.self).map(String.init) ?? ""
            } else {
                ""
            }
            items.append(Item(visible: visible != .bool(false),
                              label: PathLabel(name: WPEParityProgramScene.string(record["name"]) ?? "", id: id),
                              clock: clock, timeOfDay: options["mode"] == .string("timeofday"), channels: channels))
        }
        self.objectID = objectID
        self.path = path
        self.items = items
        eligible = items.indices.filter { items[$0].visible }
        isEligible = items.map(\.visible)
        remaining = eligible
        authoredMode = header.sequentialQueue ? "sequential" : "random"
        repeatsSequence = header.repeatSequence
        disablesAfterCompletion = header.disableAfterCompletion
        playsInBackground = header.backgroundPlay
        self.randomInteger = randomInteger
    }

    public func advance(dt: Float, daytime: Float, world: simd_float4x4, orthographic: Bool, active: Bool,
                        state: inout WPEParitySceneState) -> Output? {
        firedEvents.removeAll(keepingCapacity: true)
        if reconciledGeneration != state.scriptFieldsGeneration {
            reconciledGeneration = state.scriptFieldsGeneration
            for index in items.indices {
                let visible = if case let .vector(value)? = state.scriptField("paths.\(index).visible", of: objectID) {
                    value.x != 0
                } else {
                    items[index].visible
                }
                if !visible, requested == index {
                    requested = nil
                }
                if !visible, selectedIndex == index, !sequenceFinished {
                    selectedIndex = nil
                }
                guard visible != isEligible[index] else { continue }
                isEligible[index] = visible
                if visible {
                    eligible.append(index)
                    remaining.append(index)
                } else {
                    eligible.removeAll { $0 == index }
                    remaining.removeAll { $0 == index }
                }
            }
        }
        func exhausted() -> Output? {
            if !repeatsSequence, sequenceStarted {
                sequenceFinished = true
                firedEvents.append(Event(type: "allpathscompleted", path: nil))
                disablePending = disablesAfterCompletion
            } else {
                selectedIndex = nil
            }
            return nil
        }
        self.active = active
        guard state.isAlive(objectID), state.isVisible(objectID), !eligible.isEmpty, playsInBackground || active
        else { return nil }
        guard !sequenceFinished else {
            guard refreshesPose, let index = selectedIndex else { return nil }
            refreshesPose = false
            return pose(index, world: world, orthographic: orthographic)
        }
        var started = false
        if let request = requested {
            requested = nil
            if let next = isEligible[request] ? request : select(state: state) {
                selectedIndex = next
                started = true
            }
        }
        if !started, let index = selectedIndex, items[index].clock.finished {
            if repeatsSequence {
                items[index].clock.resetFinished()
            }
            guard let next = select(state: state) else { return exhausted() }
            selectedIndex = next
            started = true
        } else if !started, selectedIndex == nil {
            guard let next = select(state: state) else { return exhausted() }
            selectedIndex = next
            started = true
        }
        guard let index = selectedIndex else { return nil }
        if started, !repeatsSequence {
            items[index].played = true
            sequenceStarted = true
        }
        let item = items[index]
        let wasFinished = item.clock.finished
        if case let .vector(rate)? = state.scriptField("paths.\(index).rate", of: objectID) {
            item.clock.rate = rate.x
        }
        item.clock.advance(dt: dt, daytime: daytime)
        let output = pose(index, world: world, orthographic: orthographic)
        let label = if case let .string(name)? = state.scriptField("paths.\(index).name", of: objectID) {
            PathLabel(name: name, id: item.label.id)
        } else {
            item.label
        }
        if started {
            firedEvents.append(Event(type: "pathstarted", path: label))
        }
        for event in item.clock.firedEvents {
            firedEvents.append(Event(type: "animationEvent", path: label, payloadJSON: event.payloadJSON))
        }
        if !wasFinished, item.clock.finished {
            firedEvents.append(Event(type: "pathcompleted", path: label))
        }
        return output
    }

    public func applyCompletionDisable(state: inout WPEParitySceneState, engine: WPEParityScriptEngine?) {
        guard disablePending else { return }
        disablePending = false
        if sequenceFinished {
            state.set(.visible, of: objectID, to: .zero)
            if let engine, engine.activeCameraID == objectID {
                engine.activeCameraIndex = -1
            }
        }
    }

    public func command(_ command: WPEParityScriptEngine.PathCommand, item index: Int, value: Float, visible: Bool,
                        cameraVisible: Bool, daytime: Float) -> Float? {
        guard items.indices.contains(index) else { return nil }
        let clock = items[index].clock
        let timeOfDay = items[index].timeOfDay
        switch command {
        case .play, .restart:
            guard visible else { return 0 }
            var switches = command == .restart || sequenceFinished || selectedIndex != index || requested == index
            if !timeOfDay {
                if command == .restart || clock.finished {
                    switches = true
                    clock.stop()
                }
                clock.play()
            }
            sequenceFinished = false
            refreshesPose = false
            requested = switches ? index : nil
            return 1
        case .pause:
            if !timeOfDay {
                clock.pause()
            }
        case .stop, .reset, .setFrame:
            guard !timeOfDay else { return 0 }
            switch command {
            case .stop:
                clock.stop()
            case .reset:
                let resumes = clock.isPlaying
                clock.stop()
                if resumes {
                    clock.play()
                }
            default:
                if clock.finished {
                    clock.play()
                    clock.pause()
                }
                clock.frame = max(min(value, Float(clock.frameCount)), 0)
            }
            if sequenceFinished, selectedIndex == index {
                refreshesPose = true
            }
        case .isPlaying:
            guard !timeOfDay else { return 1 }
            let playing = selectedIndex == index && cameraVisible && visible && !sequenceFinished
                && (active || playsInBackground) && clock.isPlaying
            return playing ? 1 : 0
        case .getFrame:
            return timeOfDay ? Float(clock.frameCount) * daytime : clock.frame
        case .fps:
            return clock.fps
        case .frameCount:
            return Float(clock.frameCount)
        case .duration:
            return clock.duration
        }
        return 0
    }

    private func pose(_ index: Int, world: simd_float4x4, orthographic: Bool) -> Output {
        let item = items[index]
        let length = item.clock.frameCount
        let time = item.clock.frame
        let frame = (time < Float(length) ? time : Float(length)) >= 0 ? (Float(length) <= time ? Float(length) : time) : 0
        let lower = min(max(Int(WPEParityNumericConversion.cvttsd2si(Double(frame))), 0), length - 1)
        let fraction = frame - Float(lower)
        let eye = SIMD3(world.columns.3.x, world.columns.3.y, world.columns.3.z)
        func normalized(_ vector: SIMD4<Float>) -> SIMD3<Float> {
            let length = sqrt((vector.y * vector.y + vector.x * vector.x) + vector.z * vector.z)
            let inverse: Float = 1 / length
            return SIMD3(vector.x * inverse, vector.y * inverse, vector.z * inverse)
        }
        func sample(_ channel: Int) -> Float? {
            item.channels[channel]?.value(frame: lower, next: lower + 1, fraction: fraction)?.x
        }
        var center = eye - normalized(world.columns.2) * 5
        var origin = eye
        var up = normalized(world.columns.1)
        for axis in 0 ..< 3 {
            if let value = sample(axis) {
                center[axis] = value
            }
            if let value = sample(3 + axis) {
                origin[axis] = value
            }
            if let value = sample(6 + axis) {
                up[axis] = value
            }
        }
        if orthographic {
            items[index].zoom = sample(9) ?? 1
        } else {
            items[index].fov = sample(10) ?? 50
        }
        let angles = WPEParityLayerTransform.angles(fromLookAt: WPEParityCamera.lookAt(eye: origin, center: center, up: up))
        return Output(origin: origin, angles: angles)
    }

    private func select(state: WPEParitySceneState) -> Int? {
        let mode = state.scriptField("queuemode", of: objectID) ?? .string(authoredMode)
        let sequential = mode == .string("sequential")
        for attempt in 0 ..< (sequential ? items.count : items.count * 2) {
            let index = sequential ? ((selectedIndex ?? -1) + 1 + attempt) % items.count : draw()
            if isEligible[index], repeatsSequence || !items[index].played {
                return index
            }
        }
        return nil
    }

    private func draw() -> Int {
        if remaining.isEmpty {
            remaining = eligible
        }
        let draw = randomInteger(0, Int32(remaining.count - 1))
        precondition(draw >= 0 && Int(draw) < remaining.count, "scene random consumer returned an invalid inclusive index")
        var position = Int(draw)
        if let previousRandom, remaining.count > 1 {
            while remaining[position] == previousRandom {
                position = (position + 1) % remaining.count
            }
        }
        let index = remaining.remove(at: position)
        previousRandom = index
        return index
    }
}
