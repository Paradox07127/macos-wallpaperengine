#if !LITE_BUILD
import Foundation
@testable import LiveWallpaper
import Security
import Testing

@Suite("Workshop services key verdicts")
@MainActor
struct WorkshopServicesTests {
    private static let currentKey = String(repeating: "a1b2c3d4", count: 4)
    private static let currentFingerprint = WorkshopQueryService.keyFingerprint(currentKey)
    private static let replacementKey = String(repeating: "0f1e2d3c", count: 4)
    private static let replacementFingerprint = WorkshopQueryService.keyFingerprint(replacementKey)

    @Test("Control: a rejection for the key that was replaced is still ignored")
    func rejectionForReplacedKeyStaysIgnored() async throws {
        let (services, keychain) = Self.makeServices()
        try await keychain.setWebAPIKey(Self.currentKey)
        await services.refreshAPIKeyStatus()
        try await keychain.setWebAPIKey(Self.replacementKey)

        await services.noteAuthVerdict(accepted: false, keyFingerprint: Self.currentFingerprint)

        #expect(!services.apiKeyRejected)
    }

    /// Control: a key the store has never read or written has no fingerprint,
    /// and "unknown" is not "different" — the rejection stands.
    @Test("Control: with no fingerprint on record a refresh keeps the rejection")
    func refreshKeepsRejectionWhenFingerprintUnknown() async throws {
        let (services, _) = Self.makeServices(stored: Self.currentKey)
        await services.refreshAPIKeyStatus()
        await services.noteAuthVerdict(accepted: false, keyFingerprint: "stale")
        try #require(services.apiKeyRejected)

        await services.refreshAPIKeyStatus()

        #expect(services.apiKeyRejected)
    }

    // MARK: - Verdict generations

    @Test("A rejection that straddles a save is discarded")
    func verdictStraddlingSaveIsDropped() async throws {
        let slot = CountingKeychainSlot(blockingReads: true)
        let (services, keychain) = Self.makeServices(slot: slot)
        try await keychain.setWebAPIKey(Self.currentKey)
        await services.refreshAPIKeyStatus()

        // Park the store on a read so the verdict's fingerprint lookup queues
        // behind it — and is answered "A" once released.
        let holder = Task { _ = try? await keychain.loadWebAPIKey() }
        while !slot.isBlockedInRead {
            await Task.yield()
        }
        let verdict = Task { @MainActor in
            await services.noteAuthVerdict(accepted: false, keyFingerprint: Self.currentFingerprint)
        }
        await Task.yield()
        slot.releaseReads()
        // No suspension between here and `verdict.value`: the acceptance lands
        // before the stale verdict can resume.
        await services.noteAuthVerdict(accepted: true, keyFingerprint: Self.replacementFingerprint)
        await holder.value
        await verdict.value

        #expect(!services.apiKeyRejected)
    }

    private static func makeServices(
        stored: String? = nil, slot: CountingKeychainSlot? = nil
    ) -> (WorkshopServices, WorkshopKeychainStore) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("workshop-services-\(UUID().uuidString)", isDirectory: true)
        let keychain = WorkshopKeychainStore(
            directory: directory, slot: slot?.slot() ?? WorkshopKeychainSlotSpy(stored: stored).slot()
        )
        let cache = WorkshopQueryCache(directoryURL: directory.appendingPathComponent("cache"))
        let service = WorkshopQueryService(keychain: keychain, cache: cache, countIssuedRequest: {})
        return (WorkshopServices(keychain: keychain, cache: cache, queryService: service), keychain)
    }
}

/// Counts reads and holds the first one open until released — only the first, so a code path that
/// reads again cannot hang the run.
/// @unchecked Sendable: every access to the stored state goes through `lock`.
private final class CountingKeychainSlot: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: String?
    private var reads = 0
    private var blockedInRead = false
    private var released = false
    private let blockingReads: Bool
    private let gate = DispatchSemaphore(value: 0)

    init(blockingReads: Bool = false) {
        self.blockingReads = blockingReads
    }

    var readCount: Int {
        lock.withLock { reads }
    }

    var isBlockedInRead: Bool {
        lock.withLock { blockedInRead }
    }

    func releaseReads() {
        lock.withLock { released = true }
        gate.signal()
    }

    func slot() -> WorkshopKeychainSlot {
        WorkshopKeychainSlot(
            exists: { [self] in lock.withLock { stored != nil } },
            read: { [self] in
                let blocks: Bool = lock.withLock {
                    reads += 1
                    let blocks = blockingReads && !released
                    blockedInRead = blocks
                    return blocks
                }
                if blocks {
                    gate.wait()
                    lock.withLock { blockedInRead = false }
                }
                return lock.withLock { stored.map { .found($0) } ?? .absent }
            },
            write: { [self] key in
                lock.withLock { stored = key }
                return errSecSuccess
            },
            delete: { [self] in
                lock.withLock { stored = nil }
                return errSecSuccess
            }
        )
    }
}
#endif
