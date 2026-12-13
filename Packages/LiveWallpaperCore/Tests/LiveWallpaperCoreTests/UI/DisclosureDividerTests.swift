import AppKit
@testable import LiveWallpaperCore
import SwiftUI
import Testing

@Suite("Disclosure controls")
struct DisclosureDividerTests {
    @MainActor
    @Test("The show more control is at least as tall as the minimum hit region")
    func hitRegionMeetsTheMinimumHeight() {
        let divider = DisclosureDivider(Text(verbatim: "Show more"), isExpanded: .constant(false))
        let host = NSHostingView(rootView: divider.frame(width: 300).fixedSize(horizontal: false, vertical: true))
        #expect(host.fittingSize.height >= 28)
    }

    @MainActor
    @Test("A collapsed section's header is at least as tall as the minimum hit region")
    func sectionHeaderMeetsTheMinimumHeight() {
        let section = CollapsibleSection(title: "Section", systemImage: "gear", isExpanded: .constant(false)) {
            EmptyView()
        }
        let host = NSHostingView(rootView: section.frame(width: 300).fixedSize(horizontal: false, vertical: true))
        #expect(host.fittingSize.height >= 28)
    }
}
