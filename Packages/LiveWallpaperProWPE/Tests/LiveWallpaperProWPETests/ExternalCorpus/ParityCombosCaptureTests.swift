import Foundation
@testable import LiveWallpaperProWPE
import XCTest

final class ParityCombosCaptureTests: XCTestCase {
    func testEveryCapture() throws {
        let directory = try CorpusFixtures.url("WPE_HLSL_CAPTURE_DIR")
        let fixture = try ParityCombosCaptureFixture(root: directory)
        var matched = 0
        var mismatches: [String] = []
        for input in fixture.inputs {
            let result = input.resolve()
            if result == input.expected {
                matched += 1
            } else {
                mismatches.append("n=\(input.entry.n) \(input.entry.name)\nexpected: \(input.expected)\nactual: \(result)")
            }
        }
        XCTAssertEqual(fixture.inputs.count, 145)
        XCTAssertEqual(matched, 145, mismatches.prefix(3).joined(separator: "\n"))
    }
}
