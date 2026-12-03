import Foundation
import SwiftParser
import SwiftSyntax

struct Comment: Encodable {
    let line: Int
    let text: String
}

let input = FileHandle.standardInput.readDataToEndOfFile()
guard let source = String(data: input, encoding: .utf8) else { throw CocoaError(.fileReadInapplicableStringEncoding) }
let tree = Parser.parse(source: source)
let locations = SourceLocationConverter(fileName: "", tree: tree)
var comments: [Comment] = []
for token in tree.tokens(viewMode: .sourceAccurate) {
    for (trivia, start) in [(token.leadingTrivia, token.position), (token.trailingTrivia, token.endPositionBeforeTrailingTrivia)] {
        var position = start
        for piece in trivia {
            switch piece {
            case let .lineComment(text), let .blockComment(text), let .docLineComment(text), let .docBlockComment(text):
                comments.append(Comment(line: locations.location(for: position).line, text: text))
            default:
                break
            }
            position = position.advanced(by: piece.sourceLength.utf8Length)
        }
    }
}

try FileHandle.standardOutput.write(JSONEncoder().encode(comments))
