import Foundation

enum WPEPropertyMarkdown {
    private enum Token {
        case literal(String)
        case link(String, URL)
    }

    private static let placeholderOpen: Character = "\u{1}"
    private static let placeholderClose: Character = "\u{2}"
    private static let markers: [Character: InlinePresentationIntent] = [
        "\u{E000}": .stronglyEmphasized, "\u{E001}": .stronglyEmphasized,
        "\u{E002}": .emphasized, "\u{E003}": .emphasized,
        "\u{E004}": .strikethrough, "\u{E005}": .strikethrough,
    ]

    static func attributedString(_ source: String) -> AttributedString {
        var tokens: [Token] = []
        func placeholder(_ token: Token) -> String {
            tokens.append(token)
            return "\(placeholderOpen)\(tokens.count - 1)\(placeholderClose)"
        }

        var text = replacing(#"\\([\\*~\[\]()])"#, in: source) { groups in placeholder(.literal(groups[1])) }
        text = replacing(#"\[([^\]\r\n]+)\]\(([^)\r\n]+)\)"#, in: text) { groups in
            guard let url = WallpaperEngineProjectPropertySchema.validatedLink(groups[2]) else { return groups[0] }
            return placeholder(.link(resolvingLiterals(groups[1], tokens: tokens), url))
        }
        text = text
            .replacingOccurrences(of: #"\*\*([^*\r\n]+)\*\*"#, with: "\u{E000}$1\u{E001}", options: .regularExpression)
            .replacingOccurrences(of: #"\*([^*\r\n]+)\*"#, with: "\u{E002}$1\u{E003}", options: .regularExpression)
            .replacingOccurrences(of: #"~~([^~\r\n]+)~~"#, with: "\u{E004}$1\u{E005}", options: .regularExpression)
            .replacingOccurrences(of: #"\r\n|\r"#, with: "\n", options: .regularExpression)

        var result = AttributedString()
        var intent: InlinePresentationIntent = []
        var pending = ""
        func append(_ string: String, link: URL? = nil) {
            var run = AttributedString(string)
            if !intent.isEmpty { run.inlinePresentationIntent = intent }
            run.link = link
            result += run
        }
        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            if let marker = markers[character] {
                append(pending)
                pending = ""
                intent.formSymmetricDifference(marker)
            } else if character == placeholderOpen, let close = text[index...].firstIndex(of: placeholderClose),
                      let tokenIndex = Int(text[text.index(after: index) ..< close]), tokens.indices.contains(tokenIndex) {
                append(pending)
                pending = ""
                switch tokens[tokenIndex] {
                case let .literal(string): append(string)
                case let .link(label, url): append(label, link: url)
                }
                index = text.index(after: close)
                continue
            } else {
                pending.append(character)
            }
            index = text.index(after: index)
        }
        append(pending)
        return result
    }

    private static func resolvingLiterals(_ text: String, tokens: [Token]) -> String {
        replacing(#"\u0001(\d+)\u0002"#, in: text) { groups in
            guard let index = Int(groups[1]), case let .literal(string) = tokens[index] else { return groups[0] }
            return string
        }
    }

    private static func replacing(_ pattern: String, in text: String, with transform: ([String]) -> String) -> String {
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return text }
        var output = ""
        var cursor = text.startIndex
        for match in expression.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range, in: text) else { continue }
            let groups = (0 ..< match.numberOfRanges).map { group in
                Range(match.range(at: group), in: text).map { String(text[$0]) } ?? ""
            }
            output += text[cursor ..< range.lowerBound]
            output += transform(groups)
            cursor = range.upperBound
        }
        output += text[cursor...]
        return output
    }
}
