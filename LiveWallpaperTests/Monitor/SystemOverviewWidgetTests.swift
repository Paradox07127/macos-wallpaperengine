import AppKit
@testable import LiveWallpaper
import LiveWallpaperCore
import SwiftUI
import XCTest

@MainActor
final class SystemOverviewWidgetTests: XCTestCase {
    private func context(size: MonitorWidgetSize = .large) -> MonitorWidgetContext {
        let fixture = MonitorBoardPreviewFixture.sample()
        return MonitorWidgetContext(
            snapshot: fixture.snapshot, history: fixture.history,
            placement: MonitorWidgetPlacement(kind: .systemOverview, size: size),
            isEditing: false, reduceMotion: true, now: fixture.capturedAt
        )
    }

    func testOneOverviewSamplesSixGroupsWithoutProcessOrAccessoryScans() {
        XCTAssertTrue(MonitorRuntimeOptions.requiresSystemMetrics(for: [.systemOverview]))
        let options = Runtime.systemOptions(for: [.systemOverview])
        XCTAssertTrue(options.cpu && options.memory && options.gpu && options.network && options.disk && options.power)
        XCTAssertFalse(options.topProcesses || options.processIO || options.ane || options.accessories)
        XCTAssertEqual(InteractionModel.defaultSize(for: .systemOverview), .medium)
    }

    func testMissingAndStaleSourcesDoNotBlankHealthyInstruments() {
        var ctx = context()
        ctx.snapshot.system?.metricSamples?["gpu"]?.available = false
        ctx.snapshot.system?.metricSamples?["disk"]?.sampledAt = ctx.now.timeIntervalSince1970 - 120
        // There is deliberately no made-up aggregate metric from the sampler.
        ctx.snapshot.system?.metricSamples?.removeValue(forKey: "systemOverview")
        XCTAssertNil(ctx.readingsNotice)
        let readings = SystemOverviewReadings(context: ctx)
        XCTAssertEqual(readings.cpu, 0.42)
        XCTAssertNotNil(readings.memory)
        XCTAssertNil(readings.gpu)
        XCTAssertNil(readings.diskRead)
        XCTAssertNil(readings.diskWrite)
        XCTAssertEqual(readings.download, 8_400_000)
    }

    func testDesktopPowerAndMissingSnapshotNeverInventBatteryLevel() {
        var ctx = context()
        ctx.snapshot.system?.batteryLevel = nil
        ctx.snapshot.system?.powerSource = "ac"
        let desktop = SystemOverviewReadings(context: ctx)
        XCTAssertNil(desktop.battery)
        XCTAssertEqual(desktop.powerSource, "ac")
        ctx.snapshot.system = nil
        XCTAssertNotNil(ctx.readingsNotice)
        let absent = SystemOverviewReadings(context: ctx)
        XCTAssertNil(absent.cpu)
        XCTAssertNil(absent.memory)
        XCTAssertNil(absent.download)
        XCTAssertNil(absent.battery)
    }
}
