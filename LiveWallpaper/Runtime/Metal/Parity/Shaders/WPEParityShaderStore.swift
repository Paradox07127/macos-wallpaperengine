#if !LITE_BUILD
import Foundation
import LiveWallpaperCore
import LiveWallpaperProWPE
import os

/// FIFO counting semaphore; a cancelled waiter throws CancellationError without taking a permit.
final class WPEParityShaderCompileLimiter: Sendable {
    static let shared = WPEParityShaderCompileLimiter(capacity: ProcessInfo.processInfo.activeProcessorCount)

    private struct State {
        var available: Int
        var waiters: [(id: UUID, continuation: CheckedContinuation<Void, Error>)] = []
    }

    private let state: OSAllocatedUnfairLock<State>

    init(capacity: Int) {
        state = OSAllocatedUnfairLock(initialState: State(available: max(1, capacity)))
    }

    func acquire() async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let granted: Bool? = state.withLock { state in
                    // Cancellation before enqueueing is only visible here: the handler found no waiter to remove.
                    if Task.isCancelled {
                        return false
                    }
                    if state.available > 0 {
                        state.available -= 1
                        return true
                    }
                    state.waiters.append((id, continuation))
                    return nil
                }
                switch granted {
                case true?: continuation.resume()
                case false?: continuation.resume(throwing: CancellationError())
                case nil: break
                }
            }
        } onCancel: {
            let waiter = state.withLock { state in
                state.waiters.firstIndex { $0.id == id }.map { state.waiters.remove(at: $0).continuation }
            }
            waiter?.resume(throwing: CancellationError())
        }
    }

    func release() {
        let next = state.withLock { state in
            if state.waiters.isEmpty {
                state.available += 1
                return nil as CheckedContinuation<Void, Error>?
            }
            return state.waiters.removeFirst().continuation
        }
        next?.resume()
    }
}

/// Loads running for each shader key; stores sharing one table start one load per key and join it otherwise.
actor WPEParityShaderInFlightTable {
    static let shared = WPEParityShaderInFlightTable()

    private var tasks: [WPEParityShaderKey: Task<WPEParityShaderArtifact, Error>] = [:]

    /// `joined` is false only for the caller whose `load` was started.
    func task(for key: WPEParityShaderKey,
              starting load: @escaping @Sendable () async throws -> WPEParityShaderArtifact)
        -> (task: Task<WPEParityShaderArtifact, Error>, joined: Bool) {
        if let task = tasks[key] {
            return (task, true)
        }
        // Isolated to this actor, so the entry is removed before any waiter sees the outcome.
        let task = Task {
            defer { tasks[key] = nil }
            return try await load()
        }
        tasks[key] = task
        return (task, false)
    }
}

actor WPEParityShaderStore {
    enum ArtifactError: Error, CustomStringConvertible {
        case invalidStages
        case invalidReflection
        case compilerUnavailable
        case precompiledUnavailable(String)

        var description: String {
            switch self {
            case .invalidStages: "WPE shader stages are invalid"
            case .invalidReflection: "WPE shader reflection is invalid"
            case .compilerUnavailable: "WPE shader compiler is unavailable"
            case let .precompiledUnavailable(key): "WPE precompiled shader is missing or invalid: \(key)"
            }
        }
    }

    /// Each request has one outcome: memoryHits, joinedRequests, diskHits or compilations.
    struct Statistics: Sendable, Equatable {
        var requests = 0
        var memoryHits = 0
        var joinedRequests = 0
        var diskHits = 0
        /// Includes disk entries that failed decode.
        var compilations = 0
        /// Compilations that threw or whose output failed decode.
        var compilationFailures = 0
    }

    private let compiler: (any WPEParityShaderCompiling)?
    private let policy: WPEParityShaderPolicy
    private let diskCache: WPEParityShaderDiskCache
    private let limiter: WPEParityShaderCompileLimiter
    private let inFlight: WPEParityShaderInFlightTable
    private let fallback: WPEHLSLProgram?
    private var memory: [WPEParityShaderKey: WPEParityShaderArtifact] = [:]
    private nonisolated let counts = OSAllocatedUnfairLock(initialState: Statistics())
    private nonisolated let fallbackReasons = OSAllocatedUnfairLock(initialState: [WPEHLSLProgram: String]())

    nonisolated var statistics: Statistics {
        counts.withLock { $0 }
    }

    nonisolated var fallbacks: [WPEHLSLProgram: String] {
        fallbackReasons.withLock { $0 }
    }

    init(compiler: (any WPEParityShaderCompiling)?, diskCache: WPEParityShaderDiskCache,
         policy: WPEParityShaderPolicy = .compileAllowed,
         limiter: WPEParityShaderCompileLimiter = .shared,
         inFlight: WPEParityShaderInFlightTable = WPEParityShaderInFlightTable(),
         fallback: WPEHLSLProgram? = nil) {
        self.compiler = compiler
        self.fallback = fallback
        self.policy = policy
        self.diskCache = diskCache
        self.limiter = limiter
        self.inFlight = diskCache.usesSharedInFlight ? inFlight : WPEParityShaderInFlightTable()
    }

    func artifact(for request: WPEParityShaderCompileRequest) async throws -> WPEParityShaderArtifact {
        do {
            return try await storedArtifact(for: request)
        } catch let failure as any WPEParityShaderStageFailure {
            guard let fallback, failure.stage != .geometry else { throw failure }
            var program = request.program
            program.fragment = fallback.fragment
            if failure.stage == .vertex {
                program.vertex = fallback.vertex
            }
            guard program != request.program else { throw failure }
            Logger.warning("WPE parity \(failure.stage.rawValue) stage compiles dx11fallback instead: \(failure)",
                           category: .wpeRender)
            fallbackReasons.withLock { $0[request.program] = failure.description }
            let substitute = WPEParityShaderCompileRequest(
                program: program, compilerIdentity: request.compilerIdentity, options: request.options,
                bindingABIVersion: request.bindingABIVersion
            )
            let artifact = try await artifact(for: substitute)
            await diskCache.writeFallback(substitute.key, for: request.key)
            memory[request.key] = artifact
            return artifact
        }
    }

    private func storedArtifact(for request: WPEParityShaderCompileRequest) async throws -> WPEParityShaderArtifact {
        count(\.requests)
        if let artifact = memory[request.key] {
            count(\.memoryHits)
            return artifact
        }
        // Published capsules are immutable. Do not join an app's shared compile, touch LRU timestamps,
        // repair a damaged entry, or request a permit when an extension has only precompiled access.
        if policy == .precompiledOnly {
            var stored = await diskCache.read(request.key, readOnly: true)
            if stored == nil {
                stored = await diskCache.readFallback(for: request.key)
            }
            guard let compiled = stored,
                  let artifact = try? Self.decode(compiled, for: request) else {
                throw ArtifactError.precompiledUnavailable(request.key.rawValue)
            }
            count(\.diskHits)
            memory[request.key] = artifact
            return artifact
        }
        let (task, joined) = await inFlight.task(for: request.key) { try await self.load(request) }
        guard joined else {
            return try await task.value
        }
        count(\.joinedRequests)
        let artifact = try await task.value
        memory[request.key] = artifact
        return artifact
    }

    private func load(_ request: WPEParityShaderCompileRequest) async throws -> WPEParityShaderArtifact {
        if let compiled = await diskCache.read(request.key) {
            if let artifact = try? Self.decode(compiled, for: request) {
                count(\.diskHits)
                memory[request.key] = artifact
                return artifact
            }
            await diskCache.remove(request.key)
        }
        count(\.compilations)
        let compiled: WPEParityCompiledStages
        let artifact: WPEParityShaderArtifact
        do {
            compiled = try await compileHoldingPermit(request)
            artifact = try Self.decode(compiled, for: request)
        } catch {
            count(\.compilationFailures)
            throw error
        }
        await diskCache.write(compiled, for: request.key)
        memory[request.key] = artifact
        return artifact
    }

    private func compileHoldingPermit(_ request: WPEParityShaderCompileRequest) async throws -> WPEParityCompiledStages {
        guard let compiler else { throw ArtifactError.compilerUnavailable }
        try await limiter.acquire()
        defer { limiter.release() }
        return try await compiler.compile(request)
    }

    private nonisolated func count(_ outcome: any WritableKeyPath<Statistics, Int> & Sendable) {
        counts.withLock { $0[keyPath: outcome] += 1 }
    }

    private static func decode(_ compiled: WPEParityCompiledStages,
                               for request: WPEParityShaderCompileRequest) throws -> WPEParityShaderArtifact {
        guard Set(compiled.stages.keys) == request.stages,
              compiled.stages[.vertex] != nil, compiled.stages[.fragment] != nil else {
            throw ArtifactError.invalidStages
        }
        let geometry = request.stages.contains(.geometry)
        func stage(_ name: WPEParityShaderKey.Stage) throws -> WPEParityShaderArtifact.Stage {
            guard let bytes = compiled.stages[name], !bytes.metallib.isEmpty,
                  (bytes.stageIn?.isEmpty == false) == (geometry && name == .vertex) else {
                throw ArtifactError.invalidStages
            }
            let reflection = try JSONDecoder().decode(WPEStageReflection.self, from: bytes.reflectionJSON)
            guard reflection.schema == 1, reflection.stage.rawValue == name.rawValue, !reflection.entry.isEmpty else {
                throw ArtifactError.invalidReflection
            }
            return .init(metallib: bytes.metallib, reflection: reflection, functionName: reflection.entry,
                         stageIn: bytes.stageIn)
        }
        return try WPEParityShaderArtifact(vertex: stage(.vertex), fragment: stage(.fragment),
                                           geometry: compiled.stages[.geometry] == nil ? nil : stage(.geometry))
    }
}
#endif
