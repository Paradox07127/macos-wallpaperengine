import Foundation
import os

/// FileHandle is blocking I/O and must not occupy the cooperative executor; parse on this utility queue, not a detached Swift task.
enum WPEPackageIndexLoader {
    struct PreparedPackage: @unchecked Sendable {
        let package: WallpaperEnginePackage
        let handle: FileHandle
    }

    /// Caps concurrent parses at 2 so two displays/imports progress without multiplying the bounded-index budget under hostile simultaneous inputs.
    private static let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "com.livewallpaper.wpe-package-index"
        queue.qualityOfService = .utility
        queue.maxConcurrentOperationCount = 2
        return queue
    }()

    static func load(
        from packageURL: URL,
        limits: WallpaperEnginePackage.IndexLimits = .production
    ) async throws -> PreparedPackage {
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.addOperation {
                    do {
                        guard !cancelled.withLock({ $0 }) else { throw CancellationError() }
                        let handle = try WallpaperEnginePackage.openForReading(from: packageURL)
                        do {
                            let package = try WallpaperEnginePackage.parseIndex(
                                streamingFrom: handle,
                                limits: limits,
                                shouldCancel: { cancelled.withLock { $0 } }
                            )
                            guard !cancelled.withLock({ $0 }) else {
                                try? handle.close()
                                throw CancellationError()
                            }
                            continuation.resume(returning: PreparedPackage(package: package, handle: handle))
                        } catch {
                            try? handle.close()
                            throw error
                        }
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
    }
}
