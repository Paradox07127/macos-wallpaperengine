#if !LITE_BUILD
import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import os
import Security
import Testing

/// `.serialized`: the test-only connection factory is process-wide state.
@Suite("SteamConnectorClient cancellation", .serialized)
struct SteamConnectorClientCancellationTests {
    @Test("login owns one cancellation identity through its interactive and verification children")
    func loginCancellationReachesBothChildren() throws {
        let source = try RepositoryRoot.source("SteamConnector/SteamConnector.swift")
        let entryStart = try #require(source.range(of: "    func signInSteamAccount("))
        let loginStart = try #require(source.range(of: "    static func runLoginSession("))
        let loginEnd = try #require(source.range(of: "    func removeManagedSteamCMD("))
        let entry = String(source[entryStart.lowerBound ..< loginStart.lowerBound])
        let login = String(source[loginStart.lowerBound ..< loginEnd.lowerBound])
        #expect(entry.contains("let operationID = UUID().uuidString"))
        #expect(entry.contains("liveness.own(operationID: operationID)"))
        #expect(entry.contains("liveness.disown(operationID: operationID)"))
        #expect(entry.contains("isCancelled: { !liveness.canContinue }"))
        #expect(login.contains("hasOwnGroup: false, operationID: operationID"))
        #expect(!login.contains("operationID: nil"))
        let verifyStart = try #require(login.range(of: "let cached = runCachedLoginProbe("))
        #expect(login[verifyStart.lowerBound...].contains("operationID: operationID, isCancelled: isCancelled"))
        #expect(login.contains("guard !isCancelled() else { break }"))
        let spawnStart = try #require(source.range(of: "    private static func spawn("))
        let spawnEnd = try #require(source.range(of: "    func probeEnvironment("))
        let spawn = String(source[spawnStart.lowerBound ..< spawnEnd.lowerBound])
        let register = try #require(spawn.range(of: "activeSteamCMD.register("))
        #expect(spawn[register.lowerBound...].prefix(220).contains("isCancelled: isCancelled"))
    }

    @Test("Engine queries and installs carry connection cancellation through child registration")
    func ownedOperationsCheckCancellationAtSpawn() throws {
        let source = try RepositoryRoot.source("SteamConnector/SteamConnector.swift")
        for (start, end, expectedCalls) in [
            ("    func latestWallpaperEngineBuildID(", "    func installWallpaperEngineAssets(", 1),
            ("    func installWallpaperEngineAssets(", "    private static func runCachedLoginProbe(", 2),
        ] {
            let lower = try #require(source.range(of: start))
            let upper = try #require(source.range(of: end, range: lower.upperBound ..< source.endIndex))
            let body = source[lower.lowerBound ..< upper.lowerBound]
            #expect(body.components(separatedBy: "isCancelled: { !liveness.canContinue }").count - 1 == expectedCalls)
            #expect(body.components(separatedBy: "operationID: operationID,").count - 1 >= expectedCalls)
        }
    }

    @Test("a cancelled subscription read or engine install reports cancelled, and a login that expired in the queue reports timed out")
    func cancellationAndQueueExpiryOutcomes() throws {
        let source = try RepositoryRoot.source("SteamConnector/SteamConnector.swift")
        func body(from start: String, to end: String) throws -> Substring {
            let lower = try #require(source.range(of: start))
            let upper = try #require(source.range(of: end, range: lower.upperBound ..< source.endIndex))
            return source[lower.lowerBound ..< upper.lowerBound]
        }
        let subscriptions = try body(from: "    static func readSubscriptions(", to: "    private static func discardSubscriptionProbe(")
        #expect(!subscriptions.contains("run.timedOut || run.cancellationRequested"))
        #expect(subscriptions.contains("if run.cancellationRequested {\n            return (.cancelled, out, [])"))
        let assets = try body(from: "    func installWallpaperEngineAssets(", to: "    private static func runCachedLoginProbe(")
        #expect(assets.contains("guard !run.cancellationRequested else { respond(.cancelled, tail: out, executed: steamCMDPath); return }"))
        let signIn = try body(from: "    func signInSteamAccount(", to: "    static func runLoginSession(")
        let queueGuard = try #require(signIn.range(of: "guard liveness.isLive(enqueuedAt: enqueuedAt) else {"))
        #expect(signIn[queueGuard.upperBound...].prefix(100).contains("send(.failed(liveness.canContinue ? .timedOutInQueue : .cancelled))"))
    }

    @Test("work the caller abandoned or cancelled reports cancelled at every queue, verification and publication boundary")
    func abandonedWorkReportsCancelled() throws {
        let source = try RepositoryRoot.source("SteamConnector/SteamConnector.swift")
        func body(from start: String, to end: String) throws -> Substring {
            let lower = try #require(source.range(of: start))
            let upper = try #require(source.range(of: end, range: lower.upperBound ..< source.endIndex))
            return source[lower.lowerBound ..< upper.lowerBound]
        }
        let download = try body(from: "    func downloadWorkshopItem(", to: "    private static let stagingPollQueue")
        let queueOutcome = "respond(liveness.canContinue && !job.isCancelled ? .timedOut : .cancelled)"
        #expect(download.components(separatedBy: queueOutcome).count - 1 == 2)
        #expect(!download.contains("respond(job.isCancelled ? .cancelled : .timedOut)"))
        let verify = try #require(download.range(of: "case .success = SteamCMDManagedInstaller.rejectIfQuarantined(binaryPath: binary.path) else {"))
        #expect(download[verify.upperBound...].prefix(160).contains("guard liveness.canContinue, !job.isCancelled else { throw CancellationError() }"))
        let publish = try #require(download.range(of: "try SteamLibraryWriter.publishWorkshopItem("))
        #expect(download[publish.upperBound...].contains("} catch is CancellationError {\n                respond(.cancelled,"))

        let assets = try body(from: "    func installWallpaperEngineAssets(", to: "    private static func runCachedLoginProbe(")
        #expect(assets.contains("guard liveness.isLive(enqueuedAt: enqueuedAt) else { respond(liveness.canContinue ? .timedOut : .cancelled); return }"))
        let prune = try #require(assets.range(of: "SteamLibraryWriter.pruneWallpaperEngineInstall("))
        let beforePrune = try #require(assets.range(of: "guard out.contains(\"Success! App"))
        #expect(assets[beforePrune.upperBound ..< prune.lowerBound].contains("guard liveness.canContinue else { respond(.cancelled, tail: out, executed: steamCMDPath); return }"))

        let probe = try body(from: "    func runSteamCMDProbe(", to: "    func diagnoseSteamCMD(")
        #expect(probe.contains("isCancelled: { !liveness.canContinue }"))
    }

    @Test("a published engine install stays installed when the build lookup cannot find SteamCMD")
    func publishedInstallSurvivesMissingBuildLookup() throws {
        let source = try RepositoryRoot.source("SteamConnector/SteamConnector.swift")
        let lower = try #require(source.range(of: "    func installWallpaperEngineAssets("))
        let upper = try #require(source.range(of: "    private static func runCachedLoginProbe(", range: lower.upperBound ..< source.endIndex))
        let assets = source[lower.lowerBound ..< upper.lowerBound]
        let publish = try #require(assets.range(of: "SteamLibraryWriter.publishContent("))
        #expect(!assets[publish.upperBound...].contains("respond(.steamCMDUnavailable"))
    }

    @Test("a login cancelled before SteamCMD starts reports cancelled, and an install that expired in the queue reports timed out")
    func loginSpawnCancellationAndInstallQueueExpiryOutcomes() throws {
        let source = try RepositoryRoot.source("SteamConnector/SteamConnector.swift")
        let loginStart = try #require(source.range(of: "    static func runLoginSession("))
        let login = source[loginStart.lowerBound...]
        let spawnGuard = try #require(login.range(of: "guard !isCancelled() else {\n            close(slave)\n"))
        #expect(login[spawnGuard.upperBound...].prefix(60).contains("return .failed(.cancelled)"))
        let installStart = try #require(source.range(of: "    func installManagedSteamCMD("))
        let install = source[installStart.lowerBound...]
        let queueGuard = try #require(install.range(of: "guard liveness.isLive(enqueuedAt: enqueuedAt) else {"))
        #expect(install[queueGuard.upperBound...].prefix(80).contains("send(.failed(\n                    .timedOut,"))
    }

    @Test("a login cancelled while SteamCMD or its verification runs reports cancelled, not timed out or failed")
    func loginRunningCancellationOutcome() throws {
        let source = try RepositoryRoot.source("SteamConnector/SteamConnector.swift")
        let loginStart = try #require(source.range(of: "    static func runLoginSession("))
        let loginEnd = try #require(source.range(of: "    func removeManagedSteamCMD("))
        let login = source[loginStart.lowerBound ..< loginEnd.lowerBound]
        let exit = try #require(login.range(of: "process.waitUntilExit()\n"))
        #expect(login[exit.upperBound...].prefix(160).contains("guard !isCancelled() else { return .failed(.cancelled) }"))
        let verify = try #require(login.range(of: "let cached = runCachedLoginProbe("))
        #expect(login[verify.upperBound...].contains("guard !isCancelled() else { return .failed(.cancelled) }\n        guard cached.outcome == .sessionValid"))
    }

    @Test("a SteamCMD child cancelled before it starts is reported as a cancelled run, not a failed one")
    func spawnCancellationBeforeLaunchIsMarked() throws {
        let source = try RepositoryRoot.source("SteamConnector/SteamConnector.swift")
        let spawnStart = try #require(source.range(of: "    private static func spawn("))
        let launch = try #require(source[spawnStart.upperBound...].range(of: "do { try process.run() }"))
        let preLaunch = source[spawnStart.upperBound ..< launch.lowerBound]
        #expect(preLaunch.components(separatedBy: "guard !isCancelled() else {").count == 3)
        #expect(!preLaunch.contains("guard !isCancelled() else { return SteamCMDRun(output: \"\", timedOut: false) }"))
    }

    @Test("the connector treats an invalidated client connection as an abandoned caller")
    func connectorWiresInvalidation() throws {
        let main = try RepositoryRoot.source("SteamConnector/main.swift")
        #expect(main.contains("newConnection.invalidationHandler"))
        // The connection is the only strong reference, and XPC releases the exported object on
        // invalidation without documenting whether that happens before or after the handler runs.
        #expect(
            !main.contains("[weak exportedObject]"),
            "a weakly captured exported object may already be nil when the handler fires, which silently disables the whole abandoned-caller path"
        )
    }

    /// Holds every reply block and never invokes it, so the client's wait can end only by cancellation (or the 7200 s timer).
    private final class SilentConnector: NSObject, SteamConnectorProtocol {
        let invoked = OSAllocatedUnfairLock(initialState: false)
        let requestCount = OSAllocatedUnfairLock(initialState: 0)
        let sawHostExit = OSAllocatedUnfairLock(initialState: false)
        private let held = OSAllocatedUnfairLock<[@Sendable (Data) -> Void]>(initialState: [])
        private let heldConnections = OSAllocatedUnfairLock<[NSXPCConnection]>(uncheckedState: [])
        /// How many of the next requests drop the client's connection from the listener side as soon as they arrive.
        private let droppedRequests: OSAllocatedUnfairLock<Int>
        private let crashReportsReply: Data?

        init(droppedRequests: Int = 0, crashReportsReply: Data? = Data("[]".utf8)) {
            self.droppedRequests = OSAllocatedUnfairLock(initialState: droppedRequests)
            self.crashReportsReply = crashReportsReply
        }

        var hasReply: Bool {
            held.withLock { !$0.isEmpty }
        }

        func reply(_ data: Data) {
            held.withLock { $0.last }?(data)
        }

        func dropHeldConnections() {
            for connection in heldConnections.withLockUnchecked({ $0 }) {
                connection.invalidate()
            }
        }

        private func hold(_ reply: @escaping @Sendable (Data) -> Void) {
            invoked.withLock { $0 = true }
            requestCount.withLock { $0 += 1 }
            held.withLock { $0.append(reply) }
            if let connection = NSXPCConnection.current() {
                heldConnections.withLockUnchecked { $0.append(connection) }
            }
            let drops = droppedRequests.withLock { remaining in
                defer { remaining = max(0, remaining - 1) }
                return remaining > 0
            }
            if drops {
                NSXPCConnection.current()?.invalidate()
            }
        }

        /// Not counted and never uses up a planned drop: the client asks for this on its own ~10 s after an interrupt, possibly during a later test.
        func recentCrashReports(with reply: @escaping @Sendable (Data) -> Void) {
            if droppedRequests.withLock({ $0 > 0 }) {
                NSXPCConnection.current()?.invalidate()
            } else if let crashReportsReply {
                reply(crashReportsReply)
            } else {
                held.withLock { $0.append(reply) }
            }
        }

        func probeEnvironment(with reply: @escaping @Sendable (Data) -> Void) {
            hold(reply)
        }

        func discoverAccounts(with reply: @escaping @Sendable (Data) -> Void) {
            hold(reply)
        }

        func probeCachedLogin(accountName _: String, with reply: @escaping @Sendable (Data) -> Void) {
            hold(reply)
        }

        func installWallpaperEngineAssets(accountName _: String, libraryPath _: String, operationID _: String, with reply: @escaping @Sendable (Data) -> Void) {
            hold(reply)
        }

        func latestWallpaperEngineBuildID(operationID _: String, with reply: @escaping @Sendable (Data) -> Void) {
            hold(reply)
        }

        func deleteWorkshopItem(workshopID _: String, libraryPath _: String, with reply: @escaping @Sendable (Data) -> Void) {
            hold(reply)
        }

        func downloadWorkshopItem(workshopID _: String, accountName _: String, libraryPath _: String, operationID _: String, with reply: @escaping @Sendable (Data) -> Void) {
            hold(reply)
        }

        func listSubscribedWorkshopItems(accountName _: String, with reply: @escaping @Sendable (Data) -> Void) {
            hold(reply)
        }

        func inspectSteamCMDBinary(path _: String, with reply: @escaping @Sendable (Data) -> Void) {
            hold(reply)
        }

        func bindManualSteamCMDBinary(path _: String, with reply: @escaping @Sendable (Data) -> Void) {
            hold(reply)
        }

        func clearManualSteamCMDBinary(with reply: @escaping @Sendable (Data) -> Void) {
            hold(reply)
        }

        func runSteamCMDProbe(_: Data, with reply: @escaping @Sendable (Data) -> Void) {
            hold(reply)
        }

        func diagnoseSteamCMD(_: Data, with reply: @escaping @Sendable (Data) -> Void) {
            hold(reply)
        }

        func locateSteamCMDBinary(with reply: @escaping @Sendable (Data) -> Void) {
            hold(reply)
        }

        func installManagedSteamCMD(with reply: @escaping @Sendable (Data) -> Void) {
            hold(reply)
        }

        func removeManagedSteamCMD(with reply: @escaping @Sendable (Data) -> Void) {
            hold(reply)
        }

        func removeAccountSession(accountName _: String, with reply: @escaping @Sendable (Data) -> Void) {
            hold(reply)
        }

        func signInSteamAccount(_: Data, with reply: @escaping @Sendable (Data) -> Void) {
            hold(reply)
        }

        func cancelActiveSteamCMD(operationID _: String, with reply: @escaping @Sendable (Data) -> Void) {
            hold(reply)
        }

        func terminateActiveSteamCMDForHostExit(with reply: @escaping @Sendable (Data) -> Void) {
            sawHostExit.withLock { $0 = true }
            hold(reply)
        }
    }

    private final class Delegate: NSObject, NSXPCListenerDelegate {
        let connector: SilentConnector

        init(droppedRequests: Int = 0, crashReportsReply: Data? = Data("[]".utf8)) {
            connector = SilentConnector(droppedRequests: droppedRequests, crashReportsReply: crashReportsReply)
        }

        func listener(_: NSXPCListener, shouldAcceptNewConnection newConnection: NSXPCConnection) -> Bool {
            newConnection.exportedInterface = NSXPCInterface(with: (any SteamConnectorProtocol).self)
            newConnection.exportedObject = connector
            newConnection.resume()
            return true
        }
    }

    @Test("cancelling the task ends the wait at once, not at the 7200 s timer", .timeLimit(.minutes(1)))
    @MainActor
    func cancelResumesPromptly() async throws {
        let listener = NSXPCListener.anonymous()
        let delegate = Delegate()
        listener.delegate = delegate
        listener.resume()
        let endpoint = listener.endpoint
        SteamConnectorClient.connectionFactoryForTesting = { NSXPCConnection(listenerEndpoint: endpoint) }
        defer {
            SteamConnectorClient.connectionFactoryForTesting = nil
            listener.invalidate()
        }

        // Polled, never awaited: a call() that ignores cancellation must fail this test, not hang it.
        let finished = OSAllocatedUnfairLock(initialState: false)
        let call = Task {
            _ = await SteamConnectorClient.discoverAccounts()
            finished.withLock { $0 = true }
        }
        // The request must have reached the stub: a transport failure would end the wait on its own and prove nothing.
        for _ in 0 ..< 50 where !delegate.connector.invoked.withLock({ $0 }) {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(delegate.connector.invoked.withLock { $0 })
        #expect(!finished.withLock { $0 })

        call.cancel()
        for _ in 0 ..< 150 where !finished.withLock({ $0 }) {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(finished.withLock { $0 }, "call() ignored Task.cancel and is waiting for a reply that will never come")
        #expect(
            SteamConnectorClient.recentFailures.last { $0.call == "discoverAccounts()" }?.kind == .cancelled,
            "a cancelled wait was recorded as a connector fault, so the next message blames the connector for the user leaving"
        )
    }

    private final class Sentinel: Sendable {}

    @Test("a finished call releases its progress handler instead of holding it until the timeout", .timeLimit(.minutes(1)))
    @MainActor
    func finishedCallReleasesProgressHandler() async throws {
        let delegate = Delegate()
        let listener = listen(delegate)
        defer { SteamConnectorClient.connectionFactoryForTesting = nil; listener.invalidate() }

        weak var weakSentinel: Sentinel?
        let call: Task<Void, Never>
        do {
            let sentinel = Sentinel()
            weakSentinel = sentinel
            call = Task {
                _ = await SteamConnectorClient.downloadWorkshopItem(workshopID: "1", accountName: "someone", libraryPath: "/tmp") { _ in
                    _ = sentinel
                }
            }
        }
        try await waitForRequests(1, on: delegate)
        delegate.connector.reply(Data("{}".utf8))
        await call.value
        for _ in 0 ..< 50 where weakSentinel != nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(weakSentinel == nil, "the timeout block kept the finished call's progress handler alive")
    }

    @Test("quitting signals the connector even when the call in flight has no progress channel", .timeLimit(.minutes(1)))
    @MainActor
    func hostExitReachesAChildStartedWithoutProgress() async throws {
        let listener = NSXPCListener.anonymous()
        let delegate = Delegate()
        listener.delegate = delegate
        listener.resume()
        let endpoint = listener.endpoint
        SteamConnectorClient.connectionFactoryForTesting = { NSXPCConnection(listenerEndpoint: endpoint) }
        defer {
            SteamConnectorClient.connectionFactoryForTesting = nil
            listener.invalidate()
        }

        // `probeCachedLogin` spawns SteamCMD but streams no progress, so it is exactly the shape
        // the in-flight gate has to notice.
        let probe = Task { _ = await SteamConnectorClient.probeCachedLogin(accountName: "someone") }
        defer { probe.cancel() }
        for _ in 0 ..< 50 where !delegate.connector.invoked.withLock({ $0 }) {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(delegate.connector.invoked.withLock { $0 })

        await SteamConnectorClient.terminateActiveSteamCMDForHostExit()
        #expect(
            delegate.connector.sawHostExit.withLock { $0 },
            "quitting never asked the connector to signal its child, so a SteamCMD run with no progress channel outlives the app"
        )
    }

    @Test("quitting still reaches the connector after the only in-flight call was cancelled", .timeLimit(.minutes(1)))
    @MainActor
    func hostExitReachesTheConnectorAfterACancelledCall() async throws {
        let listener = NSXPCListener.anonymous()
        let delegate = Delegate()
        listener.delegate = delegate
        listener.resume()
        let endpoint = listener.endpoint
        SteamConnectorClient.connectionFactoryForTesting = { NSXPCConnection(listenerEndpoint: endpoint) }
        defer {
            SteamConnectorClient.connectionFactoryForTesting = nil
            listener.invalidate()
        }

        // Termination cancels startup tasks first; the child the probe started is still running.
        let probe = Task { _ = await SteamConnectorClient.probeCachedLogin(accountName: "someone") }
        for _ in 0 ..< 50 where !delegate.connector.invoked.withLock({ $0 }) {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(delegate.connector.invoked.withLock { $0 })
        probe.cancel()
        _ = await probe.value

        await SteamConnectorClient.terminateActiveSteamCMDForHostExit()
        #expect(
            delegate.connector.sawHostExit.withLock { $0 },
            "a cancelled wait took the in-flight count back to zero, so quitting skipped the only RPC that can signal the child"
        )
    }

    @MainActor
    private func progressFixture() -> (NSXPCListener, Delegate, NSXPCConnection) {
        let listener = NSXPCListener.anonymous()
        let delegate = Delegate()
        listener.delegate = delegate
        listener.resume()
        // The endpoint and connection remain alive until the isolated test completes.
        nonisolated(unsafe) let connection = NSXPCConnection(listenerEndpoint: listener.endpoint)
        SteamConnectorClient.connectionFactoryForTesting = { connection }
        return (listener, delegate, connection)
    }

    @MainActor
    private func receiver(from connection: NSXPCConnection, delegate: Delegate) async throws -> any SteamConnectorProgressProtocol {
        for _ in 0 ..< 50 where !delegate.connector.hasReply {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(delegate.connector.hasReply)
        return try #require(connection.exportedObject as? any SteamConnectorProgressProtocol)
    }

    private func progressPayload(_ bytes: UInt64) throws -> Data {
        try JSONEncoder().encode(SteamOperationProgress(
            phase: .downloading, fraction: Double(bytes) / 10000,
            downloadedBytes: bytes, totalBytes: 10000
        ))
    }

    enum CallEnd: CaseIterable {
        case reply, cancellation, transportError
    }

    @Test("progress arriving after the call ends is not delivered", .timeLimit(.minutes(1)), arguments: CallEnd.allCases)
    @MainActor
    func lateProgressIsDropped(end: CallEnd) async throws {
        let (listener, delegate, connection) = progressFixture()
        defer { SteamConnectorClient.connectionFactoryForTesting = nil; listener.invalidate() }
        let published = OSAllocatedUnfairLock<[UInt64?]>(initialState: [])
        let call = Task {
            await SteamConnectorClient.downloadWorkshopItem(workshopID: "1", accountName: "someone", libraryPath: "/tmp") { update in
                published.withLock { $0.append(update.downloadedBytes) }
            }
        }
        defer { call.cancel() }
        let receiver = try await receiver(from: connection, delegate: delegate)
        try receiver.connectorDidReportProgress(progressPayload(99))
        switch end {
        case .reply: delegate.connector.reply(Data("{}".utf8))
        case .cancellation: call.cancel()
        case .transportError: connection.invalidate()
        }
        _ = await call.value
        try receiver.connectorDidReportProgress(progressPayload(100))
        #expect(published.withLock { $0 } == [99])
    }

    @Test("leaving the page mid-check leaves the identity probe unrun instead of blaming the connector", .timeLimit(.minutes(1)))
    @MainActor
    func cancelledIdentityProbeStaysNotRun() async throws {
        let listener = NSXPCListener.anonymous()
        let delegate = Delegate()
        listener.delegate = delegate
        listener.resume()
        let endpoint = listener.endpoint
        SteamConnectorClient.connectionFactoryForTesting = { NSXPCConnection(listenerEndpoint: endpoint) }
        let scratch = try TestScratch.defaultsSuite(prefix: "connector-cancelled-probe")
        defer {
            SteamConnectorClient.connectionFactoryForTesting = nil
            listener.invalidate()
            scratch.defaults.removePersistentDomain(forName: scratch.name)
        }
        let doctor = SteamCMDDoctorService(defaults: scratch.defaults)
        doctor.binaryPath = "/bin/ls"

        let probe = Task { await doctor.runProbe(.binaryIdentity) }
        for _ in 0 ..< 50 where !delegate.connector.invoked.withLock({ $0 }) {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(delegate.connector.invoked.withLock { $0 })
        probe.cancel()
        for _ in 0 ..< 150 where doctor.probes[.binaryIdentity]?.status == .running {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(
            doctor.probes[.binaryIdentity]?.status == .notRun,
            "a cancelled check was stored as a connector failure, and autoConfigureIfNeeded never re-runs a probe that is not .notRun"
        )
    }

    @Test("a connection dropped mid-request records why, and the export carries it", .timeLimit(.minutes(1)))
    @MainActor
    func droppedConnectionIsRecordedAndExported() async throws {
        let listener = NSXPCListener.anonymous()
        let delegate = Delegate(droppedRequests: .max)
        listener.delegate = delegate
        listener.resume()
        let endpoint = listener.endpoint
        SteamConnectorClient.connectionFactoryForTesting = { NSXPCConnection(listenerEndpoint: endpoint) }
        let scratch = try TestScratch.defaultsSuite(prefix: "connector-dropped")
        defer {
            SteamConnectorClient.connectionFactoryForTesting = nil
            listener.invalidate()
            scratch.defaults.removePersistentDomain(forName: scratch.name)
        }

        let accounts = try? await SteamConnectorClient.discoverAccounts().get()
        #expect(accounts == nil)
        #expect(delegate.connector.invoked.withLock { $0 })
        let failure = try #require(SteamConnectorClient.recentFailures.last { $0.call == "discoverAccounts()" })
        // The listener dropping the peer is what a crashed service looks like from the client side.
        #expect(failure.errorDomain == NSCocoaErrorDomain)
        #expect(failure.errorCode == NSXPCConnectionInterrupted)
        #expect(failure.kind == .interrupted)
        #expect(failure.userFacingReason.contains("4097"))

        let doctor = SteamCMDDoctorService(defaults: scratch.defaults)
        let json = try #require(await doctor.diagnosticsJSON())
        let report = try #require(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let exported = try #require(report["connectorFailures"] as? [[String: Any]])
        #expect(exported.contains {
            $0["call"] as? String == "discoverAccounts()" && $0["kind"] as? String == "interrupted"
                && $0["errorCode"] as? Int == NSXPCConnectionInterrupted
        })
        let crashes = try #require(report["connectorCrashReports"] as? [String: Any])
        #expect(crashes["status"] as? String == "unavailable")
    }

    /// `NSXPCListener.delegate` is weak: the caller keeps `delegate` alive for as long as the listener is used.
    @MainActor
    private func listen(_ delegate: Delegate) -> NSXPCListener {
        let listener = NSXPCListener.anonymous()
        listener.delegate = delegate
        listener.resume()
        let endpoint = listener.endpoint
        SteamConnectorClient.connectionFactoryForTesting = { NSXPCConnection(listenerEndpoint: endpoint) }
        return listener
    }

    @Test("a reply the app cannot read is reported as unreadable, not as an earlier call's failure", .timeLimit(.minutes(1)))
    @MainActor
    func undecodableReplyKeepsItsOwnReason() async throws {
        let scratch = try TestScratch.defaultsSuite(prefix: "connector-undecodable")
        defer {
            SteamConnectorClient.connectionFactoryForTesting = nil
            scratch.defaults.removePersistentDomain(forName: scratch.name)
        }
        let dropping = Delegate(droppedRequests: .max)
        let droppingListener = listen(dropping)
        defer { droppingListener.invalidate() }
        let accounts = try? await SteamConnectorClient.discoverAccounts().get()
        #expect(accounts == nil)
        try #require(SteamConnectorClient.recentFailures.last?.kind == .interrupted)

        let garbled = Delegate()
        let garbledListener = listen(garbled)
        defer { garbledListener.invalidate() }
        let doctor = SteamCMDDoctorService(defaults: scratch.defaults)
        doctor.binaryPath = "/bin/ls"
        let probe = Task { await doctor.runProbe(.codeSignature) }
        for _ in 0 ..< 50 where !garbled.connector.hasReply {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(garbled.connector.hasReply)
        garbled.connector.reply(Data("not json".utf8))
        await probe.value

        guard case let .yellow(message, _) = doctor.probes[.codeSignature]?.status else {
            Issue.record("an unreadable inspection reply must leave the signature unverified"); return
        }
        #expect(!message.contains("4097"), "the probe blamed the earlier dropped connection for a reply it could not read")
        #expect(message == SteamConnectorFailure.fixture(.undecodable).userFacingReason)

        let direct = Delegate()
        let directListener = listen(direct)
        defer { directListener.invalidate() }
        let inspection = Task { await SteamConnectorClient.inspectSteamCMDBinary(path: "/bin/ls") }
        for _ in 0 ..< 50 where !direct.connector.hasReply {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(direct.connector.hasReply)
        direct.connector.reply(Data("not json".utf8))
        guard case let .failure(failure) = await inspection.value else {
            Issue.record("a reply that does not decode was returned as an inspection"); return
        }
        #expect(failure.kind == .undecodable)
        #expect(SteamConnectorClient.recentFailures.last { $0.call == "inspectSteamCMDBinary(path:)" } == failure)
    }

    @Test("a usable copy the bind then refuses as busy says busy, not that the connector is silent", .timeLimit(.minutes(1)))
    @MainActor
    func refusedAutoDetectBindShowsTheRefusal() async throws {
        let scratch = try TestScratch.defaultsSuite(prefix: "connector-busy-bind")
        let connected = Delegate()
        let listener = listen(connected)
        defer {
            SteamConnectorClient.connectionFactoryForTesting = nil
            listener.invalidate()
            scratch.defaults.removePersistentDomain(forName: scratch.name)
        }
        let usable = SteamCMDDiagnosis(
            source: .homebrew, canonicalPath: "/opt/homebrew/bin/steamcmd", resolutionFailure: nil, sha256: "digest",
            signature: SteamCMDSignatureVerdict(isValid: true, teamIdentifier: "MXGJJ98X76", isHardenedRuntime: true),
            isQuarantined: false,
            launch: SteamCMDLaunchProbe(outcome: .succeeded, arguments: SteamCMDDiagnosisProbe.arguments, exitCode: 0, timeout: 180, outputTail: ""),
            unavailableReason: nil
        )
        try #require(usable.isUsable && usable.remedy == nil)
        let doctor = SteamCMDDoctorService(defaults: scratch.defaults, diagnoseBinary: { .success(usable) })
        let controller = WorkshopSetupController(doctor: doctor, defaults: scratch.defaults)

        let detect = controller.autoDetectBinary()
        for _ in 0 ..< 50 where !connected.connector.hasReply {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(connected.connector.hasReply)
        try connected.connector.reply(JSONEncoder().encode(SteamCMDBinaryInspection.unavailable("busy")))
        await detect.value

        #expect(!doctor.hasBoundBinary)
        #expect(doctor.lastAutoDetectBindError == .connectorBusy)
        #expect(controller.setupError == SteamCMDDoctorError.connectorBusy.localizedDescription)
    }

    private static let valveInspection = SteamCMDBinaryInspection(
        exists: true, sha256: "digest", signatureValid: true, teamIdentifier: "MXGJJ98X76",
        isHardenedRuntime: true, isQuarantined: false, unavailableReason: nil
    )

    @MainActor
    private func waitForRequests(_ count: Int, on delegate: Delegate) async throws {
        for _ in 0 ..< 50 where delegate.connector.requestCount.withLock({ $0 }) < count {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(delegate.connector.requestCount.withLock { $0 } == count)
    }

    @Test("the user's own detection reports its outcome even when a passive detection runs meanwhile", .timeLimit(.minutes(1)))
    @MainActor
    func userDetectionKeepsItsOwnDiagnosis() async throws {
        let scratch = try TestScratch.defaultsSuite(prefix: "connector-parallel-detect")
        let connected = Delegate()
        let listener = listen(connected)
        defer {
            SteamConnectorClient.connectionFactoryForTesting = nil
            listener.invalidate()
            scratch.defaults.removePersistentDomain(forName: scratch.name)
        }
        let usable = SteamCMDDiagnosis(
            source: .homebrew, canonicalPath: "/opt/homebrew/bin/steamcmd", resolutionFailure: nil, sha256: "digest",
            signature: SteamCMDSignatureVerdict(isValid: true, teamIdentifier: "MXGJJ98X76", isHardenedRuntime: true),
            isQuarantined: false,
            launch: SteamCMDLaunchProbe(outcome: .succeeded, arguments: SteamCMDDiagnosisProbe.arguments, exitCode: 0, timeout: 180, outputTail: ""),
            unavailableReason: nil
        )
        let diagnoses = OSAllocatedUnfairLock(initialState: [usable, SteamCMDDiagnosis.unavailable("a passive check ran meanwhile")])
        let doctor = SteamCMDDoctorService(defaults: scratch.defaults, diagnoseBinary: {
            .success(diagnoses.withLock { $0.removeFirst() })
        })
        let controller = WorkshopSetupController(doctor: doctor, defaults: scratch.defaults)

        let detect = controller.autoDetectBinary()
        try await waitForRequests(1, on: connected)
        await doctor.autoDetectBinary()
        try connected.connector.reply(JSONEncoder().encode(SteamCMDBinaryInspection.unavailable("busy")))
        await detect.value

        #expect(
            controller.setupError == SteamCMDDoctorError.connectorBusy.localizedDescription,
            "the passive detection replaced the shared diagnosis, so the user's own search showed another run's outcome"
        )
    }

    @Test("a located copy the bind refuses records why it was refused", .timeLimit(.minutes(1)))
    @MainActor
    func refusedLocatedBindRecordsTheRefusal() async throws {
        let scratch = try TestScratch.defaultsSuite(prefix: "connector-located-bind")
        let connected = Delegate()
        let listener = listen(connected)
        defer {
            SteamConnectorClient.connectionFactoryForTesting = nil
            listener.invalidate()
            scratch.defaults.removePersistentDomain(forName: scratch.name)
        }
        let doctor = SteamCMDDoctorService(defaults: scratch.defaults, diagnoseBinary: { .failure(.fixture(.interrupted)) })

        let detect = Task { await doctor.autoDetectBinary() }
        try await waitForRequests(1, on: connected)
        try connected.connector.reply(JSONEncoder().encode(
            SteamCMDBinaryLocation(canonicalPath: "/opt/homebrew/bin/steamcmd", failureReason: nil)
        ))
        try await waitForRequests(2, on: connected)
        try connected.connector.reply(JSONEncoder().encode(SteamCMDBinaryInspection.unavailable("busy")))
        _ = await detect.value

        #expect(!doctor.hasBoundBinary)
        #expect(doctor.lastAutoDetectBindError == .connectorBusy, "the located copy's refused bind left no reason behind")
    }

    @Test("a check cancelled mid-request is asked again on the next page visit", .timeLimit(.minutes(1)))
    @MainActor
    func cancelledCheckIsRerunOnNextVisit() async throws {
        let scratch = try TestScratch.defaultsSuite(prefix: "connector-cancelled-rerun")
        let connected = Delegate()
        let listener = listen(connected)
        defer {
            SteamConnectorClient.connectionFactoryForTesting = nil
            listener.invalidate()
            scratch.defaults.removePersistentDomain(forName: scratch.name)
        }
        let doctor = SteamCMDDoctorService(defaults: scratch.defaults)
        doctor.binaryPath = "/bin/ls"
        doctor.setProbe(.binaryIdentity, status: .green(detail: nil))

        let probe = Task { await doctor.runProbe(.codeSignature) }
        try await waitForRequests(1, on: connected)
        probe.cancel()
        await probe.value
        try #require(doctor.probes[.codeSignature]?.status == .notRun)

        let visit = Task { await doctor.autoConfigureIfNeeded() }
        defer { visit.cancel() }
        for _ in 0 ..< 50 where connected.connector.requestCount.withLock({ $0 }) < 2 {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(
            connected.connector.requestCount.withLock { $0 } == 2,
            "the cancelled check stayed unrun until the user pressed Run All Checks"
        )
    }

    @Test("a busy connector leaves the check queued for the next page visit", .timeLimit(.minutes(1)), arguments: SteamCMDDoctorService.binaryProbeKinds)
    @MainActor
    func busyConnectorCheckIsRerun(kind: DoctorProbeKind) async throws {
        let scratch = try TestScratch.defaultsSuite(prefix: "connector-busy-rerun")
        let connected = Delegate()
        let listener = listen(connected)
        defer {
            SteamConnectorClient.connectionFactoryForTesting = nil
            listener.invalidate()
            scratch.defaults.removePersistentDomain(forName: scratch.name)
        }
        let doctor = SteamCMDDoctorService(defaults: scratch.defaults)
        doctor.binaryPath = "/bin/ls"

        let probe = Task { await doctor.runProbe(kind) }
        try await waitForRequests(1, on: connected)
        try connected.connector.reply(JSONEncoder().encode(SteamCMDBinaryInspection.unavailable("busy")))
        await probe.value

        guard case .yellow? = doctor.probes[kind]?.status else {
            Issue.record("a busy connector must leave the check unverified"); return
        }
        #expect(doctor.connectorFailedProbes.contains(kind), "a busy connector's yellow is never asked again on its own")
    }

    @Test("a SteamCMD run the connector could not answer keeps the connector's reason", .timeLimit(.minutes(1)), arguments: [DoctorProbeKind.binaryIdentity, .gatekeeperQuarantine])
    @MainActor
    func connectorFailureDuringLaunchKeepsItsReason(kind: DoctorProbeKind) async throws {
        let scratch = try TestScratch.defaultsSuite(prefix: "connector-launch-failure")
        let connected = Delegate()
        let listener = listen(connected)
        defer {
            SteamConnectorClient.connectionFactoryForTesting = nil
            listener.invalidate()
            scratch.defaults.removePersistentDomain(forName: scratch.name)
        }
        let doctor = SteamCMDDoctorService(defaults: scratch.defaults)
        doctor.binaryPath = "/bin/ls"

        let probe = Task { await doctor.runProbe(kind) }
        try await waitForRequests(1, on: connected)
        try connected.connector.reply(JSONEncoder().encode(Self.valveInspection))
        try await waitForRequests(2, on: connected)
        connected.connector.reply(Data("not json".utf8))
        await probe.value

        guard case let .yellow(message, _)? = doctor.probes[kind]?.status else {
            Issue.record("the connector's failure was shown as SteamCMD's own red"); return
        }
        #expect(message == SteamConnectorFailure.fixture(.undecodable).userFacingReason)
        #expect(doctor.connectorFailedProbes.contains(kind))
    }

    @Test("crash reports that exist but could not be read are exported with the connector's reason", .timeLimit(.minutes(1)))
    @MainActor
    func unreadableCrashReportsAreExportedWithReason() async throws {
        let scratch = try TestScratch.defaultsSuite(prefix: "connector-unreadable-crashes")
        let reason = "2 crash reports could not be read"
        let delegate = try Delegate(crashReportsReply: JSONEncoder().encode(reason))
        let listener = listen(delegate)
        defer {
            SteamConnectorClient.connectionFactoryForTesting = nil
            listener.invalidate()
            scratch.defaults.removePersistentDomain(forName: scratch.name)
        }
        let doctor = SteamCMDDoctorService(defaults: scratch.defaults)

        let json = try #require(await doctor.diagnosticsJSON())
        let report = try #require(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let crashes = try #require(report["connectorCrashReports"] as? [String: Any])
        #expect(crashes["status"] as? String == "unavailable")
        #expect(crashes["reason"] as? String == reason, "the export cannot tell unreadable reports from an unreadable folder")
    }

    @Test("the crash-report export names that request's own failure, not a later call's", .timeLimit(.minutes(1)))
    @MainActor
    func crashReportExportKeepsItsOwnFailure() async throws {
        let scratch = try TestScratch.defaultsSuite(prefix: "connector-crash-failure")
        let delegate = Delegate(crashReportsReply: nil)
        let listener = listen(delegate)
        defer {
            SteamConnectorClient.connectionFactoryForTesting = nil
            listener.invalidate()
            scratch.defaults.removePersistentDomain(forName: scratch.name)
        }
        let doctor = SteamCMDDoctorService(defaults: scratch.defaults)

        let export = Task { await doctor.diagnosticsJSON() }
        for _ in 0 ..< 50 where !delegate.connector.hasReply {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(delegate.connector.hasReply)
        let other = Task { await SteamConnectorClient.listSubscribedWorkshopItems(accountName: "tester") }
        try await waitForRequests(1, on: delegate)
        export.cancel()
        delegate.connector.dropHeldConnections()
        let otherCall = "listSubscribedWorkshopItems(accountName:)"
        let deadline = ContinuousClock.now + .seconds(10)
        while SteamConnectorClient.recentFailures.last?.call != otherCall, ContinuousClock.now < deadline {
            usleep(1000)
        }
        #expect(SteamConnectorClient.recentFailures.last?.call == otherCall, "the other call's failure never landed between the export's cancellation and its report")
        let json = try #require(await export.value)
        _ = await other.value

        let report = try #require(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let crashes = try #require(report["connectorCrashReports"] as? [String: Any])
        #expect(crashes["failure"] as? String == "cancelled", "the export blamed whichever connector call failed last")
    }

    @Test("a crash report without a timestamp is still logged once", .timeLimit(.minutes(1)))
    @MainActor
    func crashWithoutTimestampIsLogged() async throws {
        let crash = SteamConnectorCrashSummary(
            timestamp: nil, appVersion: UUID().uuidString, exceptionType: "EXC_CRASH", signal: "SIGABRT",
            termination: nil, asi: [], crashedThreadFrames: []
        )
        let delegate = try Delegate(crashReportsReply: JSONEncoder().encode([crash]))
        let listener = listen(delegate)
        defer {
            SteamConnectorClient.connectionFactoryForTesting = nil
            listener.invalidate()
        }

        await SteamConnectorClient.logNewestCrashSummary()
        #expect(SteamConnectorClient.lastLoggedCrash == crash, "a crash without a timestamp matched the empty initial record and was never logged")
    }

    @Test("a read-only call the connector quit on is asked once more and returns the second reply", .timeLimit(.minutes(1)))
    @MainActor
    func interruptedReadOnlyCallRetriesOnce() async throws {
        let delegate = Delegate(droppedRequests: 1)
        let listener = listen(delegate)
        defer { SteamConnectorClient.connectionFactoryForTesting = nil; listener.invalidate() }
        let start = Date()

        let inspection = Task { await SteamConnectorClient.inspectSteamCMDBinary(path: "/bin/ls") }
        for _ in 0 ..< 150 where delegate.connector.requestCount.withLock({ $0 }) < 2 {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(delegate.connector.requestCount.withLock { $0 } == 2, "the call gave up after the connector quit instead of asking the relaunched one")
        try delegate.connector.reply(JSONEncoder().encode(SteamCMDBinaryInspection.unavailable("busy")))
        guard case .success = await inspection.value else {
            Issue.record("the retried call's reply was not returned"); return
        }
        #expect(delegate.connector.requestCount.withLock { $0 } == 2)
        let recorded = SteamConnectorClient.recentFailures.filter { $0.date >= start && $0.call == "inspectSteamCMDBinary(path:)" }
        #expect(recorded.map(\.kind) == [.interrupted], "the first attempt's failure was lost from the diagnostics record")
    }

    @Test("a call that starts SteamCMD is not asked again after the connector quits", .timeLimit(.minutes(1)))
    @MainActor
    func interruptedSteamCMDCallDoesNotRetry() async throws {
        let delegate = Delegate(droppedRequests: 1)
        let listener = listen(delegate)
        defer { SteamConnectorClient.connectionFactoryForTesting = nil; listener.invalidate() }

        // Polled, never awaited: a wrong retry waits on a held reply until the 7200 s timer.
        let outcome = OSAllocatedUnfairLock<Result<SteamEngineBuildLookup, SteamConnectorFailure>?>(initialState: nil)
        let lookup = Task {
            let result = await SteamConnectorClient.latestWallpaperEngineBuildID(operationID: "lookup")
            outcome.withLock { $0 = result }
        }
        defer { lookup.cancel() }
        for _ in 0 ..< 150 where outcome.withLock({ $0 }) == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        guard case let .failure(failure)? = outcome.withLock({ $0 }) else {
            Issue.record("the lookup did not end with the connector's failure"); return
        }
        #expect(failure.kind == .interrupted)
        #expect(delegate.connector.requestCount.withLock { $0 } == 1, "a second SteamCMD run was started beside the one the crashed connector left behind")
    }

    @Test("a read-only call interrupted twice returns the second failure without a third attempt", .timeLimit(.minutes(1)))
    @MainActor
    func twiceInterruptedCallStopsAfterOneRetry() async throws {
        let delegate = Delegate(droppedRequests: 2)
        let listener = listen(delegate)
        defer { SteamConnectorClient.connectionFactoryForTesting = nil; listener.invalidate() }
        let start = Date()

        let outcome = OSAllocatedUnfairLock<Result<SteamCMDBinaryInspection, SteamConnectorFailure>?>(initialState: nil)
        let inspection = Task {
            let result = await SteamConnectorClient.inspectSteamCMDBinary(path: "/bin/ls")
            outcome.withLock { $0 = result }
        }
        defer { inspection.cancel() }
        for _ in 0 ..< 150 where outcome.withLock({ $0 }) == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        guard case let .failure(failure)? = outcome.withLock({ $0 }) else {
            Issue.record("the call did not end with the second attempt's failure"); return
        }
        #expect(delegate.connector.requestCount.withLock { $0 } == 2)
        let recorded = SteamConnectorClient.recentFailures.filter { $0.date >= start && $0.call == "inspectSteamCMDBinary(path:)" }
        #expect(recorded.map(\.kind) == [.interrupted, .interrupted])
        #expect(recorded.last == failure)
    }

    @Test("a dropped connection while this app's own signature is broken asks for a reinstall and is not retried", .timeLimit(.minutes(1)))
    @MainActor
    func droppedConnectionWithBrokenHostSignatureIsInvalid() async {
        SteamConnectorClient.hostSignatureStatusForTesting = { -67054 }
        let delegate = Delegate(droppedRequests: .max)
        let listener = listen(delegate)
        defer {
            SteamConnectorClient.hostSignatureStatusForTesting = nil
            SteamConnectorClient.connectionFactoryForTesting = nil
            listener.invalidate()
        }

        guard case let .failure(failure) = await SteamConnectorClient.inspectSteamCMDBinary(path: "/bin/ls") else {
            Issue.record("a dropped connection returned an inspection"); return
        }
        #expect(failure.errorCode == NSXPCConnectionInterrupted)
        #expect(failure.kind == .invalid(hostSignatureStatus: -67054))
        #expect(failure.userFacingReason.contains("-67054"))
        #expect(delegate.connector.requestCount.withLock { $0 } == 1, "the call was retried although the connector refuses this app's broken signature every time")
    }

    @Test("a dropped connection while this app's own signature is intact stays an interruption", .timeLimit(.minutes(1)))
    @MainActor
    func droppedConnectionWithIntactHostSignatureIsInterrupted() async {
        SteamConnectorClient.hostSignatureStatusForTesting = { errSecSuccess }
        let delegate = Delegate(droppedRequests: .max)
        let listener = listen(delegate)
        defer {
            SteamConnectorClient.hostSignatureStatusForTesting = nil
            SteamConnectorClient.connectionFactoryForTesting = nil
            listener.invalidate()
        }

        guard case let .failure(failure) = await SteamConnectorClient.inspectSteamCMDBinary(path: "/bin/ls") else {
            Issue.record("a dropped connection returned an inspection"); return
        }
        #expect(failure.kind == .interrupted)
    }
}

@Suite("Steam connector crash report parsing")
struct SteamConnectorCrashSummaryTests {
    @Test("an .ips report yields the exception, signal, asi and the crashed thread's frames")
    func parsesRealShape() throws {
        let header = #"{"app_name":"SteamConnector","timestamp":"2026-11-16 12:34:56.00 -0500","app_version":"1.0.1","bug_type":"309","name":"SteamConnector"}"#
        let body = #"""
        {
          "uptime" : 100,
          "exception" : {"codes":"0x0000000000000001, 0x00000001a2b3c4d5","type":"EXC_BREAKPOINT","signal":"SIGTRAP"},
          "termination" : {"flags":0,"code":5,"namespace":"SIGNAL","indicator":"Trace/BPT trap: 5","byProc":"exc handler","byPid":4242},
          "asi" : {"libswiftCore.dylib":["SteamConnector/SteamCMDProfile.swift:88: Fatal error: Unexpectedly found nil while unwrapping an Optional value"]},
          "faultingThread" : 1,
          "threads" : [
            {"id":1,"frames":[{"imageOffset":4096,"symbol":"mach_msg2_trap","imageIndex":1}]},
            {"triggered":true,"id":2,"frames":[
              {"imageOffset":30000,"symbol":"_assertionFailure(_:_:file:line:flags:)","imageIndex":1},
              {"imageOffset":5120,"sourceLine":88,"sourceFile":"SteamCMDProfile.swift","symbol":"static SteamCMDProfile.accounts()","imageIndex":0},
              {"imageOffset":2748,"imageIndex":0},
              {"imageOffset":12,"imageIndex":9},
              {"imageOffset":1,"imageIndex":0},
              {"imageOffset":2,"imageIndex":0},
              {"imageOffset":3,"imageIndex":0},
              {"imageOffset":4,"imageIndex":0},
              {"imageOffset":5,"imageIndex":0}
            ]}
          ],
          "usedImages" : [
            {"source":"P","arch":"arm64","name":"SteamConnector","path":"\/Applications\/Loomscreen Pro.app\/Contents\/XPCServices\/SteamConnector.xpc\/Contents\/MacOS\/SteamConnector"},
            {"source":"P","arch":"arm64e","name":"libswiftCore.dylib"}
          ]
        }
        """#
        let summary = try #require(SteamConnectorCrashSummary.parse(ipsText: header + "\n" + body))
        #expect(summary.timestamp == "2026-11-16T12:34:56.00-0500")
        #expect(LogPrivacyRedactor.scrub(summary.timestamp ?? "") == summary.timestamp, "the crash time was redacted as an IPv6 address")
        #expect(summary.appVersion == "1.0.1")
        #expect(summary.exceptionType == "EXC_BREAKPOINT")
        #expect(summary.signal == "SIGTRAP")
        #expect(summary.termination == "Trace/BPT trap: 5")
        #expect(summary.asi == ["SteamConnector/SteamCMDProfile.swift:88: Fatal error: Unexpectedly found nil while unwrapping an Optional value"])
        #expect(summary.crashedThreadFrames.count == SteamConnectorCrashSummary.frameLimit)
        #expect(summary.crashedThreadFrames[0] == .init(image: "libswiftCore.dylib", symbol: "_assertionFailure(_:_:file:line:flags:)", source: nil))
        #expect(summary.crashedThreadFrames[1] == .init(image: "SteamConnector", symbol: "static SteamCMDProfile.accounts()", source: "SteamCMDProfile.swift:88"))
        #expect(summary.crashedThreadFrames[2] == .init(image: "SteamConnector", symbol: "0xabc", source: nil))
        #expect(summary.crashedThreadFrames[3].image == "???")
    }

    @Test("text that is not an .ips report is rejected")
    func rejectsNonJSON() {
        #expect(SteamConnectorCrashSummary.parse(ipsText: "Process: SteamConnector [4242]\nException Type: EXC_CRASH") == nil)
        #expect(SteamConnectorCrashSummary.parse(ipsText: "") == nil)
    }

    @Test("crash reports that exist but none of which can be read reply with a reason, not an empty list")
    func unreadableReportsAreNotNone() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let garbled = folder.appendingPathComponent("SteamConnector-1.ips")
        try Data("not an ips report".utf8).write(to: garbled)
        let vanished = folder.appendingPathComponent("SteamConnector-2.ips")

        let unreadable = SteamConnectorCrashSummary.replyPayload(newestFirst: [garbled, vanished])
        #expect((try? JSONDecoder().decode(String.self, from: unreadable)) != nil, "unreadable reports were sent as an empty list, the same as no crash")
        let none = SteamConnectorCrashSummary.replyPayload(newestFirst: [])
        #expect(try JSONDecoder().decode([SteamConnectorCrashSummary].self, from: none) == [])
    }
}
#endif
