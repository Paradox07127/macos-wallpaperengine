import Foundation
import LiveWallpaperCore

/// `Identifiable` so SwiftUI's `.sheet(item:)` can present the report; the id changes on every fresh `makeReport(...)` call so re-opening the sheet re-renders even if the diagnostic content happens to be byte-identical.
struct BugReport: Identifiable, Sendable {
    let id = UUID()
    let diagnosticMarkdown: String
    let issueURL: URL
    let logFileURL: URL?
    let logFileExists: Bool
}

enum BugReporter {
    /// Hardcoded rather than read from a build setting because the issue URL
    /// must survive even if `Bundle` lookups fail.
    private static let newIssueURLString = "https://github.com/Paradox07127/macos-wallpaperengine/issues/new"

    static let englishTemplateName = "bug_report.yml"
    static let simplifiedChineseTemplateName = "bug_report_zh.yml"

    enum IssueForm: Sendable {
        case english
        case simplifiedChinese

        var templateName: String {
            switch self {
            case .english: BugReporter.englishTemplateName
            case .simplifiedChinese: BugReporter.simplifiedChineseTemplateName
            }
        }
    }

    static func issueForm(
        preference: AppLanguagePreference = .current,
        systemLocalizations: [String] = Bundle.main.preferredLocalizations
    ) -> IssueForm {
        let language = preference == .system ? systemLocalizations.first : preference.rawValue
        return language == AppLanguagePreference.simplifiedChinese.rawValue
            ? .simplifiedChinese
            : .english
    }

    private static func issueTemplateURL(named template: String) -> URL {
        URL(string: "\(newIssueURLString)?template=\(template)")!
    }

    private static let recentLogLineCount = 5
    private static let maxLogLineLength = 500
    /// Hard cap on the markdown body before URL encoding.
    private static let maxBodyLength = 6 * 1024

    @MainActor
    static func makeReport(activeWallpapers: [String], failureContext: WallpaperFailureSnapshot? = nil) -> BugReport {
        let snapshot = SystemSnapshot.capture(activeWallpapers: activeWallpapers)
        let recentLog = sanitizedRecentLogLines()
        let form = issueForm()
        #if MAS_BUILD
        // The App Store sandbox cannot enumerate other processes, and this edition ships no wallpaper extension.
        let extensionLines: [String] = []
        #else
        let extensionLines = extensionProcessLines(
            running: runningExecutables(),
            bundledAppexPath: SystemWallpaperProviderIdentity.bundledProvider()?.bundlePath,
            form: form
        )
        #endif
        #if LITE_BUILD
        let connectorFailureLines: [String] = []
        #else
        let connectorFailureLines = SteamConnectorClient.recentFailures
            .filter { $0.kind != .cancelled }
            .suffix(recentLogLineCount)
            .map { failure in
                let domain = failure.errorDomain ?? "-"
                let code = failure.errorCode.map(String.init) ?? "-"
                let line = LogPrivacyRedactor.scrub(
                    "\(failure.date.ISO8601Format()) \(failure.call) \(failure.kind.label) \(domain) \(code)"
                )
                return line.count > maxLogLineLength ? String(line.prefix(maxLogLineLength)) + "…" : line
            }
        #endif
        let body = formatMarkdown(
            snapshot: snapshot,
            recentLogLines: recentLog,
            extensionProcessLines: extensionLines,
            connectorFailureLines: connectorFailureLines,
            form: form
        )
        let failureText = failureContext.map { fencedLog([$0.diagnosticText]) + "\n\n" } ?? ""
        let fullMarkdown = failureText + body
        let markdown = capped(
            (failureContext.map { fencedLog([$0.issueDiagnosticText]) + "\n\n" } ?? "") + body,
            to: maxBodyLength,
            form: form
        )
        return BugReport(
            diagnosticMarkdown: fullMarkdown,
            issueURL: makeIssueURL(prefilledBody: markdown, template: form.templateName),
            logFileURL: Logger.persistentLogFileURL,
            logFileExists: logFileExists()
        )
    }

    // MARK: - Markdown

    static func formatMarkdown(
        snapshot: SystemSnapshot,
        recentLogLines: [String],
        extensionProcessLines: [String],
        connectorFailureLines: [String] = [],
        form: IssueForm
    ) -> String {
        func text(_ english: String, _ chinese: String) -> String {
            form == .simplifiedChinese ? chinese : english
        }
        func lastCount(_ count: Int) -> String {
            text(" (last \(count)):", "（最近 \(count) 条）：")
        }
        let colon = text(": ", "：")
        let wallpapers = snapshot.activeWallpapers.isEmpty
            ? text("(none)", "（无）")
            : snapshot.activeWallpapers.map { escapedInline(LogPrivacyRedactor.scrub(LogPrivacyRedactor.sanitizedTitle($0))) }.joined(separator: text(", ", "、"))
        var sections = [
            "<details><summary>\(text("Diagnostic snapshot — auto-generated, please review before posting", "诊断信息 — 自动生成，提交前请自行过目"))</summary>",
        ]

        sections.append("""
        - **App**\(colon)\(BundleIdentity.productDisplayName) \(snapshot.appVersion)\(text(" (Build \(snapshot.appBuild)) — ", "（Build \(snapshot.appBuild)）— "))\(snapshot.sku.rawValue) \(text("SKU", "版"))
        - **macOS**\(colon)\(snapshot.macOSVersion)\(text(" (\(snapshot.macOSBuild))", "（\(snapshot.macOSBuild)）"))
        - **\(text("Hardware", "硬件"))**\(colon)\(snapshot.hardwareModel) · \(snapshot.chip) · \(snapshot.physicalMemoryGiB) GB
        - **\(text("Displays", "显示器"))**\(colon)\(formatDisplays(snapshot.displays, form: form))
        - **\(text("Active wallpapers", "正在播放的壁纸"))**\(colon)\(wallpapers)
        - **\(text("Locale", "语言区域"))**\(colon)\(snapshot.localeIdentifier)
        - **Bundle**\(colon)`\(snapshot.bundleIdentifier)`
        """)

        if recentLogLines.isEmpty {
            sections.append("- **\(text("Recent activity", "最近活动"))**\(colon)\(text("(none recorded)", "（没有记录）"))")
        } else {
            sections.append(
                "- **\(text("Recent activity — wallpapers applied, then warnings/errors", "最近活动 — 先是应用的壁纸，然后是警告 / 错误"))**"
                    + lastCount(recentLogLines.count) + "\n\n" + fencedLog(recentLogLines)
            )
        }

        if !connectorFailureLines.isEmpty {
            sections.append(
                "- **\(text("Steam connector failures", "Steam 连接器失败"))**"
                    + lastCount(connectorFailureLines.count) + "\n\n" + fencedLog(connectorFailureLines)
            )
        }

        if !extensionProcessLines.isEmpty {
            sections.append(
                "- **\(text("System wallpaper extension processes", "系统壁纸扩展进程"))**\(text(":", "："))\n"
                    + extensionProcessLines.map { "  - \(escapedInline($0))" }.joined(separator: "\n")
            )
        }
        sections.append("</details>")

        sections.append("\n### \(text("What happened?", "发生了什么？"))\n<!-- \(text("describe the bug here", "在这里描述问题")) -->")
        sections.append("### \(text("Steps to reproduce", "复现步骤"))\n1.&nbsp;\n2.&nbsp;\n3.&nbsp;")
        sections.append("### \(text("Expected vs actual", "期望结果 vs 实际结果"))\n<!-- \(text("what did you expect? what happened instead?", "你本来期待看到什么？实际看到的又是什么？")) -->")

        return sections.joined(separator: "\n\n")
    }

    /// Lists every running copy of this app's extension, found by the bundled appex's directory name so builds installed elsewhere show up too.
    static func extensionProcessLines(
        running: [(pid: Int32, path: String)],
        bundledAppexPath: String?,
        form: IssueForm
    ) -> [String] {
        let lines: [String] = bundledAppexPath.map { bundled in
            let marker = "/\((bundled as NSString).lastPathComponent)/Contents/MacOS/"
            return running.filter { $0.path.contains(marker) }.map { process -> String in
                let isBundled = process.path.hasPrefix(bundled + "/")
                let path = LogPrivacyRedactor.scrub(process.path)
                return form == .simplifiedChinese
                    ? "pid \(process.pid) · \(path) · 自带那份：\(isBundled ? "是" : "否")"
                    : "pid \(process.pid) · \(path) · bundled copy: \(isBundled ? "yes" : "no")"
            }
        } ?? []
        guard lines.isEmpty else { return lines }
        return [form == .simplifiedChinese ? "没有在运行" : "none running"]
    }

    private static func formatDisplays(
        _ displays: [SystemSnapshot.DisplayDescriptor],
        form: IssueForm
    ) -> String {
        guard !displays.isEmpty else {
            return form == .simplifiedChinese ? "（没有检测到）" : "(none detected)"
        }
        let parts = displays.map { d in
            "\(d.pixelWidth)×\(d.pixelHeight) @\(d.backingScaleFactor)x"
        }
        let joined = parts.joined(separator: " · ")
        return form == .simplifiedChinese
            ? "\(displays.count) 台（\(joined)）"
            : "\(displays.count) connected (\(joined))"
    }

    /// Fenced code block: a single ``` boundary is safer than per-line backticks because it survives `` ` `` characters embedded in the log line itself.
    /// Author-controlled text outside a code fence, escaped so it cannot become a link, image, or HTML tag.
    private static func escapedInline(_ value: String) -> String {
        var escaped = ""
        for character in value {
            switch character {
            case "<": escaped += "&lt;"
            case ">": escaped += "&gt;"
            case "\\", "`", "*", "_", "[", "]", "!", "|", "~": escaped += "\\\(character)"
            default: escaped.append(character)
            }
        }
        return escaped
    }

    private static func fencedLog(_ lines: [String]) -> String {
        let fence = safeCodeFence(for: lines)
        return "\(fence)\n\(lines.joined(separator: "\n"))\n\(fence)"
    }

    private static func safeCodeFence(for lines: [String]) -> String {
        var fence = "```"
        while lines.contains(where: { $0.contains(fence) }) {
            fence += "`"
        }
        return fence
    }

    private static func capped(_ text: String, to maxBytes: Int, form: IssueForm) -> String {
        guard text.utf8.count > maxBytes else { return text }
        let limit = maxBytes - 32
        var index = text.index(text.startIndex, offsetBy: limit, limitedBy: text.endIndex) ?? text.endIndex
        while index > text.startIndex && text[..<index].utf8.count > limit {
            index = text.index(before: index)
        }
        let notice = form == .simplifiedChinese ? "…(诊断信息已截断)" : "…(diagnostic truncated)"
        return String(text[..<index]) + "\n\n" + notice
    }

    // MARK: - GitHub URL

    private static func makeIssueURL(prefilledBody: String, template: String) -> URL {
        let templateURL = issueTemplateURL(named: template)
        var components = URLComponents(url: templateURL, resolvingAgainstBaseURL: false)
            ?? URLComponents()
        var items = components.queryItems ?? []
        items.append(URLQueryItem(name: "body", value: prefilledBody))
        components.queryItems = items
        return components.url ?? templateURL
    }

    // MARK: - Runtime log scan

    private static func logFileExists() -> Bool {
        guard let url = Logger.persistentLogFileURL else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }

    #if !MAS_BUILD
    private static func runningExecutables() -> [(pid: Int32, path: String)] {
        // PROC_PIDPATHINFO_MAXSIZE; the macro does not import into Swift.
        var buffer = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        return CodexProcessProbe.allPIDs().compactMap { pid in
            let length = buffer.withUnsafeMutableBytes { proc_pidpath(pid, $0.baseAddress, UInt32($0.count)) }
            guard length > 0, let path = String(bytes: buffer.prefix(Int(length)), encoding: .utf8) else { return nil }
            return (pid: pid, path: path)
        }
    }
    #endif

    private static func sanitizedRecentLogLines() -> [String] {
        LogFileSink.shared
            .recentDiagnosticLines(maxLines: recentLogLineCount, maxLineLength: maxLogLineLength)
    }
}
