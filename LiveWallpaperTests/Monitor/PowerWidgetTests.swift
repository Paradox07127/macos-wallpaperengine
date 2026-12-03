import AppKit
import Foundation
@testable import LiveWallpaper
import Testing

@Suite("Monitor power widget")
struct PowerWidgetTests {
    private func system(_ mutate: (inout MonitorSystemSnapshot) -> Void) -> MonitorSystemSnapshot {
        var s = MonitorSystemSnapshot()
        mutate(&s)
        return s
    }

    @Test("No source or battery level must not imply AC")
    func desktopHasNoFakePercent() {
        let m = MonitorPowerModel(system: system { $0.batteryLevel = nil; $0.powerSource = nil })
        #expect(m.hasBattery == false)
        #expect(m.level == nil)
        #expect(m.status == "Readings unavailable")
        #expect(m.sourceReadout == Design.noData)
    }
}
