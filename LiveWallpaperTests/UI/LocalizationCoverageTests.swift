import Foundation
@testable import LiveWallpaper
import SwiftUI
import Testing

@Suite("Localization coverage")
struct LocalizationCoverageTests {
    private static let requiredLocales = ["zh-Hans", "zh-Hant", "ja", "es", "de", "fr", "ko", "pt-BR"]

    @Test("String catalogs include supported localizations for every entry")
    func catalogsIncludeSupportedTranslations() throws {
        for catalogName in StringCatalog.paths.keys.sorted() {
            let catalog = try StringCatalog.load(named: catalogName)
            for locale in Self.requiredLocales {
                let missing = catalog.keysMissingLocalization(locale)

                #expect(
                    missing.isEmpty,
                    "\(catalogName) is missing \(locale) translations for: \(missing.prefix(20).joined(separator: ", "))"
                )
            }
        }
    }

    /// Catalog keys are shared by text, not by feature — a "Weather location status"
    /// comment does not make the key weather-only.
    @Test("Literal localization keys used in source still exist in the catalog")
    func literalLocalizationKeysExistInCatalog() throws {
        let catalog = try StringCatalog.load(named: "Localizable.xcstrings")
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
        let catalog = try StringCatalog.load(named: "Localizable.xcstrings")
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

    @Test("Supported translations preserve string format placeholders")
    func supportedTranslationsPreservePlaceholders() throws {
        for catalogName in StringCatalog.paths.keys.sorted() {
            let catalog = try StringCatalog.load(named: catalogName)
            // English too: each of its plural forms has to consume the same arguments.
            for locale in [catalog.sourceLanguage] + Self.requiredLocales {
                let mismatches = catalog.placeholderMismatches(for: locale)

                #expect(
                    mismatches.isEmpty,
                    "\(catalogName) has \(locale) placeholder mismatches: \(mismatches.prefix(20).joined(separator: "; "))"
                )
            }
        }
    }

    @Test("English and Spanish vary by plural together, and an English plural has every form written")
    func pluralKeysVaryInEnglishAndSpanish() throws {
        let catalog = try StringCatalog.load(named: "Localizable.xcstrings")
        let plural = catalog.pluralKeys
        #expect(!plural.isEmpty, "No key varies by plural — the catalog decode stopped seeing variations")

        for locale in ["de", "fr", "pt-BR"] {
            let flat = plural.filter { catalog.strings[$0]?.localizations?[locale]?.variesByPlural != true }
            #expect(flat.isEmpty, "\(locale) lost plural variants: \(flat)")
        }
        let english = plural.filter { catalog.strings[$0]?.localizations?[catalog.sourceLanguage]?.isComplete(for: catalog.sourceLanguage) != true }
        let oneForm = catalog.pluralMismatches
        #expect(english.isEmpty, "English plural with a form missing, blank or never used: \(english.prefix(20).joined(separator: ", "))")
        #expect(oneForm.isEmpty, "Only one of English and Spanish varies by plural; the bracketed one reads \"1 fondos\": \(oneForm.prefix(20).joined(separator: ", "))")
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
    let sourceLanguage: String
    let strings: [String: Entry]

    /// Decoded once per test process; every test here reads the same value.
    static let paths = [
        "Localizable.xcstrings": "LiveWallpaper/Resources/Localizable.xcstrings",
        "InfoPlist.xcstrings": "LiveWallpaper/Resources/InfoPlist.xcstrings",
        "Lite/InfoPlist.xcstrings": "LiveWallpaper/Resources/Lite/InfoPlist.xcstrings",
        "AppStore/InfoPlist.xcstrings": "LiveWallpaper/Resources/AppStore/InfoPlist.xcstrings",
        "Provider/Localizable.xcstrings": "SystemWallpaperProvider/Localizable.xcstrings",
    ]
    private static let decoded = Dictionary(uniqueKeysWithValues: paths.map { name, path in
        (name, Result { try JSONDecoder().decode(StringCatalog.self, from: RepositoryRoot.data(path)) })
    })

    static func load(named name: String) throws -> StringCatalog {
        guard let catalog = decoded[name] else { throw CocoaError(.fileReadNoSuchFile) }
        return try catalog.get()
    }

    func keysMissingLocalization(_ locale: String) -> [String] {
        strings.keys.sorted().filter { key in
            // The empty key is an extraction artifact of `Picker("", …)`-style calls and has
            // nothing to translate; Xcode re-adds it on every catalog re-save.
            guard !key.isEmpty else { return false }
            // `shouldTranslate: false` marks deliberately unlocalized entries
            // (brand names like CFBundleDisplayName: the per-SKU Info.plist value
            // must stand, and any catalog override would leak across SKUs).
            guard strings[key]?.shouldTranslate != false else { return false }
            guard let localization = strings[key]?.localizations?[locale] else {
                return true
            }
            return !localization.isComplete(for: locale)
        }
    }

    var pluralKeys: [String] {
        strings.keys.sorted().filter { strings[$0]?.localizations?[sourceLanguage]?.variesByPlural == true }
    }

    /// "key [language]" for each key where only one of English and Spanish varies by plural; the
    /// bracket names the language left with one form. A missing `en` counts as one form: the key.
    var pluralMismatches: [String] {
        strings.keys.sorted().compactMap { key in
            let english = strings[key]?.localizations?[sourceLanguage]?.variesByPlural == true
            let spanish = strings[key]?.localizations?["es"]?.variesByPlural == true
            return english == spanish ? nil : "\(key) [\(english ? "es" : sourceLanguage)]"
        }
    }

    func placeholderMismatches(for locale: String) -> [String] {
        strings.keys.sorted().compactMap { key in
            let sourceValue = strings[key]?.localizations?[sourceLanguage]?.otherText ?? key
            let sourcePlaceholders = Self.placeholders(in: sourceValue)
            let texts = strings[key]?.localizations?[locale]?.texts ?? [:]
            guard let drifted = texts.keys.sorted(by: { $0.joined() < $1.joined() })
                .compactMap({ texts[$0] })
                .first(where: { !Self.placeholdersMatch(sourcePlaceholders, Self.placeholders(in: $0)) }) else {
                return nil
            }

            return "\(key) expected \(sourcePlaceholders) but found \(Self.placeholders(in: drifted))"
        }
    }

    private static let placeholderExpression = try? NSRegularExpression(
        pattern: #"%(?:(\d+)\$)?[+\- #0]*(?:\d+|\*)?(?:\.(?:\d+|\*))?(?:hh|ll|[hlLzjtq])?[diuoxXfFeEgGaAcCsSp@]"#
    )

    private static func placeholders(in value: String) -> [String] {
        let range = NSRange(value.startIndex..<value.endIndex, in: value)
        return placeholderExpression?.matches(in: value, range: range).compactMap { match in
            Range(match.range, in: value).map { String(value[$0]) }
        } ?? []
    }

    private static func placeholdersMatch(_ source: [String], _ localized: [String]) -> Bool {
        func positioned(_ values: [String]) -> [String] {
            values.enumerated().map { index, value in
                if value.range(of: #"%\d+\$"#, options: .regularExpression) != nil {
                    return value
                }
                return "%\(index + 1)$" + value.dropFirst()
            }.sorted()
        }
        return positioned(source) == positioned(localized)
    }

    struct Entry: Decodable {
        let localizations: [String: Localization]?
        let shouldTranslate: Bool?
    }

    /// CLDR plural categories a language cannot do without; a missing `many` in es falls back to `other`.
    static let pluralCategories = ["en": ["one", "other"], "es": ["one", "other"],
                                   "de": ["one", "other"], "fr": ["one", "other"],
                                   "pt-BR": ["one", "other"], "ko": ["other"]]

    struct Localization: Decodable {
        let stringUnit: StringUnit?
        let variations: Variations?
        let substitutions: [String: Substitution]?

        var variesByPlural: Bool {
            variations?.plural != nil || !(substitutions ?? [:]).isEmpty
        }

        /// Each finished text by the plural categories chosen: a plural's variants, or the value with
        /// every `%#@name@` filled by each variant of that substitution, `%arg` becoming the argument.
        var texts: [[String]: String] {
            if let plural = variations?.plural {
                return plural.reduce(into: [:]) { texts, variant in
                    if let value = variant.value.stringUnit?.value {
                        texts[[variant.key]] = value
                    }
                }
            }
            guard let value = stringUnit?.value else { return [:] }
            return (substitutions ?? [:]).reduce([[]: value]) { texts, substitution in
                texts.reduce(into: [:]) { filled, text in
                    for (category, variant) in substitution.value.variations?.plural ?? [:] {
                        guard let option = variant.stringUnit?.value else { continue }
                        filled[text.key + [category]] = StringCatalog.fill(
                            text.value, substitution: substitution.key, with: option,
                            specifier: substitution.value.formatSpecifier ?? ""
                        )
                    }
                }
            }
        }

        var otherText: String? {
            texts.first { $0.key.allSatisfy { $0 == "other" } }?.value
        }

        /// Substitutions no `%#@name@` in the value names: their plural forms are never shown.
        var unusedSubstitutions: [String] {
            let value = stringUnit?.value ?? ""
            return (substitutions ?? [:]).keys.sorted().filter { name in
                value.range(of: #"%(\d+\$)?#@"# + NSRegularExpression.escapedPattern(for: name) + "@", options: .regularExpression) == nil
            }
        }

        /// Every text written, each plural carrying every category `locale` needs, and every substitution used.
        func isComplete(for locale: String) -> Bool {
            if variations != nil, variations?.plural == nil {
                return false
            }
            guard variations != nil || stringUnit?.value.isEmpty == false else { return false }
            guard unusedSubstitutions.isEmpty else { return false }
            let required = StringCatalog.pluralCategories[locale] ?? ["other"]
            let plurals = [variations?.plural].compactMap(\.self) + (substitutions ?? [:]).values.map { $0.variations?.plural ?? [:] }
            return plurals.allSatisfy { plural in
                required.allSatisfy { plural[$0] != nil } && plural.values.allSatisfy { $0.stringUnit?.value.isEmpty == false }
            }
        }
    }

    struct Variations: Decodable {
        let plural: [String: Variant]?
    }

    struct Variant: Decodable {
        let stringUnit: StringUnit?
    }

    struct Substitution: Decodable {
        let formatSpecifier: String?
        let variations: Variations?
    }

    struct StringUnit: Decodable {
        let state: String?
        let value: String
    }

    static func fill(_ text: String, substitution name: String, with option: String, specifier: String) -> String {
        let pattern = #"%(\d+\$)?#@"# + NSRegularExpression.escapedPattern(for: name) + "@"
        guard let token = try? NSRegularExpression(pattern: pattern) else { return text }
        var filled = text
        for match in token.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            guard let range = Range(match.range, in: filled) else { continue }
            let position = Range(match.range(at: 1), in: text).map { String(text[$0]) } ?? ""
            filled.replaceSubrange(range, with: option.replacingOccurrences(of: "%arg", with: "%" + position + specifier))
        }
        return filled
    }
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
