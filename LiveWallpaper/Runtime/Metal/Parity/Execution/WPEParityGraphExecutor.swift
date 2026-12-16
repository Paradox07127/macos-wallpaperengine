#if !LITE_BUILD
import Foundation
import LiveWallpaperProWPE
import Metal

enum WPEParityGraphExecutionError: Error, Equatable {
    case unsupportedFormat(String)
    case allocationFailed(WPEResourceID)
    /// Heap, event or fence creation failed.
    case objectUnavailable
    case missingTexture(WPEResourceID)
    case incompatibleCopy(source: WPEResourceID, destination: WPEResourceID)
    case incompatibleTexture(WPEResourceID)
    case encoderUnavailable
}

typealias WPEParityResourceBindings = [WPEResourceBindingScope: [WPEResourceID: WPEResourceID]]

/// Owns the frame-transient textures (`.aliased` in one untracked placement heap, `.memoryless` in
/// tile memory); every other resource is supplied by the caller per frame.
final class WPEParityGraphExecutor {
    private struct TraceLabels {
        let commandBuffer: String
        let steps: [String]
    }

    /// Nil while disabled: labels are constructed once, only for opt-in diagnostics.
    private let traceLabels: TraceLabels?
    private let passProfile: (profiler: WPEMetalPassGPUProfiler, labels: [String])?

    enum Submission {
        case committed(MTLCommandBuffer)
        /// Every arena slot was in flight; nothing was encoded or committed.
        case skipped
    }

    /// Emits and encodes one draw before the next batch allocates its vertices.
    typealias DrawVisitor = (_ operation: Int, _ textures: [WPEResourceID: MTLTexture],
                             _ arena: WPEParityFrameArena.Frame,
                             _ emit: (WPEParityDraw) throws -> Void) throws -> Void

    let graph: WPECompiledRenderGraph
    let heap: MTLHeap?
    let transientTextures: [WPEResourceID: MTLTexture]
    private let drawEncoder: WPEParityDrawEncoder
    private let arena: WPEParityFrameArena
    private let pixelFormats: [String: MTLPixelFormat]
    /// Consumer step -> producer steps whose fence it waits on before its first stage.
    private let waits: [Int: [Int]]
    private let fences: [Int: MTLFence]
    /// Orders heap use across frames, which per-encoder fences inside one command buffer do not cover.
    private let heapEvent: MTLEvent?
    private var frameCount: UInt64 = 0
    /// Logical RT name -> physical RT identity after the last submitted command stream. Keep entries for disabled
    /// effects too: re-enabling one resumes its last binding rather than deriving it from elapsed frame count.
    private(set) var resourceBindings: WPEParityResourceBindings
    /// Draws marked `dropsWhenArenaIsFull` that were skipped for want of arena space, over the executor's life.
    private(set) var droppedDraws = 0

    init(graph: WPECompiledRenderGraph, device: MTLDevice, drawEncoder: WPEParityDrawEncoder,
         arena: WPEParityFrameArena, pixelFormats: [String: MTLPixelFormat],
         resourceBindings: WPEParityResourceBindings = [:], tracePassLabels: Bool? = nil,
         passProfiler: WPEMetalPassGPUProfiler? = nil) throws {
        func descriptor(_ resource: WPELogicalResource, _ storage: MTLStorageMode) throws -> MTLTextureDescriptor {
            guard let format = pixelFormats[resource.format] else {
                throw WPEParityGraphExecutionError.unsupportedFormat(resource.format)
            }
            // Also guards heapTextureSizeAndAlign, which validates before a heap texture is allocated.
            let maximumDimension = WPEMetalTextureLimits.maximum2DTextureDimension(for: device)
            guard resource.width > 0, resource.height > 0,
                  resource.width <= maximumDimension, resource.height <= maximumDimension,
                  resource.mipCount > 0,
                  resource.mipCount <= Int.bitWidth - max(resource.width, resource.height).leadingZeroBitCount,
                  [1, 2, 4, 8].contains(resource.sampleCount), device.supportsTextureSampleCount(resource.sampleCount),
                  resource.sampleCount == 1 || resource.mipCount == 1,
                  storage != .memoryless || resource.mipCount == 1 else {
                throw WPEParityGraphExecutionError.incompatibleTexture(resource.id)
            }
            let descriptor = MTLTextureDescriptor()
            descriptor.textureType = resource.sampleCount > 1 ? .type2DMultisample : .type2D
            descriptor.pixelFormat = format
            descriptor.width = resource.width
            descriptor.height = resource.height
            descriptor.mipmapLevelCount = resource.mipCount
            descriptor.sampleCount = resource.sampleCount
            descriptor.storageMode = storage
            descriptor.usage = storage == .memoryless ? .renderTarget : [.renderTarget, .shaderRead]
            return descriptor
        }

        var textures: [WPEResourceID: MTLTexture] = [:]
        for (id, storage) in graph.storage where storage == .memoryless {
            guard let resource = graph.resources[id],
                  let texture = try device.makeTexture(descriptor: descriptor(resource, .memoryless))
            else { throw WPEParityGraphExecutionError.allocationFailed(id) }
            textures[id] = texture
        }

        let layout = try graph.heapLayout { resource in
            let requirement = try device.heapTextureSizeAndAlign(descriptor: descriptor(resource, .private))
            return (requirement.size, requirement.align)
        }
        if layout.size > 0 {
            let heapDescriptor = MTLHeapDescriptor()
            heapDescriptor.type = .placement
            heapDescriptor.storageMode = .private
            heapDescriptor.hazardTrackingMode = .untracked
            heapDescriptor.size = layout.size
            guard let heap = device.makeHeap(descriptor: heapDescriptor),
                  let event = device.makeEvent()
            else { throw WPEParityGraphExecutionError.objectUnavailable }
            for (id, offset) in layout.offsets {
                guard let resource = graph.resources[id],
                      let texture = try heap.makeTexture(descriptor: descriptor(resource, .private), offset: offset)
                else { throw WPEParityGraphExecutionError.allocationFailed(id) }
                textures[id] = texture
            }
            self.heap = heap
            heapEvent = event
        } else {
            heap = nil
            heapEvent = nil
        }

        let waits = WPEParityGraphExecutor.heapWaits(graph, heapResources: Set(layout.offsets.keys))
        var fences: [Int: MTLFence] = [:]
        for producer in Set(waits.values.joined()) {
            guard let fence = device.makeFence() else { throw WPEParityGraphExecutionError.objectUnavailable }
            fences[producer] = fence
        }

        traceLabels = (tracePassLabels ?? WPEMetalPresenter.tracePassLabels) ? Self.makeTraceLabels(graph) : nil
        passProfile = passProfiler.map { profiler in
            let labels = graph.steps.enumerated().map { index, step in
                var seen = Set<String>()
                let passes = step.operations.map { graph.operations[$0].pass.rawValue }.filter { seen.insert($0).inserted }
                let name = switch passes.count {
                case 0: "step \(index)"
                case 1: passes[0]
                default: "\(passes[0]) +\(passes.count - 1) passes"
                }
                if case .resolve = step.kind {
                    return "resolve \(name)"
                }
                return name
            }
            return (profiler, labels)
        }
        self.graph = graph
        transientTextures = textures
        self.drawEncoder = drawEncoder
        self.arena = arena
        self.pixelFormats = pixelFormats
        self.waits = waits
        self.fences = fences
        self.resourceBindings = resourceBindings
    }

    private static func makeTraceLabels(_ graph: WPECompiledRenderGraph) -> TraceLabels {
        func view(_ value: WPESubresource) -> String {
            "\(value.resource.rawValue)@\(value.mip)"
        }
        let labels = graph.steps.enumerated().map { index, step in
            let kind = switch step.kind {
            case .render: "render"
            case let .copy(source, destination): "copy \(source.rawValue)->\(destination.rawValue)"
            case let .resolve(source, destination): "resolve \(source.rawValue)->\(destination.rawValue)"
            case let .generateMips(resource): "mips \(resource.rawValue)"
            case .resourceScope: "scope"
            case let .swapResources(first, second): "swap \(first.rawValue)<->\(second.rawValue)"
            }
            let operations = step.operations.map { "\($0):\(graph.operations[$0].pass.rawValue)" }.joined(separator: ",")
            let reads = step.reads.map { view($0.subresource) }.joined(separator: ",")
            let writes = step.writes.map { view($0.subresource) }.joined(separator: ",")
            return String("Parity step=\(index) \(kind) ops=[\(operations)] read=[\(reads)] write=[\(writes)]".prefix(2048))
        }
        let firstPass = graph.operations.first?.pass.rawValue ?? "empty"
        return TraceLabels(commandBuffer: String("Parity graph \(firstPass) steps=\(graph.steps.count)".prefix(2048)), steps: labels)
    }

    /// Shared color-only clear primitive for script commands and allocation initialization. Textures remain
    /// owned by the renderer; the command buffer retains each encoded version through GPU completion.
    static func encodeColorClear(_ texture: MTLTexture, color: WPEClearColor,
                                 on commandBuffer: MTLCommandBuffer) throws {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: color.red, green: color.green,
                                                            blue: color.blue, alpha: color.alpha)
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else {
            throw WPEParityGraphExecutionError.encoderUnavailable
        }
        encoder.endEncoding()
    }

    /// A cached graph must resume the most recently submitted permutation, not the one it last executed.
    /// Texture allocation/reuse remains with the renderer; this changes bindings without allocating GPU objects.
    func restoreResourceBindings(_ bindings: WPEParityResourceBindings) {
        resourceBindings = bindings
    }

    /// Heap textures are untracked, so every hazard on them, and every hand-over of memory from one
    /// group member to the next, becomes a fence wait.
    private static func heapWaits(_ graph: WPECompiledRenderGraph,
                                  heapResources: Set<WPEResourceID>) -> [Int: [Int]] {
        let touches = graph.steps.map { step in
            var resources = Set((step.reads + step.writes).map(\.subresource.resource))
            if let encoder = step.encoder {
                for attachment in encoder.colorAttachments + [encoder.depthAttachment].compactMap(\.self) {
                    resources.insert(attachment.subresource.resource)
                }
            }
            return resources
        }
        var waits: [Int: Set<Int>] = [:]
        for dependency in graph.dependencies where heapResources.contains(dependency.subresource.resource) {
            waits[dependency.consumer, default: []].insert(dependency.producer)
        }
        for group in graph.allocationGroups {
            for (previous, next) in zip(group, group.dropFirst()) {
                guard let used = graph.lifetimes[previous], let start = graph.lifetimes[next]?.lowerBound else { continue }
                for step in used where touches[step].contains(previous) {
                    waits[start, default: []].insert(step)
                }
            }
        }
        return waits.mapValues { $0.sorted() }
    }

    /// Thrown errors after the arena slot is taken still commit the partial frame, so the slot and
    /// the heap event are released. `prepare` encodes ahead of the graph and runs only on a buffer that is committed.
    func encodeFrame(on queue: MTLCommandQueue, textures external: [WPEResourceID: MTLTexture],
                     skipping skippedPasses: Set<WPEPassIdentity> = [],
                     prepare: (MTLCommandBuffer) throws -> Void = { _ in },
                     shouldTransfer: (Int) -> Bool = { _ in true },
                     clearColor: (WPEPassIdentity) -> WPEClearColor? = { _ in nil },
                     visit: DrawVisitor) throws -> Submission {
        let physicalTextures = try frameTextures(external)
        var textures = try Self.scopedTextures(physicalTextures, bindings: resourceBindings, scope: .frame)
        guard let commandBuffer = queue.makeCommandBuffer() else {
            throw WPEParityGraphExecutionError.encoderUnavailable
        }
        if let traceLabels {
            commandBuffer.label = traceLabels.commandBuffer
        }
        guard let frame = arena.beginFrame(for: commandBuffer) else { return .skipped }
        frameCount += 1
        if let heapEvent {
            commandBuffer.encodeWaitForEvent(heapEvent, value: frameCount - 1)
        }

        var failure: (any Error)?
        var bindings = resourceBindings
        var scope = WPEResourceBindingScope.frame
        let dropped = Self.droppedOperations(graph, skipping: skippedPasses)
        do {
            try prepare(commandBuffer)
            for index in graph.steps.indices {
                try encodeStep(index, textures: &textures, physicalTextures: physicalTextures,
                               bindings: &bindings, scope: &scope, frame: frame, commandBuffer: commandBuffer,
                               dropped: dropped, shouldTransfer: shouldTransfer, clearColor: clearColor, visit: visit)
            }
        } catch {
            failure = error
        }
        if let heapEvent {
            commandBuffer.encodeSignalEvent(heapEvent, value: frameCount)
        }
        commandBuffer.commit()
        // Even an error above submits its already encoded prefix. Only swaps reached by that prefix take effect.
        resourceBindings = bindings
        if let failure {
            throw failure
        }
        return .committed(commandBuffer)
    }

    private func frameTextures(_ external: [WPEResourceID: MTLTexture]) throws -> [WPEResourceID: MTLTexture] {
        var textures = transientTextures
        for id in graph.lifetimes.keys where textures[id] == nil {
            guard let texture = external[id] else {
                throw WPEParityGraphExecutionError.missingTexture(id)
            }
            if let descriptor = graph.resources[id], descriptor.lifetime != .imported {
                guard texture.width == descriptor.width, texture.height == descriptor.height,
                      texture.mipmapLevelCount == descriptor.mipCount, texture.sampleCount == descriptor.sampleCount,
                      texture.pixelFormat == pixelFormats[descriptor.format] else {
                    throw WPEParityGraphExecutionError.incompatibleTexture(id)
                }
            }
            textures[id] = texture
        }
        for step in graph.steps {
            guard case let .copy(source, destination) = step.kind else { continue }
            guard let from = textures[source], let to = textures[destination],
                  from.width == to.width, from.height == to.height, from.pixelFormat == to.pixelFormat,
                  from.mipmapLevelCount == to.mipmapLevelCount || from.mipmapLevelCount == 1,
                  from.sampleCount == to.sampleCount,
                  from.textureType == to.textureType
            else { throw WPEParityGraphExecutionError.incompatibleCopy(source: source, destination: destination) }
        }
        return textures
    }

    /// Apply the frame permutation first, then the effect-local permutation to that result. Script calls and
    /// graph scope changes share this composition, including frame swaps of effect-swapped targets.
    static func scopedTextures(_ physical: [WPEResourceID: MTLTexture], bindings: WPEParityResourceBindings,
                               scope: WPEResourceBindingScope, resources: [WPEResourceID]? = nil) throws
        -> [WPEResourceID: MTLTexture] {
        let frame = try boundTextures(physical, bindings: bindings[.frame, default: [:]])
        return scope == .frame ? frame : try boundTextures(frame, bindings: bindings[scope, default: [:]],
                                                           resources: resources)
    }

    private static func boundTextures(_ physical: [WPEResourceID: MTLTexture],
                                      bindings: [WPEResourceID: WPEResourceID],
                                      resources: [WPEResourceID]? = nil) throws -> [WPEResourceID: MTLTexture] {
        guard !bindings.isEmpty else { return physical }
        var textures = physical
        for id in resources ?? Array(bindings.keys) where physical[id] != nil {
            guard let destination = bindings[id] else { continue }
            guard let texture = physical[destination] else {
                throw WPEParityGraphExecutionError.missingTexture(destination)
            }
            textures[id] = texture
        }
        return textures
    }

    static func droppedOperations(_ graph: WPECompiledRenderGraph, skipping passes: Set<WPEPassIdentity>) -> Set<Int> {
        guard !passes.isEmpty else { return [] }
        struct Revision: Hashable {
            let subresource: WPESubresource
            let revision: Int

            init(_ version: WPEResourceVersion) {
                self.init(version.subresource, version.revision)
            }

            init(_ subresource: WPESubresource, _ revision: Int) {
                self.subresource = subresource
                self.revision = revision
            }
        }
        var dropped: Set<Int> = []
        var observed: Set<Revision> = []
        for step in graph.steps.reversed() {
            var kept = false
            for operation in step.operations.reversed() {
                let access = graph.accesses[operation]
                let writes = access.writes.map(Revision.init)
                if passes.contains(graph.operations[operation].pass) {
                    if case .draw = graph.operations[operation].kind {
                        for write in writes where observed.contains(write) {
                            observed.insert(Revision(write.subresource, write.revision - 1))
                        }
                        dropped.insert(operation)
                        continue
                    }
                    if !writes.contains(where: observed.contains) {
                        dropped.insert(operation)
                        continue
                    }
                }
                kept = true
                observed.formUnion(access.reads.map(Revision.init))
            }
            if kept, let encoder = step.encoder {
                let loaded = Set((encoder.colorAttachments + [encoder.depthAttachment].compactMap(\.self))
                    .filter { $0.load == .load }.map(\.subresource))
                observed.formUnion(step.reads.filter { loaded.contains($0.subresource) }.map(Revision.init))
            }
        }
        return dropped
    }

    private func encodeStep(_ index: Int, textures: inout [WPEResourceID: MTLTexture],
                            physicalTextures: [WPEResourceID: MTLTexture], bindings: inout WPEParityResourceBindings,
                            scope: inout WPEResourceBindingScope, frame: WPEParityFrameArena.Frame,
                            commandBuffer: MTLCommandBuffer, dropped: Set<Int>, shouldTransfer: (Int) -> Bool,
                            clearColor: (WPEPassIdentity) -> WPEClearColor?,
                            visit: DrawVisitor) throws {
        let step = graph.steps[index]
        let waitFences = waits[index, default: []].compactMap { fences[$0] }
        let fence = fences[index]

        func texture(_ id: WPEResourceID) throws -> MTLTexture {
            guard let texture = textures[id] else { throw WPEParityGraphExecutionError.missingTexture(id) }
            return texture
        }
        func blit(fenceOnly: Bool = false, _ body: (MTLBlitCommandEncoder) -> Void) throws {
            guard let encoder = commandBuffer.makeBlitCommandEncoder() else {
                throw WPEParityGraphExecutionError.encoderUnavailable
            }
            if let traceLabels {
                encoder.label = traceLabels.steps[index] + (fenceOnly ? " [fence-only]" : "")
            }
            for waitFence in waitFences {
                encoder.waitForFence(waitFence)
            }
            body(encoder)
            if let fence {
                encoder.updateFence(fence)
            }
            encoder.endEncoding()
        }

        let transfer = switch step.kind {
        case .copy, .resolve: true
        default: false
        }
        if step.operations.allSatisfy(dropped.contains) || transfer && !shouldTransfer(step.operations[0]) {
            // Consumers still need the graph's fence hand-over when this frame preserves old history.
            if !waitFences.isEmpty || fence != nil {
                try blit(fenceOnly: true) { _ in }
            }
            return
        }
        let pass = MTLRenderPassDescriptor()
        switch step.kind {
        case let .resourceScope(next, resources):
            scope = next
            textures = try Self.scopedTextures(physicalTextures, bindings: bindings, scope: next, resources: resources)
            return
        case let .swapResources(first, second):
            let (a, b) = try (texture(first), texture(second))
            textures[first] = b
            textures[second] = a
            var local = bindings[scope, default: [:]]
            let (aID, bID) = (local[first] ?? first, local[second] ?? second)
            local[first] = bID == first ? nil : bID
            local[second] = aID == second ? nil : aID
            bindings[scope] = local.isEmpty ? nil : local
            return
        case let .copy(source, destination):
            let (from, to) = try (texture(source), texture(destination))
            try blit {
                $0.copy(from: from, sourceSlice: 0, sourceLevel: 0, to: to, destinationSlice: 0, destinationLevel: 0,
                        sliceCount: 1, levelCount: from.mipmapLevelCount)
            }
            return
        case let .generateMips(id):
            let mipmapped = try texture(id)
            try blit { $0.generateMipmaps(for: mipmapped) }
            return
        case let .resolve(source, destination):
            // The source keeps its samples: the compiler stored them for this step and possibly later ones.
            let attachment: MTLRenderPassAttachmentDescriptor = textures[source]?.pixelFormat == .depth32Float
                ? pass.depthAttachment : pass.colorAttachments[0]
            attachment.texture = textures[source]
            attachment.loadAction = .load
            attachment.storeAction = .storeAndMultisampleResolve
            attachment.resolveTexture = textures[destination]
        case let .render(group):
            let unresolved = Set(step.operations.compactMap { operation -> WPEResourceID? in
                guard dropped.contains(operation), case let .resolve(_, destination) = graph.operations[operation].kind
                else { return nil }
                return destination
            })
            let uncovered = Set(step.operations.filter(dropped.contains).flatMap { graph.accesses[$0].writes.map(\.subresource) })
                .filter { textures[$0.resource]?.storageMode != .memoryless }
            for (slot, action) in group.colorAttachments.enumerated() {
                Self.configure(pass.colorAttachments[slot], action, textures, unresolved: unresolved)
                if case .dontCare = action.load, uncovered.contains(action.subresource) {
                    pass.colorAttachments[slot].loadAction = .load
                }
                if case .clear(.color) = action.load,
                   let operation = step.operations.reversed().first(where: { operation in
                       guard case let .clearColor(view, _) = graph.operations[operation].kind else { return false }
                       return view.resource == action.subresource.resource && (view.mips?.contains(action.subresource.mip) ?? true)
                   }), let color = clearColor(graph.operations[operation].pass) {
                    // Folded clears retain their original operation. Match the last clear of this exact view,
                    // so an effect's later clear cannot inherit a text background's live color.
                    pass.colorAttachments[slot].clearColor = MTLClearColor(red: color.red, green: color.green,
                                                                           blue: color.blue, alpha: color.alpha)
                }
            }
            if let depth = group.depthAttachment, let texture = textures[depth.subresource.resource] {
                Self.configure(pass.depthAttachment, depth, textures, unresolved: unresolved)
                if case .dontCare = depth.load, uncovered.contains(depth.subresource) {
                    pass.depthAttachment.loadAction = .load
                }
                if [.depth32Float_stencil8, .depth24Unorm_stencil8].contains(texture.pixelFormat) {
                    // D3D clears depth only; stencil keeps its contents unless it has no memory to keep them in.
                    let keeps = texture.storageMode != .memoryless
                    pass.stencilAttachment.texture = texture
                    pass.stencilAttachment.level = depth.subresource.mip
                    pass.stencilAttachment.loadAction = keeps ? .load : .dontCare
                    pass.stencilAttachment.storeAction = keeps ? .store : .dontCare
                }
            }
        }

        if let passProfile {
            passProfile.profiler.attach(pass, to: commandBuffer, label: passProfile.labels[index])
        }
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else {
            throw WPEParityGraphExecutionError.encoderUnavailable
        }
        if let traceLabels {
            encoder.label = traceLabels.steps[index]
        }
        defer { encoder.endEncoding() }
        for waitFence in waitFences {
            encoder.waitForFence(waitFence, before: .vertex)
        }
        for operation in step.operations {
            guard case .draw = graph.operations[operation].kind, !dropped.contains(operation) else { continue }
            try visit(operation, textures, frame) { provided in
                do {
                    try drawEncoder.encode(provided, frame: frame,
                                           hasDepthAttachment: pass.depthAttachment.texture != nil, on: encoder)
                } catch WPEParityExecutionError.arenaExhausted where provided.dropsWhenArenaIsFull {
                    droppedDraws += 1
                }
            }
        }
        if let fence {
            encoder.updateFence(fence, after: .fragment)
        }
    }

    private static func configure(_ attachment: MTLRenderPassAttachmentDescriptor, _ action: WPEAttachmentAction,
                                  _ textures: [WPEResourceID: MTLTexture], unresolved: Set<WPEResourceID>) {
        attachment.texture = textures[action.subresource.resource]
        attachment.level = action.subresource.mip
        switch action.load {
        case .load:
            attachment.loadAction = .load
        case .dontCare:
            attachment.loadAction = .dontCare
        case let .clear(.color(color)):
            attachment.loadAction = .clear
            (attachment as? MTLRenderPassColorAttachmentDescriptor)?.clearColor =
                MTLClearColor(red: color.red, green: color.green, blue: color.blue, alpha: color.alpha)
        case let .clear(.depth(depth)):
            attachment.loadAction = .clear
            (attachment as? MTLRenderPassDepthAttachmentDescriptor)?.clearDepth = depth
        }
        switch action.store {
        case .store:
            attachment.storeAction = .store
        case .dontCare:
            attachment.storeAction = .dontCare
        case let .multisampleResolve(into: destination) where unresolved.contains(destination):
            attachment.storeAction = .dontCare
        case let .storeAndMultisampleResolve(into: destination) where unresolved.contains(destination):
            attachment.storeAction = .store
        case let .multisampleResolve(into: destination):
            attachment.storeAction = .multisampleResolve
            attachment.resolveTexture = textures[destination]
        case let .storeAndMultisampleResolve(into: destination):
            attachment.storeAction = .storeAndMultisampleResolve
            attachment.resolveTexture = textures[destination]
        }
    }
}
#endif
