#if DEBUG && !LITE_BUILD
import Foundation
@testable import LiveWallpaper
import Testing

@Suite("Test temp artifacts")
struct TestTempArtifactsTests {
    /// Refuses every delete, so a purge through it leaves the shared temp directory untouched.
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
        // Other suites' temp dirs may come and go between the two scans; the fixture's size bounds that noise.
        #expect(freed < UInt64(fixtureBytes), "a purge whose deletes all failed would report the fixture as freed")
    }
}
#endif
