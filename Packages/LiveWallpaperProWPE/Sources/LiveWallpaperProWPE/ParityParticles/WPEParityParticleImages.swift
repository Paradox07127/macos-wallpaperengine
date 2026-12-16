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

    public init(color: SIMD3<UInt8>, position: SIMD2<Int16>) {
        self.color = color
        self.position = position
    }
}

public struct WPEParityParticleImage: Sendable {
    public var points: [WPEParityParticleImagePoint]
    public var world: simd_float4x4

    public init(points: [WPEParityParticleImagePoint], world: simd_float4x4) {
        self.points = points
        self.world = world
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
                                previousWorld: simd_float4x4?) {
        let inverse = frameContext.worldSpace ? matrix_identity_float4x4 : frameContext.objectMatrix.inverse
        let current = inverse * source.world
        let previous = inverse * (previousWorld ?? source.world)
        for _ in 0 ..< births {
            let point = source.points[Int(rng.integer(0, Int32(source.points.count - 1)))]
            var offset = SIMD3<Float>.zero
            if layer.flags & WPEParityParticleLayerImage.randomOffset != 0 {
                let range = layer.offsetMax - layer.offsetMin
                offset.x = rng.unit() * range.x + layer.offsetMin.x
                offset.y = rng.unit() * range.y + layer.offsetMin.y
                offset.z = rng.unit() * range.z + layer.offsetMin.z
            }
            let local = SIMD4(Float(point.position.x) + offset.x, Float(-Int32(point.position.y)) + offset.y,
                              offset.z + 0, 1)
            let moved = current * local
            let position = SIMD3(moved.x, moved.y, moved.z)
            let color = layer.flags & WPEParityParticleLayerImage.multipliesColor != 0
                ? SIMD3<Float>(point.color) / 255 : SIMD3(repeating: 1)
            var velocity = SIMD3<Float>.zero
            if layer.flags & WPEParityParticleLayerImage.followsLayerMotion != 0 {
                let before = previous * local
                let speed = rng.unit() * (emitter.speedMax - emitter.speedMin) + emitter.speedMin
                velocity = (position - SIMD3(before.x, before.y, before.z)) / (frameContext.frametime ?? dt) * speed
            }
            spawn(emitter, launch: (position, velocity), colorScale: color)
        }
    }
}
