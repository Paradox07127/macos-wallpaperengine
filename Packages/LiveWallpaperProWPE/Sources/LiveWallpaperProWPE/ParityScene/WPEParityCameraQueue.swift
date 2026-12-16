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
    }

    private struct Item {
        let visible: Bool
        let label: PathLabel
        let clock: WPEParityPropertyAnimation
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
    private var remaining: [Int]
    private var previousRandom: Int?
    private let authoredMode: String
    private let repeatsSequence: Bool
    private let playsInBackground: Bool
    private var sequenceStarted = false
    private var sequenceFinished = false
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
            return WPEParityPropertyAnimation(property: clockProperty, valueType: .float).map { (record, options, $0) }
        }
    }

    /// A missing/nonstring path, unreadable JSON or non-array `paths` produces no queue, as in 1401f2030.
    public init?(header: WPESceneObjectHeader, assets: WPEParityProgramAssets,
                 randomInteger: @escaping (Int32, Int32) -> Int32) {
        guard let objectID = header.id, let path = header.path,
              let records = Self.items(path: path, assets: assets) else { return nil }
        var items: [Item] = []
        for (record, options, clock) in records {
            if case let .number(rate)? = options["rate"], Float(rate).isFinite {
                clock.rate = Float(rate)
            }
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
                              clock: clock, channels: channels))
        }
        self.objectID = objectID
        self.path = path
        self.items = items
        eligible = items.indices.filter { items[$0].visible }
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
        for index in items.indices {
            let visible = if case let .vector(value)? = state.scriptField("paths.\(index).visible", of: objectID) {
                value.x != 0
            } else {
                items[index].visible
            }
            guard visible != eligible.contains(index) else { continue }
            if visible {
                eligible.append(index)
                remaining.append(index)
            } else {
                eligible.removeAll { $0 == index }
                remaining.removeAll { $0 == index }
                if selectedIndex == index, !sequenceFinished {
                    selectedIndex = nil
                }
            }
        }
        guard state.isAlive(objectID), state.isVisible(objectID), !eligible.isEmpty, playsInBackground || active,
              !sequenceFinished else { return nil }
        var started = false
        if let index = selectedIndex, items[index].clock.finished {
            if repeatsSequence {
                items[index].clock.resetFinished()
            }
            guard let next = select(state: state) else {
                if !repeatsSequence, sequenceStarted {
                    sequenceFinished = true
                    firedEvents.append(Event(type: "allpathscompleted", path: nil))
                    if disablesAfterCompletion {
                        state.set(.visible, of: objectID, to: .zero)
                    }
                } else {
                    selectedIndex = nil
                }
                return nil
            }
            selectedIndex = next
            started = true
        } else if selectedIndex == nil {
            guard let next = select(state: state) else { return nil }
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
        item.clock.advance(dt: dt, daytime: daytime, collectEvents: false)
        let length = item.clock.frameCount
        let frame = min(max(item.clock.frame, 0), Float(length))
        let lower = min(max(Int(frame), 0), length - 1)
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
        if started {
            firedEvents.append(Event(type: "pathstarted", path: item.label))
        }
        if !wasFinished, item.clock.finished {
            firedEvents.append(Event(type: "pathcompleted", path: item.label))
        }
        let angles = WPEParityLayerTransform.angles(fromLookAt: WPEParityCamera.lookAt(eye: origin, center: center, up: up))
        return Output(origin: origin, angles: angles)
    }

    private func select(state: WPEParitySceneState) -> Int? {
        let mode = state.scriptField("queuemode", of: objectID) ?? .string(authoredMode)
        let sequential = mode == .string("sequential")
        for attempt in 0 ..< (sequential ? items.count : items.count * 2) {
            let index = sequential ? ((selectedIndex ?? -1) + 1 + attempt) % items.count : draw()
            if eligible.contains(index), repeatsSequence || !items[index].played {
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
