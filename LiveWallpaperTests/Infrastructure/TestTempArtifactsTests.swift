#if DEBUG && !LITE_BUILD
import Foundation
@testable import LiveWallpaper
import Testing

@Suite("Test temp artifacts")
struct TestTempArtifactsTests {
    private final class UndeletableFileManager: FileManager {
        override func removeItem(at _: URL) throws {
            throw CocoaError(.fileWriteNoPermission)
        }
    }

    @Test func purgeReportsNothingFreedWhenEveryDeleteFails() throws {
        let fixtureBytes = 32 * 1024 * 1024
        let fixture = TestTempArtifacts.rootURL.appendingPathComponent("inplace-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: fixture, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: fixture) }
        try Data(repeating: 1, count: fixtureBytes).write(to: fixture.appendingPathComponent("payload.bin"))

        let freed = TestTempArtifacts.purge(fileManager: UndeletableFileManager())

        #expect(FileManager.default.fileExists(atPath: fixture.path))
        #expect(freed < UInt64(fixtureBytes), "a purge whose deletes all failed would report the fixture as freed")
    }

    /// Deletes nothing but `target`, and lands a same-sized artifact the moment it does, as a concurrent test would.
    private final class RefillingFileManager: FileManager {
        let target: URL
        let refill: URL
        private(set) var removed: [URL] = []

        init(target: URL, refill: URL) {
            self.target = target
            self.refill = refill
            super.init()
        }

        override func removeItem(at url: URL) throws {
            removed.append(url)
            guard url.standardizedFileURL == target.standardizedFileURL else { return }
            try super.removeItem(at: url)
            try super.createDirectory(at: refill, withIntermediateDirectories: true)
            try Data(repeating: 1, count: 4 * 1024 * 1024).write(to: refill.appendingPathComponent("payload.bin"))
        }
    }

    @Test func purgeCountsWhatItDeletedNotWhatArrivedMeanwhile() throws {
        let fixture = TestTempArtifacts.rootURL.appendingPathComponent("inplace-\(UUID().uuidString)", isDirectory: true)
        let refill = TestTempArtifacts.rootURL.appendingPathComponent("inplace-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: fixture, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: fixture)
            try? FileManager.default.removeItem(at: refill)
        }
        try Data(repeating: 1, count: 4 * 1024 * 1024).write(to: fixture.appendingPathComponent("payload.bin"))

        let freed = TestTempArtifacts.purge(fileManager: RefillingFileManager(target: fixture, refill: refill))

        #expect(freed >= 4 * 1024 * 1024, "an artifact written during the purge cancelled out the one it deleted")
    }

    @Test func purgeStillFindsDirectoriesOfRemovedTestPrefixes() throws {
        let fixtures = ["SettingsManagerMigrationTests-", "SettingsManagerUnwritable-"].map {
            TestTempArtifacts.rootURL.appendingPathComponent("\($0)\(UUID().uuidString)", isDirectory: true)
        }
        for fixture in fixtures {
            try FileManager.default.createDirectory(at: fixture, withIntermediateDirectories: true)
        }
        defer { for fixture in fixtures { try? FileManager.default.removeItem(at: fixture) } }
        let recorder = RefillingFileManager(target: URL(fileURLWithPath: "/nonexistent"), refill: URL(fileURLWithPath: "/nonexistent"))

        TestTempArtifacts.purge(fileManager: recorder)

        let removed = Set(recorder.removed.map(\.lastPathComponent))
        #expect(fixtures.allSatisfy { removed.contains($0.lastPathComponent) }, "leftovers from the old SettingsManager tests are no longer purged")
    }
}
#endif
