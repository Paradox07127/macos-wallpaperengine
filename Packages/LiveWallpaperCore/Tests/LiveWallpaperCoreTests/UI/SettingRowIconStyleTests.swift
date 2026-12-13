import AppKit
@testable import LiveWallpaperCore
import SwiftUI
import Testing

@Suite("Setting row icon styles")
@MainActor
struct SettingRowIconStyleTests {
    private func fittingWidth(_ style: SettingRowIconStyle) -> CGFloat {
        let row = SettingRow(icon: "gear", iconColor: .indigo, verbatimTitle: "Title") {
            Text(verbatim: "Value")
        }
        .environment(\.settingRowIconStyle, style)
        return NSHostingView(rootView: row).fittingSize.width
    }

    @Test("Color is the default style")
    func colorIsTheDefault() {
        #expect(EnvironmentValues().settingRowIconStyle == .color)
    }

    @Test("Monochrome keeps the icon slot so titles stay in one column")
    func monochromeKeepsTheIconSlot() {
        #expect(fittingWidth(.monochrome) == fittingWidth(.color))
    }

    @Test("Hidden drops the icon slot and its spacing")
    func hiddenDropsTheIconSlot() {
        let slot = 24 + DesignTokens.Spacing.sm
        #expect(abs(fittingWidth(.color) - fittingWidth(.hidden) - slot) < 0.5)
    }
}
