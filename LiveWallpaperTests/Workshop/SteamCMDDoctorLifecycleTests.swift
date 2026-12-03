#if !LITE_BUILD
import Foundation
@testable import LiveWallpaper
import os
import Testing

@Suite("AF-12: Doctor operation and asset lifecycle", .serialized)
struct SteamCMDDoctorLifecycleTests {
    @MainActor
    @Test("Discovery export preserves the failure while redacting unbound paths and Steam identity")
    func unboundDiscoveryExportRedactsDetails() async throws {
        let scratch = try TestScratch.defaultsSuite(prefix: "AF12-discovery-export")
        defer { scratch.defaults.removePersistentDomain(forName: scratch.name) }
        let secret = String(repeating: "a", count: 32)
        let diagnosis = Self.freshDiagnosis(quarantined: false, launch: SteamCMDLaunchProbe(
            outcome: .couldNotSpawn, arguments: ["+quit"], exitCode: -1, timeout: 180,
            outputTail: "/opt/private-steamcmd/MacOS/steamcmd key=\(secret) Logging in user 'probe_account' [U:1:12345]"
        ))
        let doctor = SteamCMDDoctorService(defaults: scratch.defaults, diagnoseBinary: { .success(diagnosis) })
        try doctor.setUsername("probe_account")
        #expect(await doctor.autoDetectBinary() == false)
        let json = try #require(await doctor.diagnosticsJSON())
        #expect(!json.contains("/opt/private-steamcmd"))
        #expect(!json.contains(secret))
        #expect(!json.contains("probe_account"))
        #expect(!json.contains("[U:1:12345]"))
        let report = try #require(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let detection = try #require(report["autoDetection"] as? [String: Any])
        let launch = try #require(detection["launch"] as? [String: Any])
        #expect(launch["outcome"] as? String == "couldNotSpawn")
        #expect(launch["exitCode"] as? Int == -1)
    }

    private static func freshDiagnosis(quarantined: Bool, launch: SteamCMDLaunchProbe? = nil) -> SteamCMDDiagnosis {
        SteamCMDDiagnosis(source: .homebrew, canonicalPath: "/opt/private-steamcmd/MacOS/steamcmd",
                          resolutionFailure: nil, sha256: "test-digest",
                          signature: SteamCMDSignatureVerdict(isValid: true, teamIdentifier: "MXGJJ98X76", isHardenedRuntime: true),
                          isQuarantined: quarantined, launch: launch, unavailableReason: nil, rejectedExisting: [])
    }

    @Test("cancelled publisher retains the FIFO until durable state precedes its successor")
    func cancelledPublisherCompletesBeforeSuccessor() async throws {
        let coordinator = SteamCMDDoctorOperationCoordinator()
        let commitStarted = AF12Latch()
        let allowPublication = AF12Latch()
        let successorStarted = AF12Latch()
        let durableState = AF12StringBox()

        let publisher = Task {
            try await coordinator.withOperation(.assetsMutation) { _ in
                await commitStarted.signal()
                await allowPublication.wait()
                await durableState.set("published-and-marked")
            }
        }
        await commitStarted.wait()
        publisher.cancel()

        let successor = Task {
            try await coordinator.withOperation(.assetsMutation) { _ in
                await successorStarted.signal()
                return await durableState.value
            }
        }
        for _ in 0 ..< 20 {
            await Task.yield()
        }
        #expect(await !(successorStarted.isSignalled))

        await allowPublication.signal()
        try await publisher.value
        #expect(try await successor.value == "published-and-marked")
    }

    private static func inspection(
        sha: String?,
        team: String? = "MXGJJ98X76",
        valid: Bool = true
    ) -> SteamCMDBinaryInspection {
        SteamCMDBinaryInspection(
            exists: sha != nil,
            sha256: sha,
            signatureValid: valid,
            teamIdentifier: team,
            isHardenedRuntime: true,
            isQuarantined: false,
            unavailableReason: nil
        )
    }

    /// A changed SHA is normal — SteamCMD self-updates.
    @Test("A changed SHA is re-verified, and a foreign team identifier is refused")
    func changedBinaryIsReverifiedAgainstValve() {
        let valve = SteamCMDDoctorService.evaluateTrust(
            inspection: Self.inspection(sha: "identity-2"),
            cachedSHA256: "identity-1"
        )
        #expect(valve.isTrusted)
        #expect(valve.didReverify)
        #expect(valve.verifiedSHA256 == "identity-2")

        let attacker = SteamCMDDoctorService.evaluateTrust(
            inspection: Self.inspection(sha: "identity-2", team: "ATTACKER"),
            cachedSHA256: "identity-1"
        )
        #expect(!attacker.isTrusted)
        #expect(attacker.verifiedSHA256 == nil, "a refused binary must not stay cached as verified")

        let unsigned = SteamCMDDoctorService.evaluateTrust(
            inspection: Self.inspection(sha: "identity-2", valid: false),
            cachedSHA256: "identity-1"
        )
        #expect(!unsigned.isTrusted)
    }

    @Test("A binary the connector could not read is never trusted")
    func unreadableBinaryIsRefused() {
        let decision = SteamCMDDoctorService.evaluateTrust(
            inspection: .missing,
            cachedSHA256: "identity-1"
        )
        #expect(!decision.isTrusted)
        #expect(decision.verifiedSHA256 == nil, "a binary that is gone must not stay cached as verified")
    }

    @Test("Injection-shaped probe argv is refused")
    func probeArgumentAllowlistRefusesInjection() {
        #expect(!SteamCMDProbeArgumentPolicy.isAllowed([]))
        #expect(!SteamCMDProbeArgumentPolicy.isAllowed(["+force_install_dir", "/tmp/x", "+quit"]))
        #expect(!SteamCMDProbeArgumentPolicy.isAllowed(["+runscript", "/tmp/evil.txt"]))
        #expect(!SteamCMDProbeArgumentPolicy.isAllowed(["+login", "realuser", "+quit"]))
        #expect(!SteamCMDProbeArgumentPolicy.isAllowed(["+login"]))
        #expect(!SteamCMDProbeArgumentPolicy.isAllowed(["rm", "-rf", "/"]))
        #expect(!SteamCMDProbeArgumentPolicy.isAllowed(["+quit", ";", "echo", "pwned"]))
        #expect(!SteamCMDProbeArgumentPolicy.isAllowed(["+quit", "+app_update", "431960"]))
        #expect(!SteamCMDProbeArgumentPolicy.isAllowed(["+@ShutdownOnFailedCommand", "1", "+quit"]))
    }

    // MARK: - Launch fast path

    private static func fingerprint(
        path: String = "/opt/homebrew/bin/steamcmd",
        sha: String = "identity-1",
        recordedAt: Date = Date(timeIntervalSince1970: 1_700_000_000)
    ) -> DoctorGreenFingerprint {
        DoctorGreenFingerprint(
            binaryPath: path, sha256: sha, isHardenedRuntime: true, recordedAt: recordedAt
        )
    }

    @Test("Every input the binary probes judge invalidates the stored green")
    func changedInputsRefuseRestore() {
        let stored = Self.fingerprint()
        let bound = "/opt/homebrew/bin/steamcmd"

        #expect(!SteamCMDDoctorService.canRestoreGreen(
            fingerprint: nil, boundBinaryPath: bound,
            inspection: Self.inspection(sha: "identity-1")
        ), "no record means nothing to restore")

        #expect(!SteamCMDDoctorService.canRestoreGreen(
            fingerprint: stored, boundBinaryPath: bound,
            inspection: Self.inspection(sha: "identity-2")
        ), "SteamCMD self-updated: the new bytes have never been launched")

        #expect(!SteamCMDDoctorService.canRestoreGreen(
            fingerprint: stored, boundBinaryPath: "/usr/local/bin/steamcmd",
            inspection: Self.inspection(sha: "identity-1")
        ), "the record describes a different install")

        #expect(!SteamCMDDoctorService.canRestoreGreen(
            fingerprint: stored, boundBinaryPath: bound,
            inspection: Self.inspection(sha: "identity-1", team: "ATTACKER")
        ))

        #expect(!SteamCMDDoctorService.canRestoreGreen(
            fingerprint: stored, boundBinaryPath: bound,
            inspection: Self.inspection(sha: "identity-1", valid: false)
        ))

        #expect(!SteamCMDDoctorService.canRestoreGreen(
            fingerprint: stored, boundBinaryPath: bound,
            inspection: Self.quarantined(sha: "identity-1")
        ), "quarantine is what the Gatekeeper probe exists to catch")

        #expect(!SteamCMDDoctorService.canRestoreGreen(
            fingerprint: stored, boundBinaryPath: bound, inspection: .missing
        ))

        #expect(!SteamCMDDoctorService.canRestoreGreen(
            fingerprint: stored, boundBinaryPath: bound,
            inspection: .unavailable("queued behind another SteamCMD operation")
        ), "a connector that reached no verdict is not a green light")

        #expect(!SteamCMDDoctorService.canRestoreGreen(
            fingerprint: stored, boundBinaryPath: bound, inspection: nil
        ), "an unreachable connector is not a green light")
    }

    private static func quarantined(sha: String) -> SteamCMDBinaryInspection {
        SteamCMDBinaryInspection(
            exists: true, sha256: sha, signatureValid: true,
            teamIdentifier: "MXGJJ98X76", isHardenedRuntime: true,
            isQuarantined: true, unavailableReason: nil
        )
    }

    // MARK: - Re-checking connector failures

    @MainActor
    @Test("An identity check the connector dropped is re-run on the next page visit", .timeLimit(.minutes(1)))
    func connectorFailedIdentityIsRecheckedOnNextVisit() async throws {
        let delegate = try InspectionConnectorDelegate(droppedInspections: 2)
        let listener = NSXPCListener.anonymous()
        listener.delegate = delegate
        listener.resume()
        let endpoint = listener.endpoint
        SteamConnectorClient.connectionFactoryForTesting = { NSXPCConnection(listenerEndpoint: endpoint) }
        let scratch = try TestScratch.defaultsSuite(prefix: "connector-failed-recheck")
        defer {
            SteamConnectorClient.connectionFactoryForTesting = nil
            listener.invalidate()
            scratch.defaults.removePersistentDomain(forName: scratch.name)
        }
        let doctor = SteamCMDDoctorService(defaults: scratch.defaults)
        doctor.binaryPath = "/bin/ls"

        await doctor.runProbe(.binaryIdentity)
        guard case .yellow? = doctor.probes[.binaryIdentity]?.status else {
            Issue.record("a dropped connection must leave the identity unverified"); return
        }
        try #require(doctor.connectorFailedProbes.contains(.binaryIdentity))
        try #require(delegate.connector.inspections.withLock { $0 } == 2)

        await doctor.autoConfigureIfNeeded()
        #expect(
            delegate.connector.inspections.withLock { $0 } == 3,
            "returning to the page left the connector failure on screen without asking again"
        )
        #expect(!doctor.connectorFailedProbes.contains(.binaryIdentity))
    }
}

/// Answers every inspection with a binary signed by a foreign team; optionally drops the connection on the first one instead.
private final class InspectionConnector: NSObject, SteamConnectorProtocol {
    let inspections = OSAllocatedUnfairLock(initialState: 0)
    /// The client retries a dropped inspection once, so 2 makes one probe run fail.
    private let droppedInspections: Int
    private let foreignInspection: Data

    init(droppedInspections: Int) throws {
        self.droppedInspections = droppedInspections
        foreignInspection = try JSONEncoder().encode(SteamCMDBinaryInspection(
            exists: true, sha256: "foreign-digest", signatureValid: true, teamIdentifier: "ATTACKER",
            isHardenedRuntime: true, isQuarantined: false, unavailableReason: nil
        ))
    }

    func inspectSteamCMDBinary(path _: String, with reply: @escaping @Sendable (Data) -> Void) {
        let count = inspections.withLock { count in
            count += 1
            return count
        }
        if count <= droppedInspections {
            NSXPCConnection.current()?.invalidate()
            return
        }
        reply(foreignInspection)
    }

    func recentCrashReports(with _: @escaping @Sendable (Data) -> Void) {}
    func probeEnvironment(with _: @escaping @Sendable (Data) -> Void) {}
    func discoverAccounts(with _: @escaping @Sendable (Data) -> Void) {}
    func probeCachedLogin(accountName _: String, with _: @escaping @Sendable (Data) -> Void) {}
    func installWallpaperEngineAssets(accountName _: String, libraryPath _: String, operationID _: String, with _: @escaping @Sendable (Data) -> Void) {}
    func latestWallpaperEngineBuildID(operationID _: String, with _: @escaping @Sendable (Data) -> Void) {}
    func deleteWorkshopItem(workshopID _: String, libraryPath _: String, with _: @escaping @Sendable (Data) -> Void) {}
    func downloadWorkshopItem(workshopID _: String, accountName _: String, libraryPath _: String, operationID _: String, with _: @escaping @Sendable (Data) -> Void) {}
    func listSubscribedWorkshopItems(accountName _: String, with _: @escaping @Sendable (Data) -> Void) {}
    func bindManualSteamCMDBinary(path _: String, with _: @escaping @Sendable (Data) -> Void) {}
    func clearManualSteamCMDBinary(with _: @escaping @Sendable (Data) -> Void) {}
    func runSteamCMDProbe(_: Data, with _: @escaping @Sendable (Data) -> Void) {}
    func diagnoseSteamCMD(_: Data, with _: @escaping @Sendable (Data) -> Void) {}
    func locateSteamCMDBinary(with _: @escaping @Sendable (Data) -> Void) {}
    func installManagedSteamCMD(with _: @escaping @Sendable (Data) -> Void) {}
    func removeManagedSteamCMD(with _: @escaping @Sendable (Data) -> Void) {}
    func removeAccountSession(accountName _: String, with _: @escaping @Sendable (Data) -> Void) {}
    func signInSteamAccount(_: Data, with _: @escaping @Sendable (Data) -> Void) {}
    func cancelActiveSteamCMD(operationID _: String, with _: @escaping @Sendable (Data) -> Void) {}
    func terminateActiveSteamCMDForHostExit(with _: @escaping @Sendable (Data) -> Void) {}
}

/// `NSXPCListener.delegate` is weak: the test keeps this alive for as long as the listener is used.
private final class InspectionConnectorDelegate: NSObject, NSXPCListenerDelegate {
    let connector: InspectionConnector

    init(droppedInspections: Int) throws {
        connector = try InspectionConnector(droppedInspections: droppedInspections)
    }

    func listener(_: NSXPCListener, shouldAcceptNewConnection newConnection: NSXPCConnection) -> Bool {
        newConnection.exportedInterface = NSXPCInterface(with: (any SteamConnectorProtocol).self)
        newConnection.exportedObject = connector
        newConnection.resume()
        return true
    }
}

private actor AF12Latch {
    private var signalled = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    var isSignalled: Bool {
        signalled
    }

    func signal() {
        guard !signalled else { return }
        signalled = true
        let current = waiters
        waiters.removeAll(keepingCapacity: false)
        current.forEach { $0.resume() }
    }

    func wait() async {
        if signalled {
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }
}

private actor AF12StringBox {
    private(set) var value: String?

    func set(_ value: String) {
        self.value = value
    }
}

#endif
