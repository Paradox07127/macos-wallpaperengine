#if !LITE_BUILD
import AppKit
import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import os
import Testing

@Suite("AF-14: monitor sampler ownership characterization", .serialized)
struct MonitorSamplerOwnershipCharacterizationTests {
    @Test("menu and settings references share one task and balance independently")
    func visibleReferenceLifecycle() {
        var counter = MonitoringReferenceCounter()

        #expect(counter.count == 0)
        let menuStarted = counter.start()
        #expect(menuStarted)
        #expect(counter.count == 1)
        let settingsStarted = counter.start()
        #expect(!settingsStarted)
        #expect(counter.count == 2)
        let firstStopped = counter.stop()
        #expect(!firstStopped)
        #expect(counter.count == 1)
        let lastStopped = counter.stop()
        #expect(lastStopped)
        #expect(counter.count == 0)
        let extraStopped = counter.stop()
        #expect(!extraStopped)

        let restarted = counter.start()
        #expect(restarted)
        let restartedAgain = counter.start()
        #expect(!restartedAgain)
        let didReset = counter.reset()
        #expect(didReset)
        #expect(counter.count == 0)
        let stoppedAfterReset = counter.stop()
        #expect(!stoppedAfterReset)
        let resetAfterReset = counter.reset()
        #expect(!resetAfterReset)
    }

    @Test("v2 unions every lease's demand into one system concern set")
    func monitorV2DemandUnion() {
        var wallpaper = MonitorRuntimeOptions(system: true)
        wallpaper.activeWidgetKinds = [.cpu, .gpu]
        wallpaper.gpuSampleSeconds = 6

        var overlay = MonitorRuntimeOptions(system: true)
        overlay.activeWidgetKinds = [.memory, .network]
        overlay.gpuSampleSeconds = 2

        var agentsOnly = MonitorRuntimeOptions(system: false)
        agentsOnly.agents = true

        let merged = Runtime.merged([wallpaper, overlay, agentsOnly])
        #expect(merged?.system == true)
        #expect(merged?.agents == true)
        #expect(merged?.activeWidgetKinds == [.cpu, .gpu, .memory, .network])
        #expect(merged?.gpuSampleSeconds == 2)

        let gates = Runtime.systemOptions(for: merged?.activeWidgetKinds ?? [])
        #expect(gates.gpu)
        #expect(gates.topProcesses)
        #expect(gates.sensors)
        #expect(!gates.ane)
        #expect(!gates.accessories)
        #expect(!gates.processIO)
    }

}

#endif
