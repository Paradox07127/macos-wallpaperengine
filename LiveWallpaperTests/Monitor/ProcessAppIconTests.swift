import AppKit
@testable import LiveWallpaper
import LiveWallpaperCore
import SwiftUI
import Testing

@MainActor @Suite("Process application icons")
struct ProcessAppIconTests {
    @Test("Repeated redraws reuse icons and negative lookups; unidentified rows do no lookup")
    func cacheBoundsLookups() {
        var lookups = 0
        let icon = NSImage(size: NSSize(width: 16, height: 16))
        let cache = ProcessAppIconCache { bundleID in
            lookups += 1
            return bundleID == "fixture.app" ? icon : nil
        }
        for _ in 0 ..< 20 {
            #expect(cache.icon(bundleID: "fixture.app") === icon)
            #expect(cache.icon(bundleID: "fixture.missing") == nil)
            #expect(cache.icon(bundleID: nil) == nil)
        }
        #expect(lookups == 2)
    }
}
