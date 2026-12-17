import Foundation
import simd

struct WPEParityParticleLayerImage: Equatable, Sendable {
    static let multipliesColor = 0x10000
    static let resamplesEverySecond = 0x20000
    static let followsLayerMotion = 0x40000
    static let randomOffset = 0x80000

    var flags: Int
    var offsetMin: SIMD3<Float>
    var offsetMax: SIMD3<Float>

    init(_ entry: WPESceneJSONValue, flags: Int, is3D: Bool) {
        let offset: SIMD3<Float> = is3D ? .zero : SIMD3(5, 5, 0)
        self.flags = entry["flags"] == nil ? Self.multipliesColor : flags
        offsetMin = WPEParityParticleJSON.vector(entry["offsetmin"]) ?? -offset
        offsetMax = WPEParityParticleJSON.vector(entry["offsetmax"]) ?? offset
    }
}

public struct WPEParityParticleImageBinding: Hashable, Sendable {
    public let objectID: String
    public let emitter: Int
    public let layerID: String
    public let mask: String?

    public init(objectID: String, emitter: Int, layerID: String, mask: String?) {
        self.objectID = objectID
        self.emitter = emitter
        self.layerID = layerID
        self.mask = mask
    }

    public static func all(in document: WPESceneDocument) -> [WPEParityParticleImageBinding] {
        var bindings: [WPEParityParticleImageBinding] = []
        for object in document.resolvedObjectsJSON {
            guard let objectID = WPEParityProgramScene.string(object["id"]) ?? WPEParityProgramScene.numericID(object["id"])
            else { continue }
            for dependency in WPEParityProgramScene.array(object["dependencies"]) {
                guard WPEParityProgramScene.string(dependency["type"]) == "emitterimage",
                      let layerID = WPEParityProgramScene.numericID(dependency["id"]),
                      case let .number(index)? = dependency["index"],
                      let emitter = WPEAuthoredInteger.exact(index, as: Int.self) else { continue }
                bindings.append(WPEParityParticleImageBinding(objectID: objectID, emitter: emitter, layerID: layerID,
                                                              mask: WPEParityProgramScene.string(dependency["mask"])))
            }
        }
        return bindings
    }
}

public struct WPEParityParticleImagePoint: Equatable, Sendable {
    public var color: SIMD3<UInt8>
    public var position: SIMD2<Int16>
    public var bone: UInt8

    public init(color: SIMD3<UInt8>, position: SIMD2<Int16>, bone: UInt8 = 0xFF) {
        self.color = color
        self.position = position
        self.bone = bone
    }
}

public struct WPEParityParticleImage: Sendable {
    public var points: [WPEParityParticleImagePoint]
    public var world: simd_float4x4
    public var bones: [simd_float4x4]

    public init(points: [WPEParityParticleImagePoint], world: simd_float4x4, bones: [simd_float4x4] = []) {
        self.points = points
        self.world = world
        self.bones = bones
    }

    public static func assigningBones(to points: [WPEParityParticleImagePoint],
                                      model: WPEPuppetModel) -> [WPEParityParticleImagePoint] {
        var points = points
        let binds = bindWorld(of: model)
        var nearest = [Float](repeating: 0, count: points.count)
        var inside = [Bool](repeating: false, count: points.count)
        var contested = [Bool](repeating: false, count: points.count)
        for (bone, shape) in zip(binds.indices, model.boneShapes) {
            let frame = binds[bone] * shape.matrix
            let across = SIMD2(frame.columns.0.x, frame.columns.0.y), up = SIMD2(frame.columns.1.x, frame.columns.1.y)
            let center = SIMD2(frame.columns.3.x, frame.columns.3.y)
            let first = center + across * shape.size.x + up * shape.size.y
            let second = center - across * shape.size.x + up * shape.size.y
            let edge = second - first, side = center - across * shape.size.x - up * shape.size.y - second
            let edgeLength = simd_length_squared(edge), sideLength = simd_length_squared(side)
            for index in points.indices {
                let point = SIMD2(Float(points[index].position.x), Float(-Int32(points[index].position.y)))
                let along = simd_dot(point - first, edge), height = simd_dot(point - second, side)
                guard along < 0 || edgeLength < along || height < 0 || sideLength < height else {
                    if points[index].bone != 0xFF, inside[index] {
                        contested[index] = true
                    }
                    points[index].bone = UInt8(truncatingIfNeeded: bone)
                    inside[index] = true
                    continue
                }
                guard !inside[index] else { continue }
                var distance = along >= 0 ? 0 : -along
                if edgeLength < along, distance < along - edgeLength {
                    distance = along - edgeLength
                }
                if height < 0, distance < -height {
                    distance = -height
                }
                if sideLength < height, distance < height - sideLength {
                    distance = height - sideLength
                }
                if nearest[index] == 0 || distance < nearest[index] {
                    nearest[index] = distance
                    points[index].bone = UInt8(truncatingIfNeeded: bone)
                }
            }
        }
        let candidates = points.indices.filter { !contested[$0] }
        guard let first = candidates.first else {
            for index in points.indices where contested[index] {
                points[index].bone = 0xFF
            }
            return points
        }
        var lower = SIMD2(Int(points[first].position.x), Int(points[first].position.y)), upper = lower
        for index in candidates {
            let position = SIMD2(Int(points[index].position.x), Int(points[index].position.y))
            lower = simd_min(lower, position)
            upper = simd_max(upper, position)
        }
        let extent = upper &- lower &+ 1
        let cell = max(1, Int((Double(extent.x) * Double(extent.y) / Double(candidates.count)).squareRoot()))
        let grid = (extent &- 1) / cell &+ 1
        var buckets = [[Int]](repeating: [], count: grid.x * grid.y)
        for index in candidates {
            let at = (SIMD2(Int(points[index].position.x), Int(points[index].position.y)) &- lower) / cell
            buckets[at.y * grid.x + at.x].append(index)
        }
        for index in points.indices where contested[index] {
            let query = SIMD2(Int(points[index].position.x), Int(points[index].position.y)) &- lower
            let home = SIMD2(query.x >= 0 ? query.x / cell : (query.x + 1) / cell - 1,
                             query.y >= 0 ? query.y / cell : (query.y + 1) / cell - 1)
            let outside = max(0, -home.x, home.x - grid.x + 1, -home.y, home.y - grid.y + 1)
            let rings = max(abs(home.x), abs(home.x - grid.x + 1), abs(home.y), abs(home.y - grid.y + 1))
            var best = Float.greatestFiniteMagnitude, nearest = first
            func visit(row: Int, column: Int) {
                for other in buckets[row * grid.x + column] {
                    let delta = SIMD2(Float(points[other].position.x) - Float(points[index].position.x),
                                      Float(points[other].position.y) - Float(points[index].position.y))
                    let distance = simd_length_squared(delta)
                    if distance < best || (distance == best && other < nearest) {
                        best = distance
                        nearest = other
                    }
                }
            }
            for ring in outside ... rings {
                let sides = max(2 * ring, 1)
                for row in stride(from: home.y - ring, through: home.y + ring, by: sides) where row >= 0 && row < grid.y {
                    for column in stride(from: max(home.x - ring, 0), through: min(home.x + ring, grid.x - 1), by: 1) {
                        visit(row: row, column: column)
                    }
                }
                for column in stride(from: home.x - ring, through: home.x + ring, by: sides)
                    where column >= 0 && column < grid.x {
                    for row in stride(from: max(home.y - ring + 1, 0), through: min(home.y + ring - 1, grid.y - 1), by: 1) {
                        visit(row: row, column: column)
                    }
                }
                let reach = Float(ring * cell + 1)
                if reach * reach > best {
                    break
                }
            }
            points[index].bone = points[nearest].bone
        }
        return points
    }

    public static func skinning(of model: WPEPuppetModel, boneWorld: [simd_float4x4]) -> [simd_float4x4] {
        zip(boneWorld, bindWorld(of: model)).map { $0 * $1.inverse }
    }

    private static func bindWorld(of model: WPEPuppetModel) -> [simd_float4x4] {
        var world: [simd_float4x4] = []
        let elements = model.bones.contains { $0.worldBindMatrix != nil && $0.worldBindMatrix != $0.restMatrix }
        for bone in model.bones {
            let floats = elements ? bone.worldBindMatrix ?? bone.rawMatrix : bone.rawMatrix
            let local = WPEMdlParser.matrix(fromColumnMajorFloats: floats) ?? matrix_identity_float4x4
            world.append(bone.parentIndex.map { world[$0] * local } ?? local)
        }
        return world
    }

    public static func sampleSize(layer: SIMD2<Int>) -> (size: SIMD2<Int>, scale: Float) {
        var fitted = layer
        if layer.x > 3840 || layer.y > 2160 {
            let aspect = Float(layer.x) / Float(layer.y)
            fitted = aspect < Float(16) / 9 ? SIMD2(Int(aspect * 2160), 2160) : SIMD2(3840, Int(3840 / aspect))
        }
        let size = SIMD2(max(2, fitted.x / 4), max(2, fitted.y / 4))
        return (size, Float(layer.x) / Float(size.x))
    }

    public static func points(rgba: [UInt8], size: SIMD2<Int>, scale: Float,
                              layer: SIMD2<Int>) -> [WPEParityParticleImagePoint] {
        let half = SIMD2<Float>(Float(layer.x >> 1), Float(layer.y >> 1))
        let center = scale * 0.5
        var points: [WPEParityParticleImagePoint] = []
        for column in 0 ..< size.x {
            for row in 0 ..< size.y {
                let offset = (row * size.x + column) * 4
                guard rgba[offset + 3] > 126 else { continue }
                let x = Int32(scale * Float(column) - half.x + center)
                let y = Int32(scale * Float(row) - half.y + center)
                points.append(WPEParityParticleImagePoint(
                    color: SIMD3(rgba[offset], rgba[offset + 1], rgba[offset + 2]),
                    position: SIMD2(Int16(truncatingIfNeeded: x), Int16(truncatingIfNeeded: y))
                ))
            }
        }
        return points
    }
}

extension WPEParityParticleSystem {
    mutating func emitFromImage(_ emitter: WPEParityParticleEmitterConfig, _ layer: WPEParityParticleLayerImage,
                                source: WPEParityParticleImage, births: Int, dt: Float,
                                previous: (world: simd_float4x4, bones: [simd_float4x4])?) {
        let inverse = frameContext.worldSpace ? matrix_identity_float4x4 : frameContext.objectMatrix.inverse
        let current = inverse * source.world
        let before = previous ?? (source.world, source.bones)
        let previousWorld = inverse * before.world
        let interval = frameContext.frametime ?? dt
        func skinned(_ sample: SIMD4<Float>, bone: UInt8, by bones: [simd_float4x4]) -> SIMD4<Float> {
            bone != 0xFF && Int(bone) < bones.count ? bones[Int(bone)] * sample : sample
        }
        for _ in 0 ..< births {
            let point = source.points[Int(rng.integer(0, Int32(source.points.count - 1)))]
            var offset = SIMD3<Float>.zero
            if layer.flags & WPEParityParticleLayerImage.randomOffset != 0 {
                let range = layer.offsetMax - layer.offsetMin
                offset.x = rng.unit() * range.x + layer.offsetMin.x
                offset.y = rng.unit() * range.y + layer.offsetMin.y
                offset.z = rng.unit() * range.z + layer.offsetMin.z
            }
            let sample = SIMD4(Float(point.position.x) + offset.x, Float(-Int32(point.position.y)) + offset.y,
                               offset.z + 0, 1)
            let moved = current * skinned(sample, bone: point.bone, by: source.bones)
            let position = SIMD3(moved.x, moved.y, moved.z)
            let color = layer.flags & WPEParityParticleLayerImage.multipliesColor != 0
                ? SIMD3<Float>(point.color) / 255 : SIMD3(repeating: 1)
            var velocity = SIMD3<Float>.zero
            if layer.flags & WPEParityParticleLayerImage.followsLayerMotion != 0 {
                let start = previousWorld * skinned(sample, bone: point.bone, by: before.bones)
                let speed = rng.unit() * (emitter.speedMax - emitter.speedMin) + emitter.speedMin
                if interval > 0 {
                    velocity = (position - SIMD3(start.x, start.y, start.z)) / interval * speed
                }
            }
            spawn(emitter, launch: (position, velocity), colorScale: color)
        }
    }
}
