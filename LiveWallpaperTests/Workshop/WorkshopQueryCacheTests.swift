#if !LITE_BUILD
import Darwin
import Foundation
import Security
import Testing
@testable import LiveWallpaper

private final class TestClock: @unchecked Sendable { // single `Date`, guarded by `lock`
    private let lock = NSLock()
    private var current: Date

    init(_ start: Date) {
        current = start
    }

    func read() -> Date {
        lock.withLock { current }
    }

    func advance(_ seconds: TimeInterval) {
        lock.withLock { current += seconds }
    }
}

@Suite("WorkshopQueryCache")
struct WorkshopQueryCacheTests {

    private static func samplePage() -> WorkshopQueryPage {
        WorkshopQueryPage(
            items: [
                WorkshopQueryItem(
                    id: 123,
                    rawTitle: "Aurora",
                    shortDescription: "Test item",
                    creatorID: "76561190000000000",
                    creatorPersonaName: "Creator",
                    previewImageURL: URL(string: "https://steamuserimages-a.akamaihd.net/test.jpg"),
                    fileSizeBytes: 42,
                    timeUpdated: Date(timeIntervalSince1970: 9_000),
                    subscriptionCount: 7,
                    rating: .score(0.9, votesUp: 9, votesDown: 1),
                    timeCreated: Date(timeIntervalSince1970: 8000),
                    commentCount: 3,
                    requiredItemIDs: [456, 789],
                    tags: ["Scene"],
                    visibility: .public,
                    isBanned: false,
                    steamCommunityURL: URL(string: "https://steamcommunity.com/sharedfiles/filedetails/?id=123")!
                )
            ],
            nextCursor: "next",
            totalAvailable: 1,
            sourceItemCount: 2,
            totalPages: 7
        )
    }

    /// The store bumps mtime on every read for LRU, so an mtime-based TTL would
    /// keep a page alive forever while the user keeps paging back to it.
    @Test("Reading a cached page does not extend its time to live")
    func readDoesNotExtendTimeToLive() async {
        let fileManager = FileManager.default
        let directory = fileManager.temporaryDirectory
            .appendingPathComponent("workshop-query-cache-ttl-\(UUID().uuidString)", isDirectory: true)
        defer { try? fileManager.removeItem(at: directory) }

        let clock = TestClock(Date(timeIntervalSince1970: 10000))
        let cache = WorkshopQueryCache(directoryURL: directory, now: { clock.read() })
        let page = Self.samplePage()
        await cache.write(page, forKey: "ttl-key")

        clock.advance(200)
        #expect(await cache.read(forKey: "ttl-key") == page, "still inside the 300 s TTL")

        clock.advance(200)
        #expect(await cache.read(forKey: "ttl-key") == nil, "400 s after the write, regardless of the read at 200 s")
    }

    @Test("Cache writes, reads, sizes, and clears pages on disk")
    func cacheRoundTripsPagesOnDisk() async {
        let fileManager = FileManager.default
        let directory = fileManager.temporaryDirectory
            .appendingPathComponent("workshop-query-cache-\(UUID().uuidString)", isDirectory: true)
        defer { try? fileManager.removeItem(at: directory) }

        let cache = WorkshopQueryCache(
            directoryURL: directory,
            now: { Date(timeIntervalSince1970: 10000) }
        )
        let page = Self.samplePage()

        await cache.write(page, forKey: "test-key")

        #expect(await cache.read(forKey: "test-key") == page)
        #expect(await cache.sizeBytes() > 0)

        await cache.clear()

        #expect(await cache.read(forKey: "test-key") == nil)
        #expect(await cache.sizeBytes() == 0)
    }

    @Test("A page cached under the previous payload schema is not served")
    func previousSchemaPayloadMisses() async throws {
        let fileManager = FileManager.default
        let directory = fileManager.temporaryDirectory
            .appendingPathComponent("workshop-query-cache-schema-\(UUID().uuidString)", isDirectory: true)
        defer { try? fileManager.removeItem(at: directory) }
        let cache = WorkshopQueryCache(directoryURL: directory)

        // A 64-hex key is stored as `<key>.json`; this is the pre-schema shape.
        let key = String(repeating: "ab", count: 32)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(#"{"items":[],"nextCursor":null,"totalAvailable":1}"#.utf8)
            .write(to: directory.appendingPathComponent("\(key).json"))

        #expect(await cache.read(forKey: key) == nil)

        // Every current field but an older version number: the version check,
        // not a missing field, is what rejects it.
        for version in [1, 2, 3] {
            try Data(#"{"schemaVersion":\#(version),"items":[],"nextCursor":null,"totalAvailable":1,"sourceItemCount":0,"totalPages":1}"#.utf8)
                .write(to: directory.appendingPathComponent("\(key).json"))
            #expect(await cache.read(forKey: key) == nil, "schema \(version) must miss")
        }

        await cache.write(Self.samplePage(), forKey: key)
        let restored = await cache.read(forKey: key)
        #expect(restored == Self.samplePage())
        #expect(restored?.sourceItemCount == 2)
        #expect(restored?.totalPages == 7)
    }

    @Test("Item ratings, creation time, comment count and children round-trip")
    func itemFieldsRoundTrip() async throws {
        let fileManager = FileManager.default
        let directory = fileManager.temporaryDirectory
            .appendingPathComponent("workshop-query-cache-fields-\(UUID().uuidString)", isDirectory: true)
        defer { try? fileManager.removeItem(at: directory) }
        let cache = WorkshopQueryCache(directoryURL: directory)

        let scored = try #require(Self.samplePage().items.first)
        let starredURL = try #require(URL(string: "https://steamcommunity.com/sharedfiles/filedetails/?id=124"))
        let starred = WorkshopQueryItem(
            id: 124,
            rawTitle: "Nebula",
            shortDescription: "",
            creatorID: nil,
            creatorPersonaName: nil,
            previewImageURL: nil,
            fileSizeBytes: nil,
            timeUpdated: nil,
            subscriptionCount: nil,
            rating: .stars(4, totalVotes: 175),
            tags: [],
            visibility: .public,
            isBanned: false,
            steamCommunityURL: starredURL
        )
        let page = WorkshopQueryPage(
            items: [scored, starred], nextCursor: nil, totalAvailable: 2, sourceItemCount: 2, totalPages: 1
        )
        await cache.write(page, forKey: "fields")

        let restored = try #require(await cache.read(forKey: "fields"))
        #expect(restored == page)
        #expect(restored.items[0].rating == .score(0.9, votesUp: 9, votesDown: 1))
        #expect(restored.items[0].timeCreated == Date(timeIntervalSince1970: 8000))
        #expect(restored.items[0].commentCount == 3)
        #expect(restored.items[0].requiredItemIDs == [456, 789])
        #expect(restored.items[1].rating == .stars(4, totalVotes: 175))
        #expect(restored.items[1].timeCreated == nil)
        #expect(restored.items[1].requiredItemIDs == [])
    }

    /// The cache stores the wire title, not the localized fallback, or a page cached under one app
    /// language would show that language's "Workshop item N" after a switch.
    @Test("An untitled item stays untitled through the cache and still falls back to its id")
    func untitledItemRoundTripsAsUntitled() async throws {
        let fileManager = FileManager.default
        let directory = fileManager.temporaryDirectory
            .appendingPathComponent("workshop-query-cache-untitled-\(UUID().uuidString)", isDirectory: true)
        defer { try? fileManager.removeItem(at: directory) }
        let cache = WorkshopQueryCache(directoryURL: directory)

        let untitledURL = try #require(URL(string: "https://steamcommunity.com/sharedfiles/filedetails/?id=124"))
        let untitled = WorkshopQueryItem(
            id: 124,
            rawTitle: nil,
            shortDescription: "",
            creatorID: nil,
            creatorPersonaName: nil,
            previewImageURL: nil,
            fileSizeBytes: nil,
            timeUpdated: nil,
            subscriptionCount: nil,
            rating: nil,
            tags: [],
            visibility: .public,
            isBanned: false,
            steamCommunityURL: untitledURL
        )
        await cache.write(
            WorkshopQueryPage(items: [untitled], nextCursor: nil, totalAvailable: 1, sourceItemCount: 1, totalPages: 1),
            forKey: "untitled"
        )

        let restored = try #require(await cache.read(forKey: "untitled")?.items.first)
        #expect(restored.rawTitle == nil)
        #expect(restored.title.contains("124"))
        #expect(restored == untitled)
    }
}

/// Shared with the Workshop service tests so no test ever writes the developer's real keychain.
final class WorkshopKeychainSlotSpy: @unchecked Sendable { // state guarded by `lock`
    private let lock = NSLock()
    private var stored: String?
    private let readDenied: Bool
    private let writeStatus: OSStatus

    init(stored: String? = nil, readDenied: Bool = false, writeStatus: OSStatus = errSecSuccess) {
        self.stored = stored
        self.readDenied = readDenied
        self.writeStatus = writeStatus
    }

    var storedKey: String? { lock.withLock { stored } }

    func slot() -> WorkshopKeychainSlot {
        WorkshopKeychainSlot(
            exists: { [self] in lock.withLock { stored != nil } },
            read: { [self] in
                lock.withLock {
                    if readDenied { return .denied }
                    return stored.map { .found($0) } ?? .absent
                }
            },
            write: { [self] key in
                lock.withLock {
                    guard writeStatus == errSecSuccess else { return writeStatus }
                    stored = key
                    return errSecSuccess
                }
            },
            delete: { [self] in lock.withLock { stored = nil; return errSecSuccess } }
        )
    }
}

@Suite("WorkshopKeychainStore")
struct WorkshopKeychainStoreTests {

    private static let sampleKey = String(repeating: "a1b2c3d4", count: 4)

    private static func makeStore(
        slot: WorkshopKeychainSlotSpy
    ) -> (store: WorkshopKeychainStore, fileURL: URL, directory: URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("workshop-apikey-\(UUID().uuidString)", isDirectory: true)
        let store = WorkshopKeychainStore(directory: directory, slot: slot.slot())
        return (store, directory.appendingPathComponent("steam-webapi.key"), directory)
    }

    private static func writeContainerFile(_ key: String, at url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try Data(key.utf8).write(to: url)
    }

    /// The keychain outranks the file: a save writes the keychain first and only then drops the file,
    /// so whenever both exist the file is the stale side.
    @Test("A corrupt leftover file does not shadow a valid keychain key")
    func corruptFileDoesNotShadowKeychain() async throws {
        let spy = WorkshopKeychainSlotSpy(stored: Self.sampleKey)
        let env = Self.makeStore(slot: spy)
        defer { try? FileManager.default.removeItem(at: env.directory) }
        try Self.writeContainerFile("not-a-hex-key!", at: env.fileURL)

        let loaded = try await env.store.loadWebAPIKey()
        #expect(loaded == Self.sampleKey)
        #expect(!FileManager.default.fileExists(atPath: env.fileURL.path),
                "the corrupt leftover is dropped, not kept to shadow the next load")
    }

    @Test("A leftover file never overwrites a newer keychain key")
    func leftoverFileNeverOverwritesKeychain() async throws {
        let newerKey = String(repeating: "f9e8d7c6", count: 4)
        let spy = WorkshopKeychainSlotSpy(stored: newerKey)
        let env = Self.makeStore(slot: spy)
        defer { try? FileManager.default.removeItem(at: env.directory) }
        // Same shape-valid content the pre-keychain versions persisted.
        try Self.writeContainerFile(Self.sampleKey, at: env.fileURL)

        let loaded = try await env.store.loadWebAPIKey()
        #expect(loaded == newerKey, "the keychain value wins")
        #expect(spy.storedKey == newerKey, "migration must not write the stale file over it")
        #expect(!FileManager.default.fileExists(atPath: env.fileURL.path))
    }

    @Test("Saving stores the key in the keychain, and Forget takes it back out")
    func saveAndForgetRoundTrip() async throws {
        let spy = WorkshopKeychainSlotSpy()
        let env = Self.makeStore(slot: spy)
        defer { try? FileManager.default.removeItem(at: env.directory) }

        try await env.store.setWebAPIKey(Self.sampleKey)
        #expect(spy.storedKey == Self.sampleKey)
        #expect(await env.store.hasWebAPIKey())
        #expect(try await env.store.loadWebAPIKey() == Self.sampleKey)

        try await env.store.deleteWebAPIKey()

        #expect(await env.store.hasWebAPIKey() == false)
        #expect(try await env.store.loadWebAPIKey() == nil)
    }

    @Test("The container file is imported into the keychain and then removed")
    func containerFileMigratesIntoTheKeychain() async throws {
        let spy = WorkshopKeychainSlotSpy()
        let env = Self.makeStore(slot: spy)
        defer { try? FileManager.default.removeItem(at: env.directory) }
        try Self.writeContainerFile(Self.sampleKey, at: env.fileURL)

        #expect(try await env.store.loadWebAPIKey() == Self.sampleKey)

        #expect(spy.storedKey == Self.sampleKey)
        #expect(FileManager.default.fileExists(atPath: env.fileURL.path) == false)
    }

    @Test("A legacy symlink is rejected without changing its target")
    func legacySymlinkIsRejectedWithoutChangingTarget() async throws {
        let spy = WorkshopKeychainSlotSpy()
        let env = Self.makeStore(slot: spy)
        defer { try? FileManager.default.removeItem(at: env.directory) }
        try FileManager.default.createDirectory(
            at: env.directory, withIntermediateDirectories: true
        )
        let targetURL = env.directory.appendingPathComponent("symlink-target.key")
        try Data(Self.sampleKey.utf8).write(to: targetURL)
        try FileManager.default.createSymbolicLink(
            at: env.fileURL,
            withDestinationURL: targetURL
        )

        #expect(try await env.store.loadWebAPIKey() == nil)
        #expect(spy.storedKey == nil)
        #expect(FileManager.default.fileExists(atPath: env.fileURL.path) == false)
        #expect(try String(contentsOf: targetURL, encoding: .utf8) == Self.sampleKey)
        #expect(await env.store.hasWebAPIKey() == false)
    }

    @Test("An oversized legacy file is rejected and removed")
    func oversizedLegacyFileIsRejected() async throws {
        let spy = WorkshopKeychainSlotSpy()
        let env = Self.makeStore(slot: spy)
        defer { try? FileManager.default.removeItem(at: env.directory) }
        try Self.writeContainerFile(String(repeating: "a", count: 65), at: env.fileURL)

        #expect(try await env.store.loadWebAPIKey() == nil)
        #expect(spy.storedKey == nil)
        #expect(FileManager.default.fileExists(atPath: env.fileURL.path) == false)
    }

    @Test("A directory at the former file path survives migration and deletion")
    func directoryIsNeverRemovedAsAKey() async throws {
        let spy = WorkshopKeychainSlotSpy()
        let env = Self.makeStore(slot: spy)
        defer { try? FileManager.default.removeItem(at: env.directory) }
        let child = env.fileURL.appendingPathComponent("unrelated")
        try Self.writeContainerFile("keep", at: child)

        #expect(try await env.store.loadWebAPIKey() == nil)
        try await env.store.setWebAPIKey(Self.sampleKey)
        try await env.store.deleteWebAPIKey()
        #expect(try String(contentsOf: child, encoding: .utf8) == "keep")
        #expect(spy.storedKey == nil)
    }

    @Test("Forget clears the keychain even when the legacy file path cannot be inspected")
    func forgetClearsKeychainPastLegacyFileFailure() async throws {
        let spy = WorkshopKeychainSlotSpy(stored: Self.sampleKey)
        let parent = FileManager.default.temporaryDirectory
            .appendingPathComponent("workshop-apikey-\(UUID().uuidString)", isDirectory: false)
        defer { try? FileManager.default.removeItem(at: parent) }
        // A file where the Workshop directory should be: lstat of the legacy path fails with ENOTDIR.
        try Data().write(to: parent)
        let store = WorkshopKeychainStore(directory: parent, slot: spy.slot())

        await #expect(throws: WorkshopKeychainStore.WorkshopKeychainError.ioFailure) {
            try await store.deleteWebAPIKey()
        }
        #expect(spy.storedKey == nil, "a legacy-file error kept the Web API key in the keychain")
    }

    @Test("A legacy key file that cannot be read is reported, not treated as no key")
    func unreadableLegacyFileIsAnError() async throws {
        let spy = WorkshopKeychainSlotSpy()
        let env = Self.makeStore(slot: spy)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: env.fileURL.path)
            try? FileManager.default.removeItem(at: env.directory)
        }
        try Self.writeContainerFile(Self.sampleKey, at: env.fileURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: env.fileURL.path)
        try #require(await env.store.hasWebAPIKey())

        await #expect(throws: WorkshopKeychainStore.WorkshopKeychainError.ioFailure) {
            try await env.store.loadWebAPIKey()
        }
        #expect(FileManager.default.fileExists(atPath: env.fileURL.path), "the only copy of the key was dropped")
    }

    @Test("Legacy metadata requires a regular file owned by the current user")
    func legacyMetadataRequiresExpectedOwner() throws {
        let spy = WorkshopKeychainSlotSpy()
        let env = Self.makeStore(slot: spy)
        defer { try? FileManager.default.removeItem(at: env.directory) }
        try Self.writeContainerFile(Self.sampleKey, at: env.fileURL)

        #expect(WorkshopKeychainStore.legacyFileMetadataIsSafe(at: env.fileURL))
        #expect(
            WorkshopKeychainStore.legacyFileMetadataIsSafe(
                at: env.fileURL,
                expectedOwner: geteuid() &+ 1
            ) == false
        )
    }

    @Test("A refused keychain write keeps the container file and the key")
    func refusedWriteKeepsTheContainerFile() async throws {
        let spy = WorkshopKeychainSlotSpy(writeStatus: errSecAuthFailed)
        let env = Self.makeStore(slot: spy)
        defer { try? FileManager.default.removeItem(at: env.directory) }
        try Self.writeContainerFile(Self.sampleKey, at: env.fileURL)

        #expect(try await env.store.loadWebAPIKey() == Self.sampleKey)

        #expect(spy.storedKey == nil)
        #expect(FileManager.default.fileExists(atPath: env.fileURL.path))
    }

    @Test("A refused read reports denial, not a missing key")
    func deniedReadIsDistinctFromNoKey() async throws {
        let spy = WorkshopKeychainSlotSpy(stored: Self.sampleKey, readDenied: true)
        let env = Self.makeStore(slot: spy)
        defer { try? FileManager.default.removeItem(at: env.directory) }

        await #expect(throws: WorkshopKeychainStore.WorkshopKeychainError.accessDenied) {
            _ = try await env.store.loadWebAPIKey()
        }
        #expect(await env.store.readWasDenied)
        // The attribute probe must keep saying "there is a key here", or the UI
        // sends the user back to Steam for one they already have.
        #expect(await env.store.hasWebAPIKey())

        try Self.writeContainerFile(String(repeating: "b", count: 32), at: env.fileURL)
        await #expect(throws: WorkshopKeychainStore.WorkshopKeychainError.accessDenied) {
            _ = try await env.store.loadWebAPIKey()
        }
        #expect(spy.storedKey == Self.sampleKey)
        #expect(FileManager.default.fileExists(atPath: env.fileURL.path))
    }
}
#endif
