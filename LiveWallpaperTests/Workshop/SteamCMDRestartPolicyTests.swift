import Foundation
import Testing
@testable import LiveWallpaper

private struct FakeRun {
    let exitCode: Int32
    var timedOut = false
}

private final class ScriptedSteamCMD {
    private(set) var events: [String] = []
    private var script: [FakeRun]
    var revalidationFailure: String?

    init(_ script: [FakeRun]) { self.script = script }
    convenience init(exitCodes: [Int32]) {
        self.init(exitCodes.map { FakeRun(exitCode: $0) })
    }

    func run() -> SteamCMDSelfUpdateRestartPolicy.Outcome<FakeRun> {
        SteamCMDSelfUpdateRestartPolicy.run(
            deadline: SteamCMDRunDeadline(timeout: 60),
            execute: {
                events.append("execute")
                guard !script.isEmpty else { return FakeRun(exitCode: -99) }
                return script.removeFirst()
            },
            exitCode: { $0.exitCode },
            timedOut: { $0.timedOut },
            revalidate: {
                events.append("revalidate")
                return revalidationFailure
            }
        )
    }
}

@Suite("SteamCMD self-update restart")
struct SteamCMDSelfUpdateRestartTests {
    @Test("A fresh install's two exit-42 restart requests are absorbed")
    func freshInstallNeedsTwoRestarts() {
        let steamCMD = ScriptedSteamCMD(exitCodes: [42, 42, 0])
        guard case .completed(let final) = steamCMD.run() else {
            Issue.record("two restart requests must not be reported as failure")
            return
        }
        #expect(final.exitCode == 0)
        // The rewritten binary is re-gated before EACH relaunch, never after
        // the final run — that re-check belongs to the callers that need it.
        #expect(steamCMD.events == [
            "execute", "revalidate", "execute", "revalidate", "execute"
        ])
    }

    @Test("The restart loop is still bounded")
    func loopIsBounded() {
        let steamCMD = ScriptedSteamCMD(exitCodes: [42, 42, 42, 42, 0])
        guard case .completed(let final) = steamCMD.run() else {
            Issue.record("an exhausted loop reports the last run, not a gate failure")
            return
        }
        // The fifth run (which would have succeeded) must never happen: a
        // binary still asking after four is broken, not slow.
        #expect(final.exitCode == 42)
        #expect(steamCMD.events.filter { $0 == "execute" }.count == 4)
    }

    @Test("A failed trust gate stops the loop before any relaunch")
    func gateFailureStopsRelaunch() {
        let steamCMD = ScriptedSteamCMD(exitCodes: [42, 0])
        steamCMD.revalidationFailure = "signed by team EVIL"
        guard case .gateFailed(let reason) = steamCMD.run() else {
            Issue.record("an untrusted rewritten binary must not be relaunched")
            return
        }
        #expect(reason == "signed by team EVIL")
        #expect(steamCMD.events == ["execute", "revalidate"])
    }

    @Test("A restart consumes the first attempt's elapsed time before any new trust helper")
    func attemptExhaustsSharedBudget() {
        let start = DispatchTime(uptimeNanoseconds: 1_000_000_000)
        let deadline = SteamCMDRunDeadline(timeout: 1, start: start)
        var clock = start
        var executions = 0
        var validations = 0
        let outcome = SteamCMDSelfUpdateRestartPolicy.run(deadline: deadline, now: { clock }, execute: {
            executions += 1
            clock = deadline.time
            return FakeRun(exitCode: 42)
        }, exitCode: { $0.exitCode }, timedOut: { $0.timedOut }, revalidate: { validations += 1; return nil })
        guard case let .deadlineExceeded(last) = outcome else { Issue.record("must retain expiry diagnosis"); return }
        #expect(last?.exitCode == 42)
        #expect(executions == 1)
        #expect(validations == 0)
    }

    @Test("Cancellation during replacement verification cannot relaunch or become a trust failure")
    func cancellationDuringVerification() {
        let deadline = SteamCMDRunDeadline(timeout: 60)
        var cancelled = false
        var executions = 0
        let outcome = SteamCMDSelfUpdateRestartPolicy.run(deadline: deadline, isCancelled: { cancelled }, execute: {
            executions += 1
            return FakeRun(exitCode: 42)
        }, exitCode: { $0.exitCode }, timedOut: { $0.timedOut }, revalidate: {
            cancelled = true
            return "terminated verification"
        })
        guard case .cancelled = outcome else { Issue.record("must preserve cancellation"); return }
        #expect(executions == 1)
    }
}

@Suite("Workshop download completion across SteamCMD restarts")
struct SteamWorkshopDownloadCompletionTests {
    @Test("An exit-42 download receipt survives a relaunch that crashes before login")
    func receiptSurvivesStartupCrash() {
        var completion = SteamWorkshopDownloadCompletion(workshopID: "123")
        completion.record(output: "Success. Downloaded item 123 to /library/123", exitCode: 42,
                          timedOut: false, terminationSignal: nil)
        completion.record(output: "Steam Console Client\nLoading Steam API...OK", exitCode: 11,
                          timedOut: false, terminationSignal: 11)
        #expect(completion.completed)
    }

    @Test("A relaunch that fails the requested item invalidates the previous receipt")
    func laterItemFailureInvalidatesReceipt() {
        var completion = SteamWorkshopDownloadCompletion(workshopID: "123")
        completion.record(output: "Success. Downloaded item 123 to /library/123", exitCode: 42,
                          timedOut: false, terminationSignal: nil)
        completion.record(output: "ERROR! Download item 123 failed (Failure).", exitCode: 1,
                          timedOut: false, terminationSignal: nil)
        #expect(!completion.completed)
    }

    @Test("Committed-item validation rejects missing content, corrupt JSON and escaped payloads")
    func validatesCommittedContent() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let folder = SteamLibraryPaths.workshopContentRoot(steamRoot: root).appendingPathComponent("123")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let project = folder.appendingPathComponent("project.json")
        try Data(#"{"type":"scene","file":"scene.json"}"#.utf8).write(to: project)
        #expect(!SteamWorkshopDownloadCompletion.validCommittedItem(at: folder, steamRoot: root))
        try Data("payload".utf8).write(to: folder.appendingPathComponent("scene.pkg"))
        #expect(SteamWorkshopDownloadCompletion.validCommittedItem(at: folder, steamRoot: root))
        // An existing valid item is not evidence that this attempt completed.
        var stale = SteamWorkshopDownloadCompletion(workshopID: "123")
        stale.record(output: "Steam Console Client\nLoading Steam API...OK", exitCode: 11,
                     timedOut: false, terminationSignal: 11)
        #expect(!stale.completed)
        try Data("invalid JSON".utf8).write(to: project)
        #expect(!SteamWorkshopDownloadCompletion.validCommittedItem(at: folder, steamRoot: root))
        try Data(#"{"type":"scene","file":"../scene.pkg"}"#.utf8).write(to: project)
        #expect(!SteamWorkshopDownloadCompletion.validCommittedItem(at: folder, steamRoot: root))
        try Data(#"{"type":"scene","file":"scene.pkg"}"#.utf8).write(to: project)
        try FileManager.default.removeItem(at: folder.appendingPathComponent("scene.pkg"))
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("scene.pkg"), withDestinationURL: project)
        #expect(!SteamWorkshopDownloadCompletion.validCommittedItem(at: folder, steamRoot: root))
        try Data(#"{"dependency":"123456789","preset":{"speed":0.5}}"#.utf8).write(to: project)
        #expect(SteamWorkshopDownloadCompletion.validCommittedItem(at: folder, steamRoot: root))
        try Data(#"{"dependency":"123456789","preset":{},"file":"../unsafe"}"#.utf8).write(to: project)
        #expect(!SteamWorkshopDownloadCompletion.validCommittedItem(at: folder, steamRoot: root))
    }


    @Test("Explicit cancellation is recorded only for the matching active child and resets for its successor")
    func distinguishesCancellationFromCrash() {
        let registry = SteamCMDActiveProcessRegistry()
        registry.register(pid: 123, hasOwnGroup: false, operationID: "first", kill: { _, _ in 0 })
        #expect(!registry.terminateActive(operationID: "stale", kill: { _, _ in 0 }))
        #expect(!registry.cancellationRequested(for: 123))
        #expect(registry.terminateActive(operationID: "first", kill: { _, _ in 0 }))
        #expect(registry.cancellationRequested(for: 123))
        registry.clear(pid: 123)
        registry.register(pid: 124, hasOwnGroup: false, operationID: "next", kill: { _, _ in 0 })
        #expect(!registry.cancellationRequested(for: 124))
    }
}
