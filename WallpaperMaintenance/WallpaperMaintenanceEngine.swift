import CryptoKit
import Darwin
import Foundation

struct WallpaperMaintenanceEngine: Sendable {
    typealias Report = SystemWallpaperMaintenanceReport
    struct Run: Sendable { let code: Int32; let output: String }
    let hostPath: String
    let hostID: String
    let home: String
    var run: @Sendable (String, [String]) throws -> Run = WallpaperMaintenanceProcess.run
    private static let lsregister = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
    static let pluginkit = "/usr/bin/pluginkit"
    /// The only extensions the helper reports on or re-enables; callers cannot name another.
    private static let extensionIDs = ["com.loomscreen": "com.loomscreen.wallpaper", "com.loomscreen.pro": "com.loomscreen.pro.wallpaper"]

    func inspect() throws -> Report {
        guard let extensionID = Self.extensionIDs[hostID],
              Bundle(path: hostPath)?.bundleIdentifier == hostID else { throw Failure.refused }
        // Only bundle records contain app registrations. A full database dump can exceed
        // the bounded output budget on development machines.
        let dump = try run(Self.lsregister, ["-dump", "Bundle"])
        guard dump.code == 0 else { throw Failure.command }
        let records = SystemWallpaperRegistrationPolicy.registrations(in: dump.output)
        var report = Report(outcome: .inspected, currentAppPath: hostPath)
        report.copies = records.map { record in
            let exists = FileManager.default.fileExists(atPath: record.path)
            return Report.Copy(path: record.path, bundleID: record.bundleID, exists: exists,
                               isCurrent: SystemWallpaperRegistrationPolicy.canonicalPath(record.path) == hostPath,
                               willUnregister: SystemWallpaperRegistrationPolicy.shouldUnregister(
                                   path: record.path, bundleID: record.bundleID, currentPath: hostPath,
                                   currentID: hostID, exists: exists, home: home
                               ))
        }
        let snapshot = report.copies.filter(\.willUnregister).map { $0.bundleID + "\t" + $0.path }.joined(separator: "\n")
        report.revision = SHA256.hash(data: Data((hostPath + "\n" + snapshot).utf8)).map { String(format: "%02x", $0) }.joined()
        let listing = try run(Self.pluginkit, ["-m", "-A", "-v", "-i", extensionID])
        guard listing.code == 0 else { throw Failure.command }
        report.extensionState = .parse(listing.output, hostPath: hostPath)
        return report
    }

    func repair(revision: String) throws -> Report {
        let before = try inspect()
        guard !revision.isEmpty, before.revision == revision else {
            return Report(outcome: .changed, copies: before.copies, revision: before.revision, currentAppPath: hostPath)
        }
        if before.extensionState == .disabled, let extensionID = Self.extensionIDs[hostID] {
            guard try run(Self.pluginkit, ["-e", "use", "-i", extensionID]).code == 0 else {
                return Report(outcome: .failed, copies: before.copies, revision: before.revision,
                              errorCode: "maintenance.operationFailed", currentAppPath: hostPath,
                              failedStage: "enable", extensionState: before.extensionState)
            }
        }
        let deadline = Date().addingTimeInterval(45)
        var removed = 0
        var failed = false
        for copy in before.copies where copy.willUnregister {
            guard Date() < deadline else { failed = true; break }
            // Recheck containment and identity immediately before the path-based mutation.
            let exists = FileManager.default.fileExists(atPath: copy.path)
            guard SystemWallpaperRegistrationPolicy.shouldUnregister(
                path: copy.path, bundleID: copy.bundleID, currentPath: hostPath,
                currentID: hostID, exists: exists, home: home
            ) else {
                failed = true
                continue
            }
            if exists, Bundle(path: copy.path)?.bundleIdentifier != copy.bundleID {
                failed = true
                continue
            }
            let result = try? run(Self.lsregister, ["-u", copy.path])
            if result?.code == 0 {
                removed += 1
            } else {
                failed = true
            }
        }
        var snapshot = before
        var stage = "register"
        do {
            // Register the retained host last because removing candidates can expose an older record.
            guard try run(Self.lsregister, ["-f", hostPath]).code == 0 else { throw Failure.command }
            stage = "inspect"
            snapshot = try inspect()
            guard !failed, !snapshot.copies.contains(where: \.willUnregister) else {
                return Report(outcome: .failed, copies: snapshot.copies, revision: snapshot.revision,
                              removedCount: removed, errorCode: "maintenance.cleanupIncomplete", currentAppPath: hostPath,
                              failedStage: "unregister", extensionState: snapshot.extensionState)
            }
            stage = "restart"
            try restartAgent()
            return Report(outcome: .repaired, copies: snapshot.copies, revision: snapshot.revision,
                          removedCount: removed, currentAppPath: hostPath, extensionState: snapshot.extensionState)
        } catch {
            let timedOut = (error as? Failure) == .timeout
            return Report(outcome: timedOut ? .timedOut : .failed, copies: snapshot.copies, revision: snapshot.revision,
                          removedCount: removed, errorCode: timedOut ? "maintenance.timeout" : "maintenance.operationFailed",
                          currentAppPath: hostPath, failedStage: stage, extensionState: snapshot.extensionState)
        }
    }

    func restart() throws -> Report {
        try restartAgent()
        return Report(outcome: .restarted, currentAppPath: hostPath)
    }

    private func restartAgent() throws {
        // Fixed executable and argv; this cannot signal another user or an arbitrary process.
        let result = try run("/usr/bin/pkill", ["-u", String(getuid()), "-x", "WallpaperAgent"])
        // Exit 1 is "nothing matched": an agent that already died is what recovery is for.
        guard result.code == 0 || result.code == 1 else { throw Failure.command }
    }

    enum Failure: Error { case refused, command, timeout }
}

enum WallpaperMaintenanceProcess {
    static func run(_ executable: String, _ arguments: [String]) throws -> WallpaperMaintenanceEngine.Run {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        let outputURL = directory.appendingPathComponent("output")
        guard FileManager.default.createFile(atPath: outputURL.path, contents: nil,
                                             attributes: [.posixPermissions: 0o600]) else {
            throw WallpaperMaintenanceEngine.Failure.command
        }
        let output = try FileHandle(forWritingTo: outputURL)
        defer { try? output.close() }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = output
        process.standardError = output
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { @Sendable _ in done.signal() }
        try process.run()
        guard done.wait(timeout: .now() + 10) == .success else {
            process.terminate()
            if done.wait(timeout: .now() + 1) != .success {
                kill(process.processIdentifier, SIGKILL)
            }
            throw WallpaperMaintenanceEngine.Failure.timeout
        }
        let reader = try FileHandle(forReadingFrom: outputURL)
        defer { try? reader.close() }
        // Only `inspect` reads `output`: pluginkit's single-identifier listing is kept whole, every other command
        // keeps just lsregister's registration lines.
        guard executable == WallpaperMaintenanceEngine.pluginkit else {
            return try .init(code: process.terminationStatus, output: SystemWallpaperRegistrationPolicy.registrationText(from: reader))
        }
        guard let listing = try String(bytes: reader.read(upToCount: 1 << 20) ?? Data(), encoding: .utf8) else {
            throw WallpaperMaintenanceEngine.Failure.command
        }
        return .init(code: process.terminationStatus, output: listing)
    }
}
