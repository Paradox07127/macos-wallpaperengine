@testable import LiveWallpaper
import LiveWallpaperCore
import SwiftUI
import Testing

@MainActor
@Suite("Video preload switch")
struct VideoPreloadToggleTests {
    @MainActor
    private final class BudgetBox {
        var bytes: Int

        init(_ bytes: Int) {
            self.bytes = bytes
        }

        var binding: Binding<Int> {
            Binding(get: { self.bytes }, set: { self.bytes = $0 })
        }
    }

    @Test("Switching preload off and on again restores the budget it had")
    func reenablingRestoresPreviousBudget() {
        let budget = 1024 * 1024 * 1024
        let box = BudgetBox(budget)
        let toggle = VideoPreloadToggle.binding(bytesPerScreen: box.binding, commit: {})

        toggle.wrappedValue = false
        #expect(box.bytes == 0)
        #expect(!toggle.wrappedValue)

        toggle.wrappedValue = true
        #expect(box.bytes == budget)
    }
}
