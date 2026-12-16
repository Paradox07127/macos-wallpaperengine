#if !LITE_BUILD
import Foundation
import LiveWallpaperProWPE
import Metal
import simd

/// The scene's particle systems and each frame's share of the arena for their draws.
struct WPEParityParticleFrame {
    var scene: WPEParityParticleScene
    /// Arena bytes particle vertices and their draws' cbuffers and tables may take in one frame; the rest of the
    /// arena stays with the other draws.
    var budget: Int
    /// Batches dropped because a frame's particle draws outgrew `budget`, over the renderer's life.
    private(set) var dropped = 0
    private var used = 0
    private var overflowed = false
    let imageBindings: [WPEParityParticleImageBinding]
    private var imageReadbacks: [WPEParityParticleImageBinding: WPEParityParticleImageReadback] = [:]
    private var imagePoints: [WPEParityParticleImageBinding: (points: [WPEParityParticleImagePoint], size: SIMD2<Int>)] = [:]
    private var imagePipeline: (state: MTLRenderPipelineState, sampler: MTLSamplerState)?
    private let collisionBindings: [WPEParityParticleCollisionModelBinding]
    private let collisionSources: [String: WPEParityParticleCollisionModel]
    private let staticCollisionSources: [String: WPEParityParticleStaticCollisionModel]
    private let puppetCollisionSources: Set<String>
    private let imageModels: [String: WPEPuppetModel]

    init(plan: WPEParityFramePlan, seed: UInt32, prewarm: [String: WPEParityParticleFrameContext],
         layers: WPEParityLayerTransformSet, rng: WPEParityMT19937, budget: Int) {
        self.budget = budget
        imageBindings = WPEParityParticleImageBinding.all(in: plan.document)
        collisionBindings = WPEParityParticleCollisionModelBinding.all(in: plan.document)
        imageModels = imageBindings.reduce(into: [:]) { $0[$1.layerID] = plan.scene.puppetModels[$1.layerID] }
        let dynamicIDs = Set(collisionBindings.filter { !$0.isStatic }.map(\.modelID))
        puppetCollisionSources = dynamicIDs.filter { plan.scene.models[$0] == nil && plan.scene.puppetModels[$0] != nil }
        collisionSources = dynamicIDs.reduce(into: [:]) { sources, id in
            sources[id] = (plan.scene.models[id] ?? plan.scene.puppetModels[id]).map { WPEParityParticleCollisionModel(model: $0) }
        }
        staticCollisionSources = Set(collisionBindings.filter(\.isStatic).map(\.modelID)).reduce(into: [:]) { sources, id in
            sources[id] = plan.scene.models[id].map { WPEParityParticleStaticCollisionModel(model: $0) }
        }
        var frames = prewarm
        for binding in collisionBindings where frames[binding.objectID] != nil {
            if binding.isStatic {
                guard var model = staticCollisionSources[binding.modelID] else { continue }
                model.world = layers.world(binding.modelID)
                frames[binding.objectID]?.staticCollisionModels[binding.index] = model
            } else {
                guard var model = collisionSources[binding.modelID] else { continue }
                model.world = puppetCollisionSources.contains(binding.modelID)
                    ? layers.model(binding.modelID) : layers.world(binding.modelID)
                frames[binding.objectID]?.collisionModels[binding.index] = model
            }
        }
        scene = WPEParityParticleScene(document: plan.document, assets: plan.scene.assets,
                                       engineFlags: plan.scene.engineFlags, seed: seed, frames: frames, rng: rng,
                                       imageSizes: plan.scene.imageSizes)
    }

    func collisionModels(of objectID: String, layers: WPEParityLayerTransformSet,
                         puppets: [String: WPEParityPuppetAnimator]) -> [Int: WPEParityParticleCollisionModel] {
        collisionBindings.reduce(into: [:]) { models, binding in
            guard binding.objectID == objectID, !binding.isStatic, var model = collisionSources[binding.modelID]
            else { return }
            model.world = puppetCollisionSources.contains(binding.modelID)
                ? layers.model(binding.modelID) : layers.world(binding.modelID)
            if let bones = puppets[binding.modelID]?.boneWorld {
                model.bones = bones
            }
            models[binding.index] = model
        }
    }

    func staticCollisionModels(of objectID: String,
                               layers: WPEParityLayerTransformSet) -> [Int: WPEParityParticleStaticCollisionModel] {
        collisionBindings.reduce(into: [:]) { models, binding in
            guard binding.objectID == objectID, binding.isStatic, var model = staticCollisionSources[binding.modelID]
            else { return }
            model.world = layers.world(binding.modelID)
            models[binding.index] = model
        }
    }

    mutating func markStaleImages(of objectID: String) {
        let emitters = scene.takeStaleImages(objectID: objectID)
        guard !emitters.isEmpty else { return }
        for binding in imageBindings where binding.objectID == objectID && emitters.contains(binding.emitter)
            && imageReadbacks[binding] == nil {
            imagePoints[binding] = nil
        }
    }

    mutating func collectImages() {
        for (binding, readback) in imageReadbacks {
            switch readback.commandBuffer.status {
            case .completed:
                let bytes = [UInt8](UnsafeRawBufferPointer(start: readback.buffer.contents(), count: readback.buffer.length))
                let points = WPEParityParticleImage.points(rgba: bytes, size: readback.size,
                                                           scale: readback.scale, layer: readback.layer)
                imagePoints[binding] = (imageModels[binding.layerID].map {
                    WPEParityParticleImage.assigningBones(to: points, model: $0)
                } ?? points, readback.layer)
                imageReadbacks[binding] = nil
            case .error:
                imageReadbacks[binding] = nil
            default:
                break
            }
        }
    }

    func images(of objectID: String, layers: WPEParityLayerTransformSet,
                puppets: [String: WPEParityPuppetAnimator]) -> [Int: WPEParityParticleImage] {
        imageBindings.reduce(into: [:]) { images, binding in
            guard binding.objectID == objectID, let ready = imagePoints[binding] else { return }
            var bones: [simd_float4x4] = []
            if let model = imageModels[binding.layerID], let puppet = puppets[binding.layerID] {
                bones = WPEParityParticleImage.skinning(of: model, boneWorld: puppet.boneWorld)
            }
            images[binding.emitter] = WPEParityParticleImage(points: ready.points, world: layers.model(binding.layerID),
                                                             bones: bones)
        }
    }

    mutating func requestImages(composite: (String) -> (texture: MTLTexture, logicalSize: SIMD2<Int>)?,
                                mask: (String) -> MTLTexture?, queue: MTLCommandQueue) throws {
        for binding in imageBindings where imageReadbacks[binding] == nil {
            guard let source = composite(binding.layerID), imagePoints[binding]?.size != source.logicalSize else { continue }
            imagePoints[binding] = nil
            let pipeline = try imagePipeline ?? Self.makeImagePipeline(device: queue.device)
            imagePipeline = pipeline
            let (size, scale) = WPEParityParticleImage.sampleSize(layer: source.logicalSize)
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: size.x,
                                                                      height: size.y, mipmapped: false)
            descriptor.storageMode = .private
            descriptor.usage = .renderTarget
            let id = WPEParitySceneResource.layerCompositeA(binding.layerID)
            guard let target = queue.device.makeTexture(descriptor: descriptor),
                  let buffer = queue.device.makeBuffer(length: size.x * size.y * 4, options: .storageModeShared) else {
                throw WPEParityFrameRenderError.allocationFailed(id)
            }
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = target
            pass.colorAttachments[0].loadAction = .dontCare
            pass.colorAttachments[0].storeAction = .store
            let maskTexture = binding.mask.flatMap(mask)
            guard let commandBuffer = queue.makeCommandBuffer(),
                  let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else {
                throw WPEParityFrameRenderError.encoderUnavailable
            }
            encoder.setRenderPipelineState(pipeline.state)
            encoder.setFragmentTexture(source.texture, index: 0)
            encoder.setFragmentTexture(maskTexture ?? source.texture, index: 1)
            var masked: UInt32 = maskTexture == nil ? 0 : 1
            encoder.setFragmentBytes(&masked, length: MemoryLayout<UInt32>.size, index: 0)
            encoder.setFragmentSamplerState(pipeline.sampler, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()
            guard let blit = commandBuffer.makeBlitCommandEncoder() else { throw WPEParityFrameRenderError.encoderUnavailable }
            blit.copy(from: target, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                      sourceSize: MTLSize(width: size.x, height: size.y, depth: 1), to: buffer, destinationOffset: 0,
                      destinationBytesPerRow: size.x * 4, destinationBytesPerImage: size.x * size.y * 4)
            blit.endEncoding()
            commandBuffer.commit()
            imageReadbacks[binding] = WPEParityParticleImageReadback(commandBuffer: commandBuffer, buffer: buffer, size: size,
                                                                     scale: scale, layer: source.logicalSize)
        }
    }

    private static func makeImagePipeline(device: MTLDevice) throws -> (state: MTLRenderPipelineState, sampler: MTLSamplerState) {
        let library = try device.makeLibrary(source: downsampleQuarterSource, options: nil)
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "particleImageVertex")
        descriptor.fragmentFunction = library.makeFunction(name: "particleImageFragment")
        descriptor.colorAttachments[0].pixelFormat = .rgba8Unorm
        let samplerDescriptor = MTLSamplerDescriptor()
        samplerDescriptor.minFilter = .linear
        samplerDescriptor.magFilter = .linear
        samplerDescriptor.sAddressMode = .clampToEdge
        samplerDescriptor.tAddressMode = .clampToEdge
        guard let sampler = device.makeSamplerState(descriptor: samplerDescriptor) else {
            throw WPEParityFrameRenderError.encoderUnavailable
        }
        return try (device.makeRenderPipelineState(descriptor: descriptor), sampler)
    }

    private static let downsampleQuarterSource = """
    #include <metal_stdlib>
    using namespace metal;
    struct ParticleImageVarying { float4 position [[position]]; float2 uv; };
    vertex ParticleImageVarying particleImageVertex(uint id [[vertex_id]]) {
        float2 uv = float2((id << 1) & 2, id & 2);
        return { float4(uv * float2(2, -2) + float2(-1, 1), 0, 1), uv };
    }
    fragment float4 particleImageFragment(ParticleImageVarying in [[stage_in]], texture2d<float> source [[texture(0)]],
                                          texture2d<float> mask [[texture(1)]], sampler linear [[sampler(0)]],
                                          constant uint& masked [[buffer(0)]]) {
        float2 texel = 2.0 / float2(source.get_width(), source.get_height());
        float4 albedo = source.sample(linear, in.uv - texel) + source.sample(linear, in.uv + texel)
            + source.sample(linear, in.uv + float2(-texel.x, texel.y)) + source.sample(linear, in.uv + float2(texel.x, -texel.y));
        albedo *= 0.25;
        if (masked != 0) {
            albedo.a *= mask.sample(linear, in.uv).r;
        }
        return albedo;
    }
    """

    mutating func beginFrame() {
        used = 0
        overflowed = false
    }

    /// Copies `batch` into the frame's arena and reserves the `argumentBytes` its draw encodes next; once one batch
    /// does not fit, every later batch of the frame is dropped.
    mutating func upload(_ batch: WPEParityParticleVertexBatch, argumentBytes: Int,
                         to arena: WPEParityFrameArena.Frame) -> WPEParityFrameArena.Allocation? {
        let length = WPEParityFrameArena.aligned(batch.bytes.count) + argumentBytes
        guard !overflowed, used + length <= budget, arena.canAllocate(length: length),
              let allocation = arena.allocate(length: batch.bytes.count) else {
            overflowed = true
            dropped += 1
            return nil
        }
        used += length
        batch.bytes.withUnsafeBytes { allocation.contents.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        return allocation
    }
}

struct WPEParityParticleImageReadback {
    let commandBuffer: MTLCommandBuffer
    let buffer: MTLBuffer
    let size: SIMD2<Int>
    let scale: Float
    let layer: SIMD2<Int>
}
#endif
