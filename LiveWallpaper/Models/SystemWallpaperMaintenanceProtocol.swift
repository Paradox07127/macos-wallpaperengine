#if !MAS_BUILD
import Foundation

@objc protocol SystemWallpaperMaintenanceProtocol {
    func inspect(with reply: @escaping @Sendable (Data) -> Void)
    func restart(with reply: @escaping @Sendable (Data) -> Void)
    func repair(revision: String, with reply: @escaping @Sendable (Data) -> Void)
}

struct SystemWallpaperMaintenanceReport: Codable, Sendable, Equatable {
    struct Copy: Codable, Sendable, Equatable, Identifiable {
        var id: String {
            path
        }

        let path: String
        let bundleID: String
        let exists: Bool
        let isCurrent: Bool
        let willUnregister: Bool
    }

    enum Outcome: String, Codable, Sendable {
        case inspected, restarted, repaired, changed, unavailable, refused, timedOut, failed
    }

    let outcome: Outcome
    var copies: [Copy] = []
    var revision = ""
    var removedCount = 0
    var errorCode: String?
    var currentAppPath: String?
    var failedStage: String?
    /// nil = the operation did not look (restart), not "unknown to macOS".
    var extensionState: SystemWallpaperExtensionState?
}

/// Whether macOS will run the wallpaper extension embedded in the inspected host.
enum SystemWallpaperExtensionState: String, Codable, Sendable {
    case enabled, disabled, notRegistered, translocated

    /// Reads `pluginkit -m -A -v -i <id>`: one record per line, the user's election in the first column
    /// (`-` = switched off), the extension path in the last tab-separated field.
    static func parse(_ listing: String, hostPath: String) -> SystemWallpaperExtensionState {
        let extensionsPrefix = hostPath + "/Contents/Extensions/"
        guard let record = listing.split(separator: "\n").first(where: {
            $0.split(separator: "\t").last?.hasPrefix(extensionsPrefix) == true
        }) else { return .notRegistered }
        if isTranslocated(hostPath) {
            return .translocated
        }
        return record.first == "-" ? .disabled : .enabled
    }

    /// Gatekeeper runs a quarantined app opened in place from a read-only randomized mount.
    static func isTranslocated(_ path: String) -> Bool {
        path.contains("/AppTranslocation/")
    }
}

/// Parses only the two host identities. Extension and unrelated application records are excluded.
enum SystemWallpaperRegistrationPolicy {
    static let hostIDs: Set<String> = ["com.loomscreen", "com.loomscreen.pro"]

    /// The code-signing requirement the helper holds its caller to. nil when there is no Team ID (ad-hoc signing)
    /// or an input has a character outside `[A-Za-z0-9.-]`, which could otherwise rewrite the requirement's grammar.
    static func callerRequirement(hostIdentifier: String, teamIdentifier: String?) -> String? {
        let isSafe = { (value: String) in
            value.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") }
        }
        guard let teamIdentifier, isSafe(hostIdentifier), isSafe(teamIdentifier) else { return nil }
        return "anchor apple generic and identifier \"\(hostIdentifier)\" and certificate leaf[subject.OU] = \"\(teamIdentifier)\""
    }

    /// Caps the kept lines, not the dump: they run ~5% of a `-dump Bundle`, so this still bounds the helper's memory.
    static let maxRegistrationTextBytes = 8 * 1024 * 1024
    /// Exactly the line starts `registrations(in:)` reads; everything else is dropped unread.
    private static let registrationLinePrefixes = ["--------", "path:", "identifier:"].map { Data($0.utf8) }

    /// Streams an `lsregister -dump` capture, keeping only the lines `registrations(in:)` reads.
    static func registrationText(from file: FileHandle) throws -> String {
        var kept = Data()
        var pending = Data()
        func keep(_ line: Data) throws {
            guard registrationLinePrefixes.contains(where: { line.starts(with: $0) }) else { return }
            kept.append(line)
            kept.append(0x0A)
            guard kept.count <= maxRegistrationTextBytes else { throw CocoaError(.fileReadTooLarge) }
        }
        while let chunk = try file.read(upToCount: 1 << 20), !chunk.isEmpty {
            pending.append(chunk)
            var start = pending.startIndex
            while let newline = pending[start...].firstIndex(of: 0x0A) {
                try keep(pending[start ..< newline])
                start = pending.index(after: newline)
            }
            pending.removeSubrange(..<start)
        }
        try keep(pending)
        guard let text = String(bytes: kept, encoding: .utf8) else { throw CocoaError(.fileReadInapplicableStringEncoding) }
        return text
    }

    static func registrations(in dump: String) -> [(path: String, bundleID: String)] {
        var path: String?
        var identifier: String?
        var result: [String: String] = [:]
        func commit() {
            if let path, let identifier, hostIDs.contains(identifier),
               path.hasPrefix("/"), path.hasSuffix(".app"),
               !path.contains("\n"), !path.contains("\r"),
               !path.split(separator: "/").contains("..") {
                result[path] = identifier
            }
        }
        for line in dump.components(separatedBy: .newlines) {
            if line.hasPrefix("--------") {
                commit()
                path = nil
                identifier = nil
            } else if line.hasPrefix("path:") {
                let value = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                if let suffix = value.range(of: " (0x", options: .backwards) {
                    path = String(value[..<suffix.lowerBound])
                } else {
                    path = value
                }
            } else if line.hasPrefix("identifier:") {
                identifier = String(line.dropFirst(11)).trimmingCharacters(in: .whitespaces)
            }
        }
        commit()
        return result.map { (path: $0.key, bundleID: $0.value) }.sorted { $0.path < $1.path }
    }

    static func canonicalPath(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
    }

    static func shouldUnregister(path: String, bundleID: String, currentPath: String,
                                 currentID: String, exists: Bool, home: String) -> Bool {
        let canonical = canonicalPath(path)
        guard hostIDs.contains(bundleID), canonical != canonicalPath(currentPath) else { return false }
        if bundleID == currentID || !exists {
            return true
        }
        // Preserve a separately installed edition; only its disposable build registrations qualify.
        // Judged on the resolved path: a scratch-directory symlink can point at the installed copy.
        return isDisposableBuildLocation(canonical, home: home)
    }

    private static func isDisposableBuildLocation(_ canonical: String, home: String) -> Bool {
        let derivedData = canonicalPath(home + "/Library/Developer/Xcode/DerivedData") + "/"
        return canonical.hasPrefix("/private/tmp/") || canonical.hasPrefix("/tmp/") || canonical.hasPrefix(derivedData)
    }
}

struct SystemWallpaperRecoveryPolicy {
    private var firstFailure: Date?
    private var lastEvaluation: Date?
    private var readyAt: Date
    private(set) var lastAttempt: Date

    init(now: Date, lastAttempt: Date = .distantPast) {
        readyAt = now.addingTimeInterval(60)
        self.lastAttempt = lastAttempt
    }

    mutating func shouldRecover(isFailure: Bool, now: Date) -> Bool {
        if let lastEvaluation, now.timeIntervalSince(lastEvaluation) > 90 {
            readyAt = now.addingTimeInterval(60)
            firstFailure = nil
        }
        lastEvaluation = now
        guard isFailure, now >= readyAt, now.timeIntervalSince(lastAttempt) >= 300 else {
            firstFailure = nil
            return false
        }
        guard let firstFailure else { firstFailure = now; return false }
        guard now.timeIntervalSince(firstFailure) >= 30 else { return false }
        self.firstFailure = nil
        lastAttempt = now
        return true
    }
}
#endif
