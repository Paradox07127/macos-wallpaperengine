@testable import LiveWallpaper
import LiveWallpaperCore
import SwiftUI
import XCTest

final class CPUWidgetTests: XCTestCase {
    func testCoreGroupLoadsHandlesTopologyDrift() {
        let perCore = [0.1, 0.2, 0.3, 0.4, 0.5]
        let info = MonitorCPUInfo(
            deviceName: nil, coreCount: 4,
            coreGroups: [MonitorCPUCoreGroup(name: "Super", physicalCount: 4)]
        )
        let groups = CPUWidgetView.coreGroupLoads(perCore: perCore, cpuInfo: info)
        XCTAssertEqual(groups?.count, 2)
        XCTAssertEqual(groups?[0].loads.count, 4)
        XCTAssertEqual(groups?[1].name, "CPU")
        XCTAssertEqual(groups?[1].loads, [0.5])
    }

    func testThirtySixCoreTopologySlicesAndWrapsPerCluster() {
        let perCore = (0 ..< 36).map { Double($0) / 36 }
        let info = MonitorCPUInfo(
            deviceName: "Apple M5 Ultra",
            coreCount: 36,
            coreGroups: [
                MonitorCPUCoreGroup(name: "Efficiency", physicalCount: 12),
                MonitorCPUCoreGroup(name: "Performance", physicalCount: 24),
            ]
        )
        let groups = CPUWidgetView.coreGroupLoads(perCore: perCore, cpuInfo: info)
        XCTAssertEqual(groups?.map(\.loads.count), [12, 24])
        XCTAssertEqual(CPUWidgetView.coreCountText(groups ?? []), "36")

        let rows = (groups ?? []).map {
            CPUWidgetView.coreStripRows(coreCount: $0.loads.count, cap: CPUWidgetView.tallCoreCellsPerRow)
        }
        XCTAssertEqual(rows, [1, 2])
    }
}
