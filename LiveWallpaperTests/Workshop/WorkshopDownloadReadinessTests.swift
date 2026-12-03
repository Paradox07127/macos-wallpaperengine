#if !LITE_BUILD
import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import os
import Testing

@Suite("Workshop download readiness", .serialized)
@MainActor
struct WorkshopDownloadReadinessTests {
    private func makeService(function: String = #function) throws -> SteamCMDDoctorService {
        let scratch = try TestScratch.defaultsSuite(
            prefix: "LiveWallpaperTests.DownloadReadiness", function: function
        )
        return SteamCMDDoctorService(defaults: scratch.defaults)
    }

    /// A bookmark the shared resolver can actually resolve (plain bookmark to a
    /// real folder; the live resolver falls back to plain resolution).
    private func resolvableBookmark() throws -> (bookmark: Data, directory: URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DownloadReadiness-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return try (dir.bookmarkData(), dir)
    }

    private func configureAllGreen(_ service: SteamCMDDoctorService, bookmark: Data) {
        service.binaryPath = "/tmp/steamcmd"
        service.workdirBookmarkData = bookmark
        service.username = "someone"
        service.setProbe(.binaryIdentity, status: .green(detail: "ok"))
        service.setProbe(.cachedLogin, status: .green(detail: "someone"))
    }

    @Test("A red binary-identity probe blocks downloads")
    func redIdentityProbeBlocksDownloads() throws {
        let service = try makeService()
        let grant = try resolvableBookmark()
        defer { try? FileManager.default.removeItem(at: grant.directory) }
        configureAllGreen(service, bookmark: grant.bookmark)
        service.setProbe(.binaryIdentity, status: .red(message: "signature mismatch", command: nil))

        #expect(service.downloadBlocker != nil)
    }

    @Test("Removing the saved session stops an in-flight result from greening the probe")
    func removedSessionIgnoresInFlightResults() throws {
        let service = try makeService()
        let grant = try resolvableBookmark()
        defer { try? FileManager.default.removeItem(at: grant.directory) }
        configureAllGreen(service, bookmark: grant.bookmark)
        let inFlight = service.accountGeneration

        service.forgetSignedInSession()

        #expect(service.username == "someone")
        #expect(service.cachedLoginVerdict == nil)
        #expect(!service.isGreen(.cachedLogin))

        service.noteSuccessfulSteamOperation(generation: inFlight)
        #expect(!service.isGreen(.cachedLogin))

        service.noteSuccessfulSteamOperation(generation: service.accountGeneration)
        #expect(service.isGreen(.cachedLogin))
    }

    @Test("A finished download is authorized by containment, not by the reported path")
    func downloadedItemDirectoryIsRevalidated() async throws {
        let doctor = try makeService()
        let fm = FileManager.default
        let root = fm.temporaryDirectory
            .appendingPathComponent("DownloadContainment-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        let steamRoot = root.appendingPathComponent("Steam", isDirectory: true)
        let content = steamRoot
            .appendingPathComponent("steamapps/workshop/content/431960", isDirectory: true)
        let outside = root.appendingPathComponent("outside", isDirectory: true)
        try fm.createDirectory(at: content, withIntermediateDirectories: true)
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: outside.appendingPathComponent("project.json"))

        let item = content.appendingPathComponent("100", isDirectory: true)
        try fm.createDirectory(at: item, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: item.appendingPathComponent("project.json"))

        #expect(
            await doctor.authorizedDownloadedItemDirectory(workshopID: "100", steamRoot: steamRoot)?.path
                == item.resolvingSymlinksInPath().path
        )

        try fm.removeItem(at: item)
        try fm.createSymbolicLink(at: item, withDestinationURL: outside)
        #expect(await doctor.authorizedDownloadedItemDirectory(workshopID: "100", steamRoot: steamRoot) == nil)

        #expect(await doctor.authorizedDownloadedItemDirectory(workshopID: "200", steamRoot: steamRoot) == nil)
    }

    @Test("A connector reply from a previous binding does not adopt", .timeLimit(.minutes(1)), arguments: [false, true])
    func lateConnectorReplyCannotAdoptChangedBinding(changeAccount: Bool) async throws {
        let fixture = try AdoptionLibraryFixture()
        defer { fixture.discard() }
        let reply = AdoptionReplyGate()
        defer { Task { await reply.release() } }
        let doctor = SteamCMDDoctorService(
            defaults: fixture.suite.defaults,
            operationCoordinator: SteamCMDDoctorOperationCoordinator(),
            downloadOperation: { @Sendable _, _, _, _ in await .success(reply.wait()) }
        )
        configureAllGreen(doctor, bookmark: fixture.bookmark)
        doctor.lastBinarySHA256 = "fixture-sha"
        let callbacks = AdoptionCallbackLog()
        let task = Task {
            await doctor.downloadWorkshopItem(100) { @Sendable url in
                callbacks.paths.append(url.path(percentEncoded: false))
                return url.path(percentEncoded: false)
            }
        }
        await waitForInventory { await reply.hasStarted }
        #expect(await reply.hasStarted)
        if changeAccount {
            try doctor.setUsername("bob")
            try doctor.setUsername("someone")
        } else {
            doctor.workdirBookmarkData = fixture.otherBookmark
            doctor.workdirBookmarkData = fixture.bookmark
        }
        await reply.release()
        let result = await task.value
        #expect(callbacks.paths.isEmpty)
        guard case .failed = result else {
            Issue.record("a late connector reply adopted content after the binding changed")
            return
        }
        #expect(doctor.lastExecutedBinaryPath == "/tmp/fixture-execution-receipt")
    }

    private func waitForInventory(_ hasStarted: () async -> Bool) async {
        for _ in 0 ..< 200 {
            if await hasStarted() {
                return
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    /// Outside the app container, where only a sandbox extension can open the folder.
    private static let sharedLibrary = URL(fileURLWithPath: "/private/tmp/LoomscreenUnscopedLibrary", isDirectory: true)

    private func makeService(resolvingTo url: URL, scoped: Bool, function: String = #function) throws -> SteamCMDDoctorService {
        let scratch = try TestScratch.defaultsSuite(prefix: "LiveWallpaperTests.DownloadReadiness", function: function)
        let resolver = SecurityScopedBookmarkResolver(
            resolveScoped: { _ in
                guard scoped else { throw CocoaError(.fileReadNoPermission) }
                return (url, false)
            },
            resolveUnscoped: { _ in (url, false) },
            refreshData: { _ in Data() }
        )
        return SteamCMDDoctorService(defaults: scratch.defaults, bookmarkResolver: resolver)
    }

    @Test("A library grant that only resolves unscoped is a broken grant, not a ready library")
    func unscopedFallbackBlocksDownloads() throws {
        let service = try makeService(resolvingTo: Self.sharedLibrary, scoped: false)
        configureAllGreen(service, bookmark: Data([0x01]))

        #expect(throws: SteamCMDDoctorError.self) { _ = try service.resolveWorkdirURL() }

        #expect(service.workdirResolutionFailed)
        #expect(!service.isLibraryReady)
        #expect(service.libraryStepState == .attention)
        #expect(service.downloadBlocker == .library)
        #expect(!service.isDownloadReady)
    }
}

@MainActor
private struct AdoptionLibraryFixture {
    let root: URL
    let steamRoot: URL
    let item: URL
    let outside: URL
    let bookmark: Data
    let otherBookmark: Data
    let suite: TestScratch.DefaultsSuite

    init() throws {
        let fm = FileManager.default
        root = fm.temporaryDirectory.appendingPathComponent("AdoptionInventory-\(UUID())")
        steamRoot = root.appendingPathComponent("Steam")
        item = steamRoot.appendingPathComponent("steamapps/workshop/content/431960/100")
        outside = root.appendingPathComponent("outside")
        let otherRoot = root.appendingPathComponent("OtherSteam")
        try fm.createDirectory(at: item, withIntermediateDirectories: true)
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        try fm.createDirectory(at: otherRoot, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: item.appendingPathComponent("project.json"))
        try Data("{}".utf8).write(to: outside.appendingPathComponent("project.json"))
        bookmark = try steamRoot.bookmarkData()
        otherBookmark = try otherRoot.bookmarkData()
        suite = try TestScratch.defaultsSuite(prefix: "LiveWallpaperTests.DownloadAdoption")
    }

    func discard() {
        suite.discard()
        try? FileManager.default.removeItem(at: root)
    }
}

@MainActor
private final class AdoptionCallbackLog {
    var paths: [String] = []
}

private actor AdoptionReplyGate {
    private(set) var hasStarted = false
    private var isReleased = false
    private var continuation: CheckedContinuation<SteamWorkshopDownloadResult, Never>?

    func wait() async -> SteamWorkshopDownloadResult {
        hasStarted = true
        if isReleased {
            return Self.reply
        }
        return await withCheckedContinuation { continuation = $0 }
    }

    func release() {
        isReleased = true
        continuation?.resume(returning: Self.reply)
        continuation = nil
    }

    private static var reply: SteamWorkshopDownloadResult {
        SteamWorkshopDownloadResult(
            outcome: .downloaded, itemPath: "/untrusted/reported-path", diagnosticTail: "",
            executedBinaryPath: "/tmp/fixture-execution-receipt"
        )
    }
}
#endif
