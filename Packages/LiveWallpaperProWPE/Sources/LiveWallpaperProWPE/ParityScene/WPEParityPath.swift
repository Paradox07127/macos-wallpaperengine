import Foundation
import simd

public struct WPEParityPath: Hashable, Sendable {
    public enum Mode: Int, Hashable, Sendable {
        case automatic = 0, mirrored, free, sharp
    }

    public struct Point: Hashable, Sendable {
        public var id: UInt64
        public var mode: Mode
        public var position: SIMD3<Float>
        public var incoming: SIMD3<Float>
        public var outgoing: SIMD3<Float>

        public init(id: UInt64, mode: Mode = .automatic, position: SIMD3<Float>, incoming: SIMD3<Float> = .zero,
                    outgoing: SIMD3<Float> = .zero) {
            self.id = id
            self.mode = mode
            self.position = position
            self.incoming = incoming
            self.outgoing = outgoing
        }
    }

    public struct Sample: Hashable, Sendable {
        public var position: SIMD3<Float>
        public var tangent: SIMD3<Float>
        public var distance: Float
    }

    public var points: [Point] {
        didSet { samples = Self.samples(points: points, closed: closed, quality: quality) }
    }

    public var closed: Bool {
        didSet { samples = Self.samples(points: points, closed: closed, quality: quality) }
    }

    public var quality: Int {
        didSet { samples = Self.samples(points: points, closed: closed, quality: quality) }
    }

    public private(set) var samples: [Sample]

    static let epsilon = Float.ulpOfOne

    public init(points: [Point], closed: Bool, quality: Int) {
        self.points = points
        self.closed = closed
        self.quality = quality
        samples = Self.samples(points: points, closed: closed, quality: quality)
    }

    public init(json: Any?, quality: Int = 1) {
        guard let root = json as? [String: Any] else {
            self.init(points: [], closed: false, quality: quality)
            return
        }
        let closed = WPEValueParser.strictBool(root["closed"]) ?? false
        guard let entries = root["points"] as? [Any] else {
            self.init(points: [Point(id: 1, position: .zero), Point(id: 2, position: SIMD3(200, 0, 0))],
                      closed: closed, quality: quality)
            return
        }
        func id(_ entry: [String: Any]) -> UInt64? {
            guard let number = entry["id"] as? NSNumber, WPEValueParser.strictBool(number) == nil else { return nil }
            return UInt64(exactly: number.doubleValue)
        }
        func vector(_ raw: Any?) -> SIMD3<Float>? {
            WPEValueParser.vector3(raw).map { SIMD3<Float>($0) }
        }
        var authored = Set(entries.compactMap { ($0 as? [String: Any]).flatMap(id) })
        var assigned: Set<UInt64> = []
        var next: UInt64 = 1
        var points: [Point] = []
        for case let entry as [String: Any] in entries where points.count < 1024 {
            guard let position = vector(entry["position"]) else { continue }
            var point = Point(id: 0, position: position, incoming: vector(entry["incoming"]) ?? .zero,
                              outgoing: vector(entry["outgoing"]) ?? .zero)
            if let mode = WPEValueParser.int(entry["mode"]).flatMap(Mode.init(rawValue:)) {
                point.mode = mode
            }
            if let authoredID = id(entry), authoredID != 0, assigned.insert(authoredID).inserted {
                point.id = authoredID
            } else {
                while authored.contains(next) {
                    next += 1
                }
                point.id = next
                authored.insert(next)
                assigned.insert(next)
                next += 1
            }
            if point.mode == .mirrored {
                if !(entry["outgoing"] is [String: Any]), simd_length_squared(point.outgoing) <= Self.epsilon {
                    point.outgoing = -point.incoming
                }
                point.incoming = -point.outgoing
            }
            points.append(point)
        }
        if points.isEmpty {
            points = [Point(id: 1, position: .zero), Point(id: 2, position: SIMD3(200, 0, 0))]
        }
        self.init(points: points, closed: closed, quality: quality)
    }

    public init(jsonText: String, quality: Int) {
        let json = try? JSONSerialization.jsonObject(with: Data(jsonText.utf8), options: [.fragmentsAllowed])
        self.init(json: json, quality: quality)
    }

    public func json(merging cached: Any?) -> [String: Any] {
        var root = cached as? [String: Any] ?? [:]
        var authored: [UInt64: [String: Any]] = [:]
        for case let entry as [String: Any] in root["points"] as? [Any] ?? [] {
            if let number = entry["id"] as? NSNumber, WPEValueParser.strictBool(number) == nil,
               let id = UInt64(exactly: number.doubleValue) {
                authored[id] = entry
            }
        }
        func text(_ vector: SIMD3<Float>) -> String {
            [vector.x, vector.y, vector.z].map { "\($0)".replacingOccurrences(of: ".0", with: "", options: .anchored.union(.backwards)) }
                .joined(separator: " ")
        }
        root["closed"] = closed
        root["points"] = points.map { point -> [String: Any] in
            var entry = authored[point.id] ?? [:]
            entry["id"] = point.id
            entry["position"] = text(point.position)
            entry["mode"] = point.mode.rawValue
            if point.mode == .mirrored || point.mode == .free {
                entry["incoming"] = text(point.incoming)
                entry["outgoing"] = text(point.outgoing)
            } else {
                entry["incoming"] = nil
                entry["outgoing"] = nil
            }
            return entry
        }
        return root
    }

    public var length: Float {
        samples.last?.distance ?? 0
    }

    public var resolvedPoints: [Point] {
        Self.resolvedHandles(points, closed: closed)
    }

    static func resolvedHandles(_ points: [Point], closed: Bool) -> [Point] {
        var resolved = points
        let count = points.count
        for index in points.indices {
            let current = points[index]
            switch current.mode {
            case .sharp:
                resolved[index].incoming = .zero
                resolved[index].outgoing = .zero
            case .mirrored:
                resolved[index].incoming = -current.outgoing
            case .free:
                break
            case .automatic:
                let wraps = closed && count >= 2
                let previous: SIMD3<Float>? = index > 0 ? points[index - 1].position
                    : wraps ? points[count - 1].position : nil
                let next: SIMD3<Float>? = index + 1 < count ? points[index + 1].position
                    : wraps ? points[0].position : nil
                let reflected: SIMD3<Float>? = !closed && count > 2
                    ? index == 0 ? points[2].position : index == count - 1 ? points[index - 2].position : nil
                    : nil
                let position = current.position
                let into: SIMD3<Float>
                let outOf: SIMD3<Float>
                switch (previous, next) {
                case let (previous?, next?):
                    (into, outOf) = (position - previous, next - position)
                case let (previous?, nil):
                    (into, outOf) = (position - previous, position - previous)
                case let (nil, next?):
                    (into, outOf) = (next - position, next - position)
                case (nil, nil):
                    (into, outOf) = (.zero, .zero)
                }
                let a = simd_length(into)
                let b = simd_length(outOf)
                let tangent: SIMD3<Float>
                if previous == nil, let reflected, b > epsilon, let next {
                    let across = reflected - next
                    tangent = mirror(blend(outOf, b, across, simd_length(across)), across: outOf / b)
                } else if next == nil, let reflected, a > epsilon, let previous {
                    let across = previous - reflected
                    tangent = mirror(blend(across, simd_length(across), into, a), across: into / a)
                } else {
                    tangent = blend(into, a, outOf, b)
                }
                let inWeight = (min(max(simd_dot(tangent, into) / max(a, epsilon), 0), 1) + 1) * 1.5
                let outWeight = (min(max(simd_dot(tangent, outOf) / max(b, epsilon), 0), 1) + 1) * 1.5
                resolved[index].incoming = -tangent * (a / inWeight)
                resolved[index].outgoing = tangent * (b / outWeight)
            }
        }
        return resolved
    }

    private static func blend(_ first: SIMD3<Float>, _ firstLength: Float, _ second: SIMD3<Float>,
                              _ secondLength: Float) -> SIMD3<Float> {
        guard firstLength > epsilon else {
            return secondLength > epsilon ? second / secondLength : .zero
        }
        guard secondLength > epsilon else { return first / firstLength }
        let sum = firstLength + secondLength
        let direction = first * (secondLength / (sum * firstLength)) + second * (firstLength / (sum * secondLength))
        let length = simd_length(direction)
        return length <= epsilon ? .zero : direction / length
    }

    private static func mirror(_ tangent: SIMD3<Float>, across normal: SIMD3<Float>) -> SIMD3<Float> {
        let flipped = -tangent
        return flipped - normal * (2 * simd_dot(flipped, normal))
    }

    static func subdivisionDepth(segments: Int) -> Int {
        (0 ... 10).last { segments * ((1 << $0) + 1) <= 65536 } ?? 0
    }

    private static func derivative(_ curve: [SIMD3<Float>], at t: Float) -> SIMD3<Float> {
        let u = 1 - t
        let derivative = (curve[1] - curve[0]) * (u * 3 * u) + (curve[2] - curve[1]) * (u * 6 * t)
            + (curve[3] - curve[2]) * (t * 3 * t)
        guard simd_length_squared(derivative) <= epsilon else { return derivative }
        let chord = t >= 0.5 ? curve[3] - curve[1] : curve[2] - curve[0]
        return simd_length_squared(chord) <= epsilon ? curve[3] - curve[0] : chord
    }

    private static func append(_ position: SIMD3<Float>, _ tangent: SIMD3<Float>, to samples: inout [Sample]) {
        guard position.x.isFinite, position.y.isFinite, position.z.isFinite else { return }
        let previous = samples.last
        let distance = previous.map { simd_distance(position, $0.position) + $0.distance } ?? 0
        guard distance.isFinite else { return }
        var direction = tangent
        var squared = simd_length_squared(direction)
        if !squared.isFinite || squared <= epsilon {
            direction = previous.map { position - $0.position } ?? SIMD3(1, 0, 0)
            squared = simd_length_squared(direction)
            if squared <= epsilon {
                direction = previous?.tangent ?? SIMD3(1, 0, 0)
                squared = simd_length_squared(direction)
            }
        }
        samples.append(Sample(position: position, tangent: direction / squared.squareRoot(), distance: distance))
    }

    private static func subdivide(_ curve: [SIMD3<Float>], depth: Int, distance: Float, sine: Float,
                                  into samples: inout [Sample]) {
        func flat() -> Bool {
            let chord = curve[3] - curve[0]
            func aligned(_ direction: SIMD3<Float>) -> Bool {
                simd_dot(direction, chord) >= 0
                    && simd_length_squared(simd_cross(direction, chord))
                    <= simd_length_squared(chord) * simd_length_squared(direction) * sine
            }
            return segmentDistanceSquared(curve[1], curve[0], curve[3]) <= distance
                && segmentDistanceSquared(curve[2], curve[0], curve[3]) <= distance
                && aligned(derivative(curve, at: 0)) && aligned(derivative(curve, at: 1))
        }
        if depth == 0 || flat() {
            append(curve[3], derivative(curve, at: 1), to: &samples)
            return
        }
        let p01 = (curve[0] + curve[1]) * 0.5
        let p12 = (curve[1] + curve[2]) * 0.5
        let p23 = (curve[2] + curve[3]) * 0.5
        let p012 = (p01 + p12) * 0.5
        let p123 = (p12 + p23) * 0.5
        let middle = (p012 + p123) * 0.5
        subdivide([curve[0], p01, p012, middle], depth: depth - 1, distance: distance, sine: sine, into: &samples)
        subdivide([middle, p123, p23, curve[3]], depth: depth - 1, distance: distance, sine: sine, into: &samples)
    }

    private static func segmentDistanceSquared(_ point: SIMD3<Float>, _ start: SIMD3<Float>,
                                               _ end: SIMD3<Float>) -> Float {
        let chord = end - start
        let squared = simd_length_squared(chord)
        let u = squared <= epsilon ? 0 : min(max(simd_dot(point - start, chord) / squared, 0), 1)
        return simd_length_squared(point - (start + chord * u))
    }

    static func samples(points: [Point], closed: Bool, quality: Int) -> [Sample] {
        guard !points.isEmpty else { return [] }
        let handles = resolvedHandles(points, closed: closed)
        let segments = handles.count < 2 ? 0 : handles.count - (closed ? 0 : 1)
        let depth = subdivisionDepth(segments: segments)
        let scale = Float(1 << (2 - min(max(quality, 0), 2)))
        let factor = scale * scale
        func curve(_ index: Int) -> [SIMD3<Float>] {
            let from = handles[index]
            let to = handles[(index + 1) % handles.count]
            return [from.position, from.position + from.outgoing, to.position + to.incoming, to.position]
        }
        var samples: [Sample] = []
        append(handles[0].position, segments > 0 ? derivative(curve(0), at: 0) : SIMD3(1, 0, 0), to: &samples)
        for index in 0 ..< segments {
            let segment = curve(index)
            if index > 0 {
                append(segment[0], derivative(segment, at: 0), to: &samples)
            }
            subdivide(segment, depth: depth, distance: 0.0625 * factor, sine: 0.0025 * factor, into: &samples)
        }
        return samples
    }

    public func sample(at t: Float, wrap: Bool) -> (position: SIMD3<Float>, tangent: SIMD3<Float>) {
        guard let last = samples.last else { return (.zero, SIMD3(1, 0, 0)) }
        var t = t.isFinite ? t : 0
        t = closed && wrap ? t - t.rounded(.down) : min(max(t, 0), 1)
        let distance = t * last.distance
        let index = samples.firstIndex { distance <= $0.distance } ?? samples.count
        guard index > 0, index < samples.count else {
            let sample = samples[min(index, samples.count - 1)]
            return (sample.position, sample.tangent)
        }
        let from = samples[index - 1]
        let to = samples[index]
        let span = to.distance - from.distance
        let f = span <= Self.epsilon ? 0 : (distance - from.distance) / span
        let tangent = from.tangent * (1 - f) + to.tangent * f
        let squared = simd_length_squared(tangent)
        return (from.position * (1 - f) + to.position * f,
                squared <= Self.epsilon ? to.tangent : tangent / squared.squareRoot())
    }

    public func closestPoint(to point: SIMD3<Float>, start: Float = 0, end: Float = 1) -> Float? {
        let total = length
        let low = min(start, end) * total
        let high = max(start, end) * total
        var best: (distance: Float, along: Float)?
        for (from, to) in zip(samples, samples.dropFirst()) {
            guard low <= to.distance, from.distance <= high, from.distance < to.distance else { continue }
            let chord = to.position - from.position
            let squared = simd_length_squared(chord)
            let span = to.distance - from.distance
            var u = squared > 1e-12 ? simd_dot(point - from.position, chord) / squared : 0
            u = min(min((high - from.distance) / span, 1), max(max((low - from.distance) / span, 0), u))
            let distance = simd_length_squared(point - (from.position + chord * u))
            if distance < best?.distance ?? .greatestFiniteMagnitude {
                best = (distance, from.distance + u * span)
            }
        }
        return best.map { $0.along / total }
    }

    public func range(progress: Float, length: Float, alignStart: Bool, alignEnd: Bool) -> (start: Float, end: Float) {
        let total = self.length
        let p = min(max(progress, 0), 1)
        if closed {
            let end = p == 1 ? 0 : p * total
            return (end - length, end)
        }
        let start = (1 - p) * (alignStart ? 0 : -length) + (alignEnd ? total - length : total) * p
        let end = (1 - p) * (alignStart ? length : 0) + (alignEnd ? total : total + length) * p
        return (start, end)
    }

    public func followMatrix(progress: Float, align: Bool) -> simd_float4x4 {
        let sample = sample(at: progress, wrap: true)
        let angle = atan2(sample.tangent.y, sample.tangent.x)
        var matrix = align ? simd_float4x4(simd_quatf(angle: angle, axis: SIMD3(0, 0, 1))) : matrix_identity_float4x4
        matrix.columns.3 = SIMD4(sample.position, 1)
        return matrix
    }
}

public struct WPEParityPathDeform: Hashable, Sendable {
    public struct Vertex: Hashable, Sendable {
        public var position: SIMD3<Float>
        public var normal: SIMD3<Float>
        public var tangent: SIMD4<Float>
        public var texcoord: SIMD2<Float>
        public var pathDistance: SIMD2<Float>
    }

    public struct Mesh: Hashable, Sendable {
        public var vertices: [Vertex]
        public var indices: [UInt32]
    }

    public struct Ribbon: Equatable, Sendable {
        public var model: simd_float4x4
        public var eye: SIMD3<Float>

        public init(model: simd_float4x4, eye: SIMD3<Float>) {
            self.model = model
            self.eye = eye
        }
    }

    public var path: WPEParityPath
    public var source: String
    public var mode: Int32
    public var orientation: Int32
    public var progress: Float
    public var alignStart: Bool
    public var alignEnd: Bool
    public var width: Float
    public var length: Float
    public var feather: Float
    public var layerSize: SIMD2<Float>
    public var uvScale: SIMD2<Float>

    public init(path: WPEParityPath, source: String = "", mode: Int32 = 0, orientation: Int32 = 0, progress: Float = 1,
                alignStart: Bool = true, alignEnd: Bool = true, width: Float = 0, length: Float = 0,
                feather: Float = 0, layerSize: SIMD2<Float>, uvScale: SIMD2<Float> = .one) {
        self.path = path
        self.source = source
        self.mode = mode
        self.orientation = orientation
        self.progress = progress
        self.alignStart = alignStart
        self.alignEnd = alignEnd
        self.width = width
        self.length = length
        self.feather = feather
        self.layerSize = layerSize
        self.uvScale = uvScale
    }

    public var reveal: SIMD2<Float> {
        guard mode == 2 else { return SIMD2(-1, 0) }
        let p = min(max(progress, 0), 1)
        let fade = max(feather, 0)
        let total = path.length
        return SIMD2(min(p * (fade + total), total), min((1 - p) * (fade + total), fade))
    }

    public func mesh(ribbon: Ribbon? = nil) -> Mesh? {
        let total = path.length
        let wraps = mode == 0 && path.closed && total > 0
        let across = width > 0 ? min(width, 1e8) : layerSize.y
        var along = length > 0 ? min(length, 1e8) : layerSize.x
        if wraps {
            along = min(along, total)
        }
        guard across > 0, along > 0 else { return nil }
        let (start, end): (Float, Float) = switch mode {
        case 0: path.range(progress: progress, length: along, alignStart: alignStart, alignEnd: alignEnd)
        case 2: (0, total)
        default: (0, min(max(progress, 0), 1) * total)
        }
        var facing: (inverse: simd_float3x3, sign: Float)?
        if let ribbon, orientation == 1 {
            let model = simd_float3x3(SIMD3(ribbon.model.columns.0.x, ribbon.model.columns.0.y, ribbon.model.columns.0.z),
                                      SIMD3(ribbon.model.columns.1.x, ribbon.model.columns.1.y, ribbon.model.columns.1.z),
                                      SIMD3(ribbon.model.columns.2.x, ribbon.model.columns.2.y, ribbon.model.columns.2.z))
            let determinant = model.determinant
            guard determinant != 0 else { return nil }
            facing = (model.inverse, determinant >= 0 ? 1 : -1)
        }
        let span = end - start
        var vertices: [Vertex] = []
        func section(_ distance: Float, _ along: Float, _ position: SIMD3<Float>, _ tangent: SIMD3<Float>) {
            var side = SIMD3<Float>(-tangent.y, tangent.x, 0)
            var normal = SIMD3<Float>(0, 0, 1)
            var sign: Float = 1
            if let ribbon, let facing {
                let worldTangent = simd_normalize((ribbon.model * SIMD4(tangent, 0)).xyz)
                let toEye = ribbon.eye - (ribbon.model * SIMD4(position, 1)).xyz
                var worldSide = simd_cross(toEye, worldTangent)
                if simd_length_squared(worldSide) < max(simd_length_squared(toEye) * 1e-12, 1e-12) {
                    let axis = abs(worldTangent.y) >= 0.999 ? SIMD3<Float>(0, 0, 1) : SIMD3<Float>(0, 1, 0)
                    worldSide = simd_cross(axis, worldTangent)
                }
                side = simd_normalize(facing.inverse * worldSide)
                sign = facing.sign
                normal = simd_normalize(simd_cross(tangent, side)) * sign
            }
            for (edge, offset) in [Float(0.5), -0.5].enumerated() {
                vertices.append(Vertex(position: position + side * (offset * across), normal: normal,
                                       tangent: SIMD4(tangent, sign), texcoord: SIMD2(along, Float(edge)),
                                       pathDistance: SIMD2(wraps ? distance - start : distance, 0)))
            }
        }
        func samples(offset: Float) {
            let low = wraps ? start : max(start, 0)
            for sample in path.samples where low < offset + sample.distance {
                let distance = offset + sample.distance
                guard distance < end else { return }
                section(distance, (distance - start) / span, sample.position, sample.tangent)
            }
        }
        let head = path.sample(at: total > 0 ? start / total : 0, wrap: wraps)
        section(start, 0, head.position, head.tangent)
        if !wraps, start < 0, end > 0 {
            let origin = path.sample(at: 0, wrap: false)
            section(0, -start / span, origin.position, origin.tangent)
        }
        if wraps, start < 0 {
            samples(offset: -total)
        }
        samples(offset: 0)
        let tail = path.sample(at: total > 0 ? end / total : 0, wrap: wraps)
        section(end, 1, tail.position, tail.tangent)
        var indices: [UInt32] = []
        for quad in stride(from: 0, to: vertices.count - 2, by: 2) {
            let first = UInt32(quad)
            indices += [first, first + 1, first + 2, first + 2, first + 1, first + 3]
        }
        return Mesh(vertices: vertices, indices: indices)
    }

    var combos: [String: Int] {
        ["PATHDEFORMATION": 1]
    }

    var constants: [String: [Double]] {
        ["pathdeformationuvscale": [Double(uvScale.x), Double(uvScale.y)],
         "pathdeformationreveal": [Double(reveal.x), Double(reveal.y)]]
    }
}

private extension SIMD4 where Scalar == Float {
    var xyz: SIMD3<Float> {
        SIMD3(x, y, z)
    }
}
