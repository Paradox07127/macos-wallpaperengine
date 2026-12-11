import Foundation
@testable import LiveWallpaper
import SwiftUI
import Testing

@Suite("Localization coverage")
struct LocalizationCoverageTests {
    /// Catalog keys are shared by text, not by feature — a "Weather location status"
    /// comment does not make the key weather-only.
    @Test("Literal localization keys used in source still exist in the catalog")
    func literalLocalizationKeysExistInCatalog() throws {
        let catalog = try StringCatalog.load()
        let scan = try LocalizedLiteralScan.scanRepository()

        #expect(scan.fileCount > 100, "Source sweep collapsed to \(scan.fileCount) files — the key scan is unenforced")
        #expect(scan.keys.count > 500, "Only \(scan.keys.count) literal keys matched — the scan patterns stopped matching")

        let missing = Set(scan.keys.filter { catalog.strings[$0.key] == nil }.map { "\($0.key) (\($0.location))" }).sorted()
        #expect(
            missing.isEmpty,
            "Localizable.xcstrings is missing keys the app still asks for: \(missing.prefix(20).joined(separator: "; "))"
        )
    }

    /// The scan above drops any literal containing a backslash, which silently exempts every
    /// interpolated site — exactly the ones whose catalog key differs from the source text
    /// (`%@`/`%lld` in place of each interpolation).
    @Test("Interpolated localized literals resolve to a catalog key")
    func interpolatedLocalizationKeysExistInCatalog() throws {
        let catalog = try StringCatalog.load()
        let sites = try InterpolatedLiteralScan.scanRepository()

        #expect(sites.count > 30, "Only \(sites.count) interpolated sites matched — the scan stopped matching")
        let keys = Array(catalog.strings.keys)
        let missing = sites
            .filter { site in !keys.contains(where: site.matchesKey) }
            .map { "\($0.literal) (\($0.location))" }
        #expect(
            missing.isEmpty,
            "Localizable.xcstrings has no key for: \(missing.prefix(10).joined(separator: "; "))"
        )
    }
}

private struct SourceFile {
    let path: String
    let text: String
    let scannable: String

    init(path: String, text: String) {
        self.path = path
        self.text = text
        scannable = LocalizedLiteralScan.scannableText(in: text)
    }
}

/// Deliberately blind — under-reporting beats a false alarm. The allowlist stays
/// SwiftUI-only on purpose: `appendingPathComponent("Workshop")` and `contains("error")`
/// also spell a live catalog key, so widening it by name would invent failures.
private enum LocalizedLiteralScan {
    struct Hit: Hashable {
        let key: String
        let location: String
    }


    /// Shipping sources under LiveWallpaper and Packages, read and comment-blanked once per test
    /// process; `path` is repository-relative.
    static let repositorySources = Result {
        try ["LiveWallpaper", "Packages"].flatMap { relativePath in
            // Package test fixtures are free to spell any string they like; only
            // shipping sources owe the catalog a key.
            try RepositoryRoot.swiftFiles(under: relativePath).filter { !$0.path.contains("/Tests/") }.map { url in
                try SourceFile(path: RepositoryRoot.relativePath(of: url), text: String(contentsOf: url, encoding: .utf8))
            }
        }
    }

    static func scanRepository() throws -> (keys: [Hit], fileCount: Int) {
        let sources = try repositorySources.get()
        return (sources.flatMap { keys(inScannable: $0.scannable, path: $0.path) }, sources.count)
    }

    private static func keys(inScannable scannable: String, path: String) -> [Hit] {
        let range = NSRange(scannable.startIndex..<scannable.endIndex, in: scannable)
        return patterns.flatMap { pattern in
            // Matches come in source order, so each hit only counts the newlines since the last one.
            var counted = scannable.startIndex
            var line = 1
            return pattern.matches(in: scannable, range: range).compactMap { match -> Hit? in
                guard let keyRange = Range(match.range(at: 1), in: scannable) else { return nil }
                let key = String(scannable[keyRange])
                guard !key.isEmpty, !key.contains("\\") else { return nil }
                line += scannable[counted ..< keyRange.lowerBound].filter { $0 == "\n" }.count
                counted = keyRange.lowerBound
                return Hit(key: key, location: "\(path):\(line)")
            }
        }
    }

    /// Blanks comments and `#Preview` bodies while keeping one line per line, so reported
    /// line numbers still point at the real call site. A preview is skipped up to its
    /// closing column-zero `}`; truncating would drop every declaration written below it.
    static func scannableText(in source: String) -> String {
        var lines: [String] = []
        var blockCommentDepth = 0
        var insidePreview = false
        for line in source.components(separatedBy: "\n") {
            let (stripped, depth) = strippingComments(line, blockCommentDepth: blockCommentDepth)
            blockCommentDepth = depth
            if insidePreview {
                lines.append("")
                if stripped.hasPrefix("}") { insidePreview = false }
                continue
            }
            if stripped.trimmingCharacters(in: .whitespaces).hasPrefix("#Preview") {
                insidePreview = true
                lines.append("")
                continue
            }
            lines.append(stripped)
        }
        return lines.joined(separator: "\n")
    }

    /// Quote-aware enough that `//` inside a string literal (a URL) is kept and a
    /// trailing `// Text("…")` note is dropped. String state does not carry across
    /// lines, so a `"""` body degrades to over-stripping, never to a false hit.
    private static func strippingComments(_ line: String, blockCommentDepth: Int) -> (String, Int) {
        var depth = blockCommentDepth
        var output = ""
        var insideString = false
        var index = line.startIndex
        while index < line.endIndex {
            let character = line[index]
            let next = line.index(after: index)
            let pair = next < line.endIndex ? String(character) + String(line[next]) : ""
            if depth > 0 {
                if pair == "*/" { depth -= 1; index = line.index(after: next); continue }
                if pair == "/*" { depth += 1; index = line.index(after: next); continue }
                output.append(" ")
                index = next
                continue
            }
            if insideString {
                if character == "\\", next < line.endIndex {
                    output.append(character)
                    output.append(line[next])
                    index = line.index(after: next)
                    continue
                }
                if character == "\"" { insideString = false }
                output.append(character)
                index = next
                continue
            }
            if character == "\"" { insideString = true; output.append(character); index = next; continue }
            if pair == "//" { break }
            if pair == "/*" { depth += 1; index = line.index(after: next); continue }
            output.append(character)
            index = next
        }
        return (output, depth)
    }

    private static let patterns: [NSRegularExpression] = {
        let literal = #""((?:[^"\\\n]|\\.)*)""#
        let initializers = "Text|Button|Label|Toggle|TextField|SecureField|Picker|Section|Menu|Stepper|ProgressView|LocalizedStringKey|LocalizedStringResource"
        let modifiers = "help|alert|confirmationDialog|navigationTitle|accessibilityLabel|accessibilityHint"
        // The `"` in the lookbehind keeps a raw-string source fixture (`#"Text("…")"#`)
        // from reading as a call site.
        return [
            #"(?<![A-Za-z0-9_"])(?:\#(initializers))\(\s*"# + literal,
            #"(?:String\(localized:|\.(?:\#(modifiers))\()\s*"# + literal,
        ].compactMap { try? NSRegularExpression(pattern: $0) }
    }()
}

private struct StringCatalog: Decodable {
    let strings: [String: Entry]

    static func load() throws -> StringCatalog {
        try JSONDecoder().decode(StringCatalog.self, from: RepositoryRoot.data("LiveWallpaper/Resources/Localizable.xcstrings"))
    }

    struct Entry: Decodable {}
}

/// Interpolated `String(localized:)` call sites, matched against catalog keys by
/// their static text: the key writes `%@`/`%lld` where the source writes an
/// interpolation, so only the text between them can be compared.
private enum InterpolatedLiteralScan {
    struct Site {
        let literal: String
        let location: String
        /// The static segments, in order. Two adjacent segments are separated
        /// by exactly one placeholder in the catalog key.
        let segments: [String]

        func matchesKey(_ key: String) -> Bool {
            var remainder = Substring(key)
            for (index, segment) in segments.enumerated() {
                if index == 0 {
                    guard remainder.hasPrefix(segment) else { return false }
                    remainder = remainder.dropFirst(segment.count)
                    continue
                }
                if segment.isEmpty {
                    // Trailing interpolation: whatever is left is the placeholder.
                    guard index == segments.count - 1 else { continue }
                    return !remainder.isEmpty
                }
                guard let found = remainder.range(of: segment) else { return false }
                // A placeholder stands between the segments, so it cannot be empty.
                guard found.lowerBound > remainder.startIndex else { return false }
                remainder = remainder[found.upperBound...]
            }
            return segments.last?.isEmpty == true || remainder.isEmpty
        }
    }

    static func scanRepository() throws -> [Site] {
        try LocalizedLiteralScan.repositorySources.get().flatMap { parse($0.scannable, path: $0.path) }
    }

    private static let pattern = try? NSRegularExpression(
        // `String(` and `localized:` are routinely split across lines.
        pattern: #"String\(\s*localized:\s*"((?:[^"\\\n]|\\.)*)""#
    )

    static func parse(_ source: String, path: String) -> [Site] {
        guard let pattern else { return [] }
        let range = NSRange(source.startIndex..<source.endIndex, in: source)
        return pattern.matches(in: source, range: range).compactMap { match -> Site? in
            guard let literalRange = Range(match.range(at: 1), in: source) else { return nil }
            let literal = String(source[literalRange])
            guard literal.contains("\\(") else { return nil }
            let line = source[source.startIndex..<literalRange.lowerBound].filter { $0 == "\n" }.count + 1
            return Site(
                literal: literal,
                location: "\(path):\(line)",
                segments: staticSegments(of: literal)
            )
        }
    }

    /// Splits on `\(…)`, counting parentheses so a call inside the
    /// interpolation does not end it early, and unescaping the text between.
    private static func staticSegments(of literal: String) -> [String] {
        var segments: [String] = []
        var current = ""
        var index = literal.startIndex
        while index < literal.endIndex {
            if literal[index] == "\\", literal.index(after: index) < literal.endIndex {
                let next = literal[literal.index(after: index)]
                if next == "(" {
                    var depth = 0
                    var cursor = literal.index(after: index)
                    while cursor < literal.endIndex {
                        if literal[cursor] == "(" { depth += 1 }
                        if literal[cursor] == ")" {
                            depth -= 1
                            if depth == 0 { break }
                        }
                        cursor = literal.index(after: cursor)
                    }
                    segments.append(current)
                    current = ""
                    index = cursor < literal.endIndex ? literal.index(after: cursor) : literal.endIndex
                    continue
                }
                current.append(next == "n" ? "\n" : next)
                index = literal.index(index, offsetBy: 2)
                continue
            }
            current.append(literal[index])
            index = literal.index(after: index)
        }
        segments.append(current)
        return segments
    }
}
