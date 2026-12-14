import Foundation

/// Mirrors `Logger` output into a rotated file at `~/Library/Logs/LiveWallpaper/runtime.log`.
/// Only notice+ is admitted, so `notice` means "shows up in a user's bug report".
/// `@unchecked Sendable`: `lock` guards `writeHandle` and the formatter; everything else is `let`.
public final class LogFileSink: @unchecked Sendable {
    public static let shared = LogFileSink()

    /// `nil` only if the Logs directory could not be created. Under the
    /// app sandbox this resolves to the container — see `tailCommandHint`.
    public let fileURL: URL?

    /// Pasteable `tail -f` line with the resolved container path so sandbox
    /// redirection isn't a surprise. `nil` when no log file is available.
    public var tailCommandHint: String? {
        guard let url = fileURL else { return nil }
        return "tail -f '\(url.path.replacingOccurrences(of: "'", with: #"'\''"#))'"
    }

    private let lock = NSLock()
    private let formatter: ISO8601DateFormatter
    private let rotationByteThreshold: UInt64 = 1_048_576  // 1 MiB
    private static let rotationKeepCount = 3

    private var writeHandle: FileHandle?

    private convenience init() {
        self.init(fileURL: Self.prepareLogFileURL())
    }

    /// Internal injection seam for package tests. Production always uses the
    /// prepared 0600 runtime log returned by `prepareLogFileURL()`.
    init(fileURL: URL?) {
        formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        self.fileURL = fileURL
    }

    deinit {
        try? writeHandle?.close()
    }

    /// Gates only the file mirror; the underlying `os.Logger` always receives the call.
    public static func admitsToFile(_ level: Logger.Level) -> Bool {
        switch level {
        case .warning, .error, .fault, .notice:
            return true
        case .info, .debug:
            return false
        }
    }

    func record(
        category: Logger.Category,
        level: Logger.Level,
        message: String,
        file: String,
        line: Int
    ) {
        guard Self.admitsToFile(level) else { return }
        record(category: category, level: level, message: Logger.SanitizedMessage(message), file: file, line: line)
    }

    func record(
        category: Logger.Category,
        level: Logger.Level,
        message: Logger.SanitizedMessage,
        file: String,
        line: Int
    ) {
        guard Self.admitsToFile(level) else { return }
        guard let url = fileURL else { return }

        lock.lock()
        defer { lock.unlock() }
        let timestamp = formatter.string(from: Date())
        let levelTag = Self.levelTag(level)
        let fileName = (file as NSString).lastPathComponent
        let entry = "\(timestamp) [\(category.rawValue)] [\(levelTag)] \(fileName):\(line) — \(message.text)\n"

        appendUnlocked(entry, to: url)
        rotateIfNeededUnlocked(url: url)
    }

    private func appendUnlocked(_ entry: String, to url: URL) {
        guard let data = entry.data(using: .utf8) else { return }
        guard let handle = openWriteHandleUnlocked(url) else {
            if !FileManager.default.fileExists(atPath: url.path) {
                FileManager.default.createFile(atPath: url.path, contents: data,
                                               attributes: [.posixPermissions: NSNumber(value: Int16(0o600))])
            }
            return
        }
        do {
            try handle.write(contentsOf: data)
        } catch {
            try? handle.close()
            writeHandle = nil
        }
    }

    private func openWriteHandleUnlocked(_ url: URL) -> FileHandle? {
        if let handle = writeHandle {
            if Self.names(handle.fileDescriptor, theFileAt: url) { return handle }
            try? handle.close()
            writeHandle = nil
        }
        let descriptor = open(url.path, O_WRONLY | O_APPEND | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        writeHandle = handle
        return handle
    }

    private static func names(_ descriptor: Int32, theFileAt url: URL) -> Bool {
        var held = stat()
        var current = stat()
        return fstat(descriptor, &held) == 0 && stat(url.path, &current) == 0
            && held.st_dev == current.st_dev && held.st_ino == current.st_ino
    }

    private func rotateIfNeededUnlocked(url: URL) {
        var info = stat()
        guard let handle = writeHandle, fstat(handle.fileDescriptor, &info) == 0,
              UInt64(info.st_size) >= rotationByteThreshold,
              flock(handle.fileDescriptor, LOCK_EX) == 0 else { return }
        defer {
            try? handle.close()
            writeHandle = nil
        }
        guard Self.names(handle.fileDescriptor, theFileAt: url) else { return }

        let fm = FileManager.default
        let oldest = url.deletingPathExtension()
            .appendingPathExtension("\(Self.rotationKeepCount).log")
        try? fm.removeItem(at: oldest)
        for index in stride(from: Self.rotationKeepCount - 1, through: 1, by: -1) {
            let src = url.deletingPathExtension().appendingPathExtension("\(index).log")
            let dst = url.deletingPathExtension().appendingPathExtension("\(index + 1).log")
            try? fm.moveItem(at: src, to: dst)
        }
        let firstRotated = url.deletingPathExtension().appendingPathExtension("1.log")
        guard (try? fm.moveItem(at: url, to: firstRotated)) != nil else { return }
        // moveItem keeps the source's mode — re-tighten in case the current
        // log predates the 0600 policy.
        try? fm.setAttributes([.posixPermissions: NSNumber(value: Int16(0o600))], ofItemAtPath: firstRotated.path)
        fm.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: NSNumber(value: Int16(0o600))])
    }

    public static func levelTag(_ level: Logger.Level) -> String {
        switch level {
        case .debug:    return "DEBUG"
        case .info:     return "INFO"
        case .notice:   return "NOTICE"
        case .warning:  return "WARNING"
        case .error:    return "ERROR"
        case .fault:    return "FAULT"
        }
    }

    /// Tail recent WARNING/ERROR/FAULT lines for the bug-report sheet. Takes the write lock so a
    /// partial flush or a concurrent rotation can't be observed. Two separate budgets on purpose:
    /// a shared one would let frequent identity notices evict the error the report is about.
    public func recentDiagnosticLines(
        maxLines: Int = 5,
        maxContextLines: Int = 3,
        maxReadBytes: UInt64 = 256 * 1024,
        maxLineLength: Int = 500
    ) -> [String] {
        guard let url = fileURL else { return [] }
        let contextLimit = max(0, maxContextLines)
        let failureLimit = max(0, maxLines)
        guard contextLimit + failureLimit > 0 else { return [] }
        lock.lock()

        // A failure landing right on the rotation threshold is already in `runtime.1.log`,
        // so read oldest → newest generation before the current file.
        var tails: [String] = []
        for index in stride(from: Self.rotationKeepCount, through: 1, by: -1) {
            let rotated = url.deletingPathExtension().appendingPathExtension("\(index).log")
            if let tail = Self.tailText(from: rotated, maxReadBytes: maxReadBytes) {
                tails.append(tail)
            }
        }
        if let tail = Self.tailText(from: url, maxReadBytes: maxReadBytes) {
            tails.append(tail)
        }
        lock.unlock()

        var context: [String] = []
        var failures: [String] = []
        for tail in tails.reversed() {
            tail.enumerateSubstrings(in: tail.startIndex ..< tail.endIndex, options: [.byLines, .reverse]) { line, _, _, stop in
                guard let line else { return }
                if context.count < contextLimit, line.contains("[NOTICE]") {
                    context.append(line)
                }
                if failures.count < failureLimit,
                   line.contains("[WARNING]") || line.contains("[ERROR]") || line.contains("[FAULT]") {
                    failures.append(line)
                }
                stop = context.count >= contextLimit && failures.count >= failureLimit
            }
            if context.count >= contextLimit, failures.count >= failureLimit {
                break
            }
        }
        let selected = Array(context.reversed()) + Array(failures.reversed())
        return selected.map(Logger.sanitizedBody).map { line in
            line.count > maxLineLength ? String(line.prefix(max(0, maxLineLength))) + "…" : line
        }
    }

    private static func tailText(from url: URL, maxReadBytes: UInt64) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }

        let total = (try? handle.seekToEnd()) ?? 0
        let startOffset = total > maxReadBytes ? total - maxReadBytes : 0
        do {
            try handle.seek(toOffset: startOffset > 0 ? startOffset - 1 : 0)
        } catch {
            return nil
        }
        var data = (try? handle.readToEnd()) ?? Data()
        if startOffset > 0 {
            guard let newline = data.firstIndex(of: 0x0A) else { return nil }
            data.removeSubrange(data.startIndex ... newline)
        }
        return String(data: data, encoding: .utf8)
    }

    static func logDirectory(arguments: [String], environment: [String: String], library: URL, temporary: URL) -> URL {
        let isTestHost = arguments.contains("--ui-testing")
            || environment["LIVEWALLPAPER_TESTING"] == "1"
            || environment["LIVEWALLPAPER_UI_TESTING"] == "1"
            || environment.keys.contains { $0.localizedCaseInsensitiveContains("XCTest") }
        return isTestHost
            ? temporary.appendingPathComponent("LiveWallpaperTestLogs", isDirectory: true)
            : library.appendingPathComponent("Logs/LiveWallpaper", isDirectory: true)
    }

    private static func prepareLogFileURL() -> URL? {
        let fm = FileManager.default
        guard let libraryURL = fm.urls(for: .libraryDirectory, in: .userDomainMask).first else {
            return nil
        }
        let directory = logDirectory(
            arguments: ProcessInfo.processInfo.arguments, environment: ProcessInfo.processInfo.environment,
            library: libraryURL, temporary: fm.temporaryDirectory
        )
        do {
            try fm.createDirectory(
                at: directory, withIntermediateDirectories: true,
                attributes: [.posixPermissions: NSNumber(value: Int16(0o700))]
            )
        } catch {
            return nil
        }
        let url = directory.appendingPathComponent("runtime.log")
        if !fm.fileExists(atPath: url.path) {
            fm.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: NSNumber(value: Int16(0o600))])
        }
        // createDirectory/createFile only set permissions on creation — tighten
        // pre-existing installs (and any laxer rotated siblings) on every launch.
        try? fm.setAttributes([.posixPermissions: NSNumber(value: Int16(0o700))], ofItemAtPath: directory.path)
        try? fm.setAttributes([.posixPermissions: NSNumber(value: Int16(0o600))], ofItemAtPath: url.path)
        for index in 1...rotationKeepCount {
            let rotated = url.deletingPathExtension().appendingPathExtension("\(index).log")
            if fm.fileExists(atPath: rotated.path) {
                try? fm.setAttributes([.posixPermissions: NSNumber(value: Int16(0o600))], ofItemAtPath: rotated.path)
            }
        }
        return url
    }
}
