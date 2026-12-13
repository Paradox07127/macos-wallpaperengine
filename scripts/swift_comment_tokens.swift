import Foundation
import SwiftParser
import SwiftSyntax

struct Comment: Encodable {
    let line: Int
    let text: String
    let documentsUnsafe: Bool
}

func declaresUnsafe(_ node: Syntax?) -> Bool {
    guard let decl = node else { return false }
    let header = [decl.asProtocol(WithModifiersSyntax.self).map { Syntax($0.modifiers) },
                  decl.asProtocol(DeclGroupSyntax.self)?.inheritanceClause.map { Syntax($0) }]
    let tokens = header.compactMap(\.self).flatMap { $0.tokens(viewMode: .sourceAccurate).map(\.text) }
    let text = tokens.joined(separator: " ")
    return text.contains("nonisolated ( unsafe )") || text.contains("@ unchecked Sendable")
}

func enclosingDeclaration(of token: TokenSyntax) -> Syntax? {
    var node = token.parent
    while let current = node, !current.is(DeclSyntax.self) {
        node = current.parent
    }
    return node
}

let input = FileHandle.standardInput.readDataToEndOfFile()
guard let source = String(data: input, encoding: .utf8) else { throw CocoaError(.fileReadInapplicableStringEncoding) }
let tree = Parser.parse(source: source)
let locations = SourceLocationConverter(fileName: "", tree: tree)
var comments: [Comment] = []
for token in tree.tokens(viewMode: .sourceAccurate) {
    let unsafe = declaresUnsafe(enclosingDeclaration(of: token))
    for (trivia, start, leading) in [(token.leadingTrivia, token.position, true),
                                     (token.trailingTrivia, token.endPositionBeforeTrailingTrivia, false)] {
        var position = start
        for (index, piece) in trivia.enumerated() {
            switch piece {
            case let .lineComment(text), let .blockComment(text), let .docLineComment(text), let .docBlockComment(text):
                var attached = true
                var newlines = 0
                for next in trivia.dropFirst(index + 1) where leading && attached {
                    switch next {
                    case let .newlines(count), let .carriageReturns(count), let .carriageReturnLineFeeds(count): newlines += count
                    case .lineComment, .blockComment, .docLineComment, .docBlockComment: newlines = 0
                    default: break
                    }
                    attached = newlines < 2
                }
                comments.append(Comment(line: locations.location(for: position).line, text: text,
                                        documentsUnsafe: unsafe && attached))
            default:
                break
            }
            position = position.advanced(by: piece.sourceLength.utf8Length)
        }
    }
}

try FileHandle.standardOutput.write(JSONEncoder().encode(comments))
