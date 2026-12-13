import CoreGraphics
@testable import LiveWallpaper
import LiveWallpaperCore
import Testing

@MainActor
@Suite("Top bar budget")
struct TopBarBudgetTests {
    @Test("The guide group counts once at its measured width, with no gap for page controls the page does not have")
    func guideGroupWithoutPageControls() {
        let layout = TopBarBudget.layout(windowWidth: 1200, pillWidth: 300, capsuleWidth: 0, statusWidth: 100, guideWidth: 64)
        let gap: CGFloat = DesignTokens.EditDesk.Spacing.s12
        let gutter: CGFloat = DesignTokens.Spacing.lg
        let clusterX: CGFloat = 1200 - gutter - (64 + gap + 100)
        let statusRoom: CGFloat = 1200 / 2 - 300 / 2 - gutter - gap - 64 - gap
        #expect(layout.clusterX == clusterX)
        #expect(layout.maximumStatusWidth == statusRoom)
    }
}
