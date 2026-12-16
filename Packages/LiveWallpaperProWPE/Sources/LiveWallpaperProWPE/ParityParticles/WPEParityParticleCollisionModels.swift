import simd

struct WPEParityParticleCollisionModelOperator: Equatable, Sendable {
    var index: Int
    var response: WPEParityParticleCollisionResponse
}

public struct WPEParityParticleCollisionModelBinding: Hashable, Sendable {
    public let objectID: String
    public let index: Int
    public let modelID: String

    public init(objectID: String, index: Int, modelID: String) {
        self.objectID = objectID
        self.index = index
        self.modelID = modelID
    }

    public static func all(in document: WPESceneDocument) -> [WPEParityParticleCollisionModelBinding] {
        var bindings: [WPEParityParticleCollisionModelBinding] = []
        for object in document.resolvedObjectsJSON {
            guard let objectID = WPEParityProgramScene.string(object["id"]) ?? WPEParityProgramScene.numericID(object["id"])
            else { continue }
            for dependency in WPEParityProgramScene.array(object["dependencies"]) {
                guard WPEParityProgramScene.string(dependency["type"]) == "collisionmodel",
                      let modelID = WPEParityProgramScene.numericID(dependency["id"]),
                      case let .number(index)? = dependency["index"],
                      let slot = WPEAuthoredInteger.exact(index, as: Int.self) else { continue }
                bindings.append(WPEParityParticleCollisionModelBinding(objectID: objectID, index: slot, modelID: modelID))
            }
        }
        return bindings
    }
}

public struct WPEParityParticleCollisionModel: Sendable {
    public var minimum: SIMD3<Float>
    public var maximum: SIMD3<Float>
    public var world: simd_float4x4

    public init(model: WPEPuppetModel, world: simd_float4x4 = matrix_identity_float4x4) {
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
        var minimum = SIMD3<Float>(repeating: .greatestFiniteMagnitude)
        var maximum = SIMD3<Float>(repeating: -.greatestFiniteMagnitude)
        for (mesh, kept) in zip(model.meshes, included) where kept {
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
    }

    func capsule(in space: simd_float4x4) -> (start: SIMD3<Float>, direction: SIMD3<Float>, length: Float, radius: Float) {
        let half = (maximum - minimum) * 0.5
        let center = minimum + half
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
        let axis = major / span
        let halfLength = span - simd_reduce_add(radial)
        let transform = space * world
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

extension WPEParityParticleSystem {
    mutating func applyCollisionModel(_ field: WPEParityParticleCollisionModelOperator) {
        guard let model = frameContext.collisionModels[field.index] else { return }
        let capsule = model.capsule(in: frameContext.worldSpace ? matrix_identity_float4x4 : frameContext.objectMatrix.inverse)
        let sized = field.response.flags & 4 != 0
        guard !sized || capsule.length != 0 || capsule.radius != 0 else { return }
        let direction = sized && capsule.length == 0 ? SIMD3<Float>(1, 0, 0) : capsule.direction
        let groups = highWater / 10000 + 1
        let slots = stride(from: boidsFrame % groups * 4, to: highWater, by: groups * 4).lazy.flatMap { $0 ..< $0 + 4 }
        for slot in slots where slot < highWater && lifetime[slot] != 0 {
            let along = min(max(simd_dot(position[slot] - capsule.start, direction), 0), capsule.length)
            let offset = position[slot] - (capsule.start + along * direction)
            let distanceSquared = simd_length_squared(offset)
            let distance = distanceSquared.squareRoot()
            guard sized else {
                guard distanceSquared < capsule.radius * capsule.radius else { continue }
                let normal = offset * (1 / distance)
                respond(to: field.response, slot: slot, normal: normal, depth: distance - capsule.radius,
                        approach: simd_dot(velocity[slot], normal))
                continue
            }
            let reach = capsule.radius + abs(size[slot]) * 0.5
            var normal = offset * (1 / (distance == 0 ? 1 : distance))
            if distanceSquared == 0 {
                let side = abs(direction.x) <= abs(direction.z)
                    ? SIMD3(0, -direction.z, direction.y) : SIMD3(-direction.y, direction.x, 0)
                normal = side * (1 / simd_length(side))
            }
            let approach = simd_dot(normal, velocity[slot])
            guard distanceSquared < reach * reach || distanceSquared == reach * reach && approach < 0 else { continue }
            respond(to: field.response, slot: slot, normal: normal, depth: distance - reach, approach: min(approach, 0))
        }
    }
}
