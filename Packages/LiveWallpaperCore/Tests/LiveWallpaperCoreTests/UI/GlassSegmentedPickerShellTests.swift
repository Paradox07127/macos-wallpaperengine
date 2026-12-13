import AppKit
@testable import LiveWallpaperCore
import SwiftUI
import Testing

/// The glass backing must not add layout footprint to the navigation control.
@Suite("GlassSegmentedPicker shells")
struct GlassSegmentedPickerShellTests {
    @MainActor
    @Test("The Edit Desk shell is as tall as the toolbar glass groups beside it")
    func editDeskShellMatchesToolbarGroupHeight() {
        let picker = GlassSegmentedPicker(selection: .constant("Wallpaper"), values: ["Wallpaper", "Overlays"], shell: .editDesk) { value, _ in
            Text(verbatim: value)
        }
        let host = NSHostingView(rootView: picker.fixedSize())
        #expect(host.fittingSize.height == GlassToolbarMetrics.height)
    }
}
