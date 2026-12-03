import Foundation
@testable import LiveWallpaper
import Testing

@Suite("MonitorTokenTotals: saturating add")
struct MonitorTokenTotalsTests {
    @Test("Near-Int.max totals add without trapping and cap at Int.max")
    func addingNearIntMaxSaturatesInsteadOfTrapping() {
        let lhs = MonitorTokenTotals(
            input: Int.max - 1, output: Int.max - 1,
            cacheRead: Int.max - 1, cacheWrite: Int.max - 1
        )
        let rhs = MonitorTokenTotals(input: 2, output: 2, cacheRead: 2, cacheWrite: 2)

        let sum = lhs + rhs

        #expect(sum.input == Int.max)
        #expect(sum.output == Int.max)
        #expect(sum.cacheRead == Int.max)
        #expect(sum.cacheWrite == Int.max)
    }
}
