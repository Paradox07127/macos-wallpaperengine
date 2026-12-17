import simd

struct WPEParityParticleCollisionModelOperator: Equatable, Sendable {
    var index: Int
    var response: WPEParityParticleCollisionResponse
}

struct WPEParityParticleStaticCollisionOperator: Equatable, Sendable {
    var index: Int
    var precision: Float
    var response: WPEParityParticleCollisionResponse
}

public struct WPEParityParticleCollisionModelBinding: Hashable, Sendable {
    public let objectID: String
    public let index: Int
    public let modelID: String
    public let isStatic: Bool

    public init(objectID: String, index: Int, modelID: String, isStatic: Bool = false) {
        self.objectID = objectID
        self.index = index
        self.modelID = modelID
        self.isStatic = isStatic
    }

    public static func all(in document: WPESceneDocument) -> [WPEParityParticleCollisionModelBinding] {
        var bindings: [WPEParityParticleCollisionModelBinding] = []
        for object in document.resolvedObjectsJSON {
            guard let objectID = WPEParityProgramScene.string(object["id"]) ?? WPEParityProgramScene.numericID(object["id"])
            else { continue }
            for dependency in WPEParityProgramScene.array(object["dependencies"]) {
                let type = WPEParityProgramScene.string(dependency["type"])
                guard type == "collisionmodel" || type == "collisionmodelstatic",
                      let modelID = WPEParityProgramScene.numericID(dependency["id"]),
                      case let .number(index)? = dependency["index"],
                      let slot = WPEAuthoredInteger.exact(index, as: Int.self) else { continue }
                bindings.append(WPEParityParticleCollisionModelBinding(objectID: objectID, index: slot, modelID: modelID,
                                                                       isStatic: type == "collisionmodelstatic"))
            }
        }
        return bindings
    }
}

public struct WPEParityParticleCollisionModel: Sendable {
    public var minimum: SIMD3<Float>
    public var maximum: SIMD3<Float>
    public var world: simd_float4x4
    public var bones: [simd_float4x4] = []
    let shapes: [WPEPuppetBoneShape]

    typealias Capsule = (start: SIMD3<Float>, direction: SIMD3<Float>, length: Float, radius: Float)

    static func includedMeshes(of model: WPEPuppetModel) -> [Bool] {
        var included = [Bool](repeating: true, count: model.meshes.count)
        for group in model.meshGroups {
            for mesh in group.meshSets.joined() where included.indices.contains(mesh) {
                included[mesh] = false
            }
        }
        for group in model.meshGroups where Int(group.selection) < group.meshSets.count {
            for mesh in group.meshSets[Int(group.selection)] where included.indices.contains(mesh) {
                included[mesh] = true
            }
        }
        return included
    }

    public init(model: WPEPuppetModel, world: simd_float4x4 = matrix_identity_float4x4) {
        var minimum = SIMD3<Float>(repeating: .greatestFiniteMagnitude)
        var maximum = SIMD3<Float>(repeating: -.greatestFiniteMagnitude)
        for (mesh, kept) in zip(model.meshes, Self.includedMeshes(of: model)) where kept {
            guard let bounds = mesh.bounds else { continue }
            minimum = simd_min(minimum, bounds.minimum)
            maximum = simd_max(maximum, bounds.maximum)
        }
        if maximum.x <= minimum.x {
            minimum = SIMD3(repeating: -131_072)
            maximum = SIMD3(repeating: 131_072)
        }
        self.minimum = minimum
        self.maximum = maximum
        self.world = world
        shapes = Array(model.boneShapes.prefix(model.bones.count))
        if !shapes.isEmpty {
            bones = WPEParityPuppetAnimator(model: model, layers: []).boneWorld
        }
    }

    func capsules(in space: simd_float4x4) -> [Capsule] {
        guard !shapes.isEmpty else { return [capsule(in: space)] }
        return shapes.enumerated().map { index, shape in
            let transform = space * world * (index < bones.count ? bones[index] : matrix_identity_float4x4) * shape.matrix
            guard simd_length_squared(shape.size) >= 0.01 else {
                return Self.capsule(axis: SIMD3(0, 1, 0), halfLength: 0, radial: .zero, center: .zero, transform: transform)
            }
            let segment = Self.segment(half: shape.size)
            return Self.capsule(axis: segment.axis, halfLength: segment.halfLength, radial: segment.radial, center: .zero,
                                transform: transform)
        }
    }

    func capsule(in space: simd_float4x4) -> Capsule {
        let half = (maximum - minimum) * 0.5
        let segment = Self.segment(half: half)
        return Self.capsule(axis: segment.axis, halfLength: segment.halfLength, radial: segment.radial,
                            center: minimum + half, transform: space * world)
    }

    private static func segment(half: SIMD3<Float>) -> (axis: SIMD3<Float>, halfLength: Float, radial: SIMD3<Float>) {
        var major: SIMD3<Float>, minor: SIMD3<Float>
        if half.y * half.y <= half.x * half.x {
            major = SIMD3(half.x, 0, 0)
            minor = SIMD3(0, half.y, 0)
        } else {
            major = SIMD3(0, half.y, 0)
            minor = SIMD3(half.x, 0, 0)
        }
        var other = SIMD3<Float>(0, 0, half.z)
        if half.z * half.z > simd_length_squared(major) {
            swap(&major, &other)
        }
        let radial = simd_length_squared(other) <= simd_length_squared(minor) ? minor : other
        let span = simd_reduce_add(major)
        return (major / span, span - simd_reduce_add(radial), radial)
    }

    private static func capsule(axis: SIMD3<Float>, halfLength: Float, radial: SIMD3<Float>, center: SIMD3<Float>,
                                transform: simd_float4x4) -> Capsule {
        func point(_ local: SIMD3<Float>) -> SIMD3<Float> {
            let moved = transform * SIMD4(local, 1)
            return SIMD3(moved.x, moved.y, moved.z)
        }
        func turned(_ local: SIMD3<Float>) -> SIMD3<Float> {
            let moved = transform * SIMD4(local, 0)
            return SIMD3(moved.x, moved.y, moved.z)
        }
        let start = point(center + axis * -halfLength)
        let direction = turned(axis)
        return (start, direction * (1 / simd_length(direction)), simd_length(point(center + axis * halfLength) - start),
                simd_length(turned(radial)))
    }
}

public struct WPEParityParticleStaticCollisionModel: Sendable {
    struct Triangle: Sendable {
        var a: SIMD3<Float>
        var ab: SIMD3<Float>
        var ac: SIMD3<Float>
        var normal: SIMD3<Float>
        var minimum: SIMD3<Float>
        var maximum: SIMD3<Float>
    }

    struct Node: Sendable {
        var minimum: SIMD3<Float>
        var maximum: SIMD3<Float>
        var start: Int
        var count: Int
        var right: Int
    }

    public var world: simd_float4x4
    let triangles: [Triangle]
    let nodes: [Node]

    public init(model: WPEPuppetModel, world: simd_float4x4 = matrix_identity_float4x4) {
        var triangles: [Triangle] = []
        for (mesh, kept) in zip(model.meshes, WPEParityParticleCollisionModel.includedMeshes(of: model))
            where kept && mesh.flags & 2 == 0 {
            var positions = mesh.vertices.map(\.position)
            if positions.isEmpty, let stream = mesh.vertexStream {
                let attributes = stream.layout.attributes(semantic: "POSITION", index: 0)
                guard attributes.count == 1 else { continue }
                positions = stream.data.withUnsafeBytes { raw in
                    (0 ..< stream.vertexCount).map { vertex in
                        let base = vertex * stream.layout.stride + attributes[0].byteOffset
                        return SIMD3((0 ..< 3).map { raw.loadUnaligned(fromByteOffset: base + $0 * 4, as: Float.self) })
                    }
                }
            }
            let order = mesh.indices.isEmpty ? Array(positions.indices) : mesh.indices.map(Int.init)
            for corner in stride(from: 0, to: order.count - 2, by: 3) {
                let corners = Array(order[corner ... corner + 2])
                guard corners.allSatisfy({ $0 < positions.count }) else { continue }
                let a = positions[corners[0]], b = positions[corners[1]], c = positions[corners[2]]
                let normal = simd_cross(b - a, c - a)
                guard (0 ..< 3).allSatisfy({ a[$0].isFinite && b[$0].isFinite && c[$0].isFinite }), normal != .zero
                else { continue }
                triangles.append(Triangle(a: a, ab: b - a, ac: c - a, normal: normal,
                                          minimum: simd_min(simd_min(a, b), c), maximum: simd_max(simd_max(a, b), c)))
            }
        }
        var nodes: [Node] = []
        Self.split(&triangles, 0 ..< triangles.count, into: &nodes)
        self.triangles = triangles
        self.nodes = nodes
        self.world = world
    }

    private static func split(_ triangles: inout [Triangle], _ range: Range<Int>, into nodes: inout [Node]) {
        var minimum = SIMD3<Float>(repeating: .infinity), maximum = SIMD3<Float>(repeating: -.infinity)
        for triangle in triangles[range] {
            minimum = simd_min(minimum, triangle.minimum)
            maximum = simd_max(maximum, triangle.maximum)
        }
        let index = nodes.count
        nodes.append(Node(minimum: minimum, maximum: maximum, start: range.lowerBound, count: range.count, right: 0))
        guard range.count > 4 else { return }
        let extent = maximum - minimum
        let axis = extent.x >= extent.y && extent.x >= extent.z ? 0 : extent.y >= extent.z ? 1 : 2
        triangles[range].sort { $0.minimum[axis] + $0.maximum[axis] < $1.minimum[axis] + $1.maximum[axis] }
        let middle = range.lowerBound + range.count / 2
        split(&triangles, range.lowerBound ..< middle, into: &nodes)
        nodes[index].right = nodes.count
        split(&triangles, middle ..< range.upperBound, into: &nodes)
    }

    func forEachTriangle(from minimum: SIMD3<Float>, to maximum: SIMD3<Float>, _ body: (Triangle) -> Void) {
        var pending = nodes.isEmpty ? [] : [0]
        while let index = pending.popLast() {
            let node = nodes[index]
            guard all(node.minimum .<= maximum), all(minimum .<= node.maximum) else { continue }
            guard node.right == 0 else {
                pending.append(node.right)
                pending.append(index + 1)
                continue
            }
            for triangle in triangles[node.start ..< node.start + node.count]
                where all(triangle.minimum .<= maximum) && all(minimum .<= triangle.maximum) {
                body(triangle)
            }
        }
    }
}

extension WPEParityParticleSystem {
    mutating func applyCollisionModel(_ field: WPEParityParticleCollisionModelOperator) {
        guard let model = frameContext.collisionModels[field.index] else { return }
        let sized = field.response.flags & 4 != 0
        let capsules = model.capsules(in: frameContext.worldSpace ? matrix_identity_float4x4 : frameContext.objectMatrix.inverse)
            .filter { !sized || $0.length != 0 || $0.radius != 0 }
        guard !capsules.isEmpty else { return }
        let groups = highWater / 10000 + 1
        let slots = stride(from: Int(frameContext.sceneFrame) % groups * 4, to: highWater, by: groups * 4).lazy.flatMap { $0 ..< $0 + 4 }
        for slot in slots where slot < highWater && lifetime[slot] != 0 {
            var contact: (normal: SIMD3<Float>, depth: Float, approach: Float)?
            for capsule in capsules {
                let direction = sized && capsule.length == 0 ? SIMD3<Float>(1, 0, 0) : capsule.direction
                let along = min(max(simd_dot(position[slot] - capsule.start, direction), 0), capsule.length)
                let offset = position[slot] - (capsule.start + along * direction)
                let distanceSquared = simd_length_squared(offset)
                let distance = distanceSquared.squareRoot()
                var normal = offset * (1 / (distance == 0 ? 1 : distance))
                if distanceSquared == 0 {
                    let side = abs(direction.x) <= abs(direction.z)
                        ? SIMD3(0, -direction.z, direction.y) : SIMD3(-direction.y, direction.x, 0)
                    normal = side * (1 / simd_length(side))
                }
                guard sized else {
                    guard distanceSquared < capsule.radius * capsule.radius else { continue }
                    contact = (normal, distance - capsule.radius, simd_dot(velocity[slot], normal))
                    continue
                }
                let reach = capsule.radius + abs(size[slot]) * 0.5
                let approach = simd_dot(normal, velocity[slot])
                guard distanceSquared < reach * reach || distanceSquared == reach * reach && approach < 0 else { continue }
                contact = (normal, distance - reach, min(approach, 0))
            }
            if let contact {
                respond(to: field.response, slot: slot, normal: contact.normal, depth: contact.depth,
                        approach: contact.approach)
            }
        }
    }

    mutating func applyStaticCollisionModel(_ field: WPEParityParticleStaticCollisionOperator, operator index: Int,
                                            dt: Float) {
        guard liveCount != 0 else { return }
        let precise = field.precision != 0
        var window = (start: 0, count: highWater, stride: highWater)
        if precise {
            guard dt > 0 else { return }
            if field.precision <= dt {
                staticCollisionPhase[index] = 0
            } else {
                let padded = (capacity + 3) & ~3
                let chunks = min(padded >> 2, 32)
                let previous = staticCollisionPhase[index, default: 0]
                var phase = dt / field.precision + previous
                let wrapped = phase >= 1
                if wrapped {
                    phase -= 1
                }
                staticCollisionPhase[index] = phase
                let first = Int(Float(chunks) * previous), last = Int(Float(chunks) * phase) + (wrapped ? chunks : 0)
                window = (first * 4, (last - first) * 4, chunks < 32 ? padded : 128)
                guard !staticCollisionMarks.isEmpty
                    || window.count != 0 && (window.start < highWater || window.stride < last * 4) else { return }
            }
        }
        let marked = precise && window.count != window.stride ? staticCollisionMarks : []
        let tested = { [window] (slot: Int) in
            window.count != 0 && ((slot - window.start) % window.stride + window.stride) % window.stride < window.count
                || marked.contains(slot)
        }
        if let model = frameContext.staticCollisionModels[field.index] {
            collide(with: model, field.response, precise: precise, where: tested)
        }
        guard precise else { return }
        for slot in 0 ..< highWater where tested(slot) {
            staticCollisionStart[slot] = position[slot]
        }
    }

    private mutating func collide(with model: WPEParityParticleStaticCollisionModel,
                                  _ response: WPEParityParticleCollisionResponse, precise: Bool,
                                  where tested: (Int) -> Bool) {
        func linear(_ matrix: simd_float4x4) -> simd_float3x3 {
            simd_float3x3(SIMD3(matrix.columns.0.x, matrix.columns.0.y, matrix.columns.0.z),
                          SIMD3(matrix.columns.1.x, matrix.columns.1.y, matrix.columns.1.z),
                          SIMD3(matrix.columns.2.x, matrix.columns.2.y, matrix.columns.2.z))
        }
        func point(_ matrix: simd_float4x4, _ local: SIMD3<Float>) -> SIMD3<Float> {
            let moved = matrix * SIMD4(local, 1)
            return SIMD3(moved.x, moved.y, moved.z)
        }
        let system = frameContext.worldSpace ? matrix_identity_float4x4 : frameContext.objectMatrix
        let modelLinear = linear(model.world), systemLinear = linear(system)
        let modelDeterminant = modelLinear.determinant, systemDeterminant = systemLinear.determinant
        guard !model.triangles.isEmpty, modelDeterminant != 0, modelDeterminant.isFinite, systemDeterminant != 0,
              systemDeterminant.isFinite else { return }
        let toLocal = model.world.inverse * system, fromLocal = system.inverse * model.world
        let toLocalLinear = linear(toLocal)
        let stretch = (toLocalLinear.columns.0 * toLocalLinear.columns.0 + toLocalLinear.columns.1 * toLocalLinear.columns.1
            + toLocalLinear.columns.2 * toLocalLinear.columns.2).squareRoot()
        let normalToWorld = modelLinear.inverse.transpose, worldToSystem = systemLinear.inverse
        let metric = worldToSystem * worldToSystem.transpose
        let epsilon = Float(bitPattern: 0x3500_0000)
        for slot in 0 ..< highWater where lifetime[slot] != 0 && !(lifetime[slot] <= age[slot]) && tested(slot) {
            let start = precise ? staticCollisionStart[slot] : previousPosition[slot], end = position[slot]
            guard start != end else { continue }
            let motion = end - start
            let origin = point(toLocal, start), direction = toLocalLinear * motion
            let low = simd_min(origin, origin + direction), high = simd_max(origin, origin + direction)
            guard response.flags & 4 == 0 else {
                let radius = abs(size[slot]) * 0.5
                var best: (time: Float, depth: Float, normal: SIMD3<Float>)?
                model.forEachTriangle(from: low - radius * stretch, to: high + radius * stretch) { triangle in
                    let a = point(fromLocal, triangle.a), b = point(fromLocal, triangle.a + triangle.ab)
                    let c = point(fromLocal, triangle.a + triangle.ac)
                    let contact = Self.sweptPolygonContact(start: start, motion: motion, radius: radius,
                                                           corners: systemDeterminant < 0 ? [a, c, b] : [a, b, c])
                    guard let contact else { return }
                    if contact.time < best?.time ?? .infinity
                        || contact.time == 0 && best?.time == 0 && contact.depth > best?.depth ?? .infinity {
                        best = contact
                    }
                }
                if let best {
                    let turned = metric * best.normal, along = simd_dot(best.normal, turned)
                    respondToSweep(response, slot: slot, start: start, motion: motion, contact: best,
                                   push: along > 0 ? turned / along : best.normal)
                }
                continue
            }
            guard (0 ..< 3).allSatisfy({
                abs(origin[$0]) <= .greatestFiniteMagnitude && abs(direction[$0]) <= .greatestFiniteMagnitude
            }), direction != .zero else { continue }
            var nearest: Float = 1, hit: SIMD3<Float>?
            let margin = (simd_reduce_max(simd_max(abs(low), abs(high))) + 1) * 1e-4
            model.forEachTriangle(from: low - margin, to: high + margin) { triangle in
                let (first, second, normal) = modelDeterminant < 0 ? (triangle.ac, triangle.ab, -triangle.normal)
                    : (triangle.ab, triangle.ac, triangle.normal)
                let across = simd_cross(direction, second)
                let determinant = simd_dot(across, first)
                guard determinant > 0, determinant <= .greatestFiniteMagnitude else { return }
                let slack = determinant * epsilon, offset = origin - triangle.a
                let u = simd_dot(offset, across)
                guard -slack <= u, u <= slack + determinant else { return }
                let turned = simd_cross(offset, first)
                let v = simd_dot(direction, turned)
                guard -slack <= v, u + v <= slack + determinant else { return }
                let time = simd_dot(second, turned) / determinant
                let clamped = min(max(time, 0), 1)
                guard -epsilon <= time, time <= Float(bitPattern: 0x3F80_0004), clamped <= nearest else { return }
                nearest = clamped
                hit = normal
            }
            guard let hit else { continue }
            switch response.behavior {
            case .bounce, .slide:
                let local = hit / (simd_length(hit) > 0 ? simd_length(hit) : 1)
                let turned = normalToWorld * local
                let normal = turned / (simd_length(turned) > 0 ? simd_length(turned) : 1)
                let push = worldToSystem * normal
                position[slot] = end - simd_dot(normal, systemLinear * motion) * (1 - nearest) * push
                let approach = min(simd_dot(systemLinear * velocity[slot], normal), 0)
                velocity[slot] += approach * (response.behavior == .bounce ? response.bounce : -1) * push
            case .stop:
                position[slot] = start + nearest * motion
                velocity[slot] = .zero
            case .delete:
                age[slot] = lifetime[slot]
                position[slot] = start + nearest * motion
            }
            if response.flags & 2 != 0 {
                angularVelocity[slot] = .zero
            }
        }
    }
}
