import Foundation
import Testing
import LiveWallpaperCore
@testable import LiveWallpaper

@Suite("Monitor history placeholder handling")
@MainActor
struct MonitorHistoryPlaceholderTests {
    @Test("One absent GPU sub-reading leaves its siblings at the same time position")
    func gpuSubReadingsStayIndependent() {
        let store = MonitorHistoryStore()
        var first = Self.provenanced(at: 100, cpuTotal: 0.1, cpuAvailable: true)
        first.system?.gpuSampledAt = 100
        first.system?.gpuUsage = 0.6
        first.system?.gpuTilerUtil = 0.3
        store.ingest(first)

        var second = Self.provenanced(at: 106, cpuTotal: 0.1, cpuAvailable: true)
        second.system?.gpuSampledAt = 106
        second.system?.gpuRendererUtil = 0.45
        store.ingest(second)

        #expect(store.current.gpuSampleTimes == [100, 106])
        #expect(store.current.gpuDevice == [0.6, nil])
        #expect(store.current.gpuRenderer == [nil, 0.45])
        #expect(store.current.gpuTiler == [0.3, nil])
    }

    /// Provenance-carrying frame: `metricSamples` is how a snapshot says a group produced
    /// no reading.
    private static func provenanced(
        at time: Double, cpuTotal: Double, cpuAvailable: Bool
    ) -> MonitorSnapshot {
        var system = MonitorSystemSnapshot()
        system.cpuTotal = cpuTotal
        system.sampledAt = time
        system.metricSamples = [
            "cpu": MonitorMetricSample(available: cpuAvailable, sampledAt: time, interval: 1),
        ]
        var snapshot = MonitorSnapshot()
        snapshot.timestamp = time
        snapshot.system = system
        return snapshot
    }

    private static func snapshot(cpuTotal: Double) -> MonitorSnapshot {
        var snapshot = MonitorSnapshot()
        snapshot.timestamp = Date().timeIntervalSince1970
        snapshot.system = MonitorSystemSnapshot(
            cpuTotal: cpuTotal,
            cpuUser: 0,
            cpuSystem: 0,
            perCore: nil,
            memUsedBytes: 0,
            memTotalBytes: 0,
            memPressure: "normal",
            swapUsedBytes: nil,
            gpuUsage: nil,
            thermalState: "nominal"
        )
        return snapshot
    }

    @Test("Resetting clears a series built from unsampled placeholders")
    func resetClearsPlaceholderSeries() {
        let store = MonitorHistoryStore(capacity: 120)

        // Times must be strictly increasing and non-zero: `ingest` treats 0 as absent and drops
        // a sample that does not advance the clock, and without a measurement time an unchanged
        // reading is a republish, not a sample.
        for index in 1...10 {
            var placeholder = Self.snapshot(cpuTotal: 0)
            placeholder.timestamp = Double(index)
            placeholder.system?.sampledAt = Double(index)
            store.ingest(placeholder)
        }
        #expect(store.current.cpuTotal.count == 10)
        #expect(store.current.cpuTotal.allSatisfy { $0 == 0 })

        store.reset()

        #expect(store.current.cpuTotal.isEmpty)
        #expect(store.current.sampleTimes.isEmpty)
    }
}

@Suite("Monitor history sharing across displays")
@MainActor
struct MonitorHistorySharingTests {
    private static func snapshot(at time: Double, cpuTotal: Double) -> MonitorSnapshot {
        var snapshot = MonitorSnapshot()
        snapshot.timestamp = time
        var system = MonitorSystemSnapshot()
        system.cpuTotal = cpuTotal
        snapshot.system = system
        return snapshot
    }

    @Test("a display fed nothing still sees the history the others accumulated")
    func hiddenDisplayKeepsUpThroughTheSharedStore() {
        let shared = MonitorHistoryStore()
        let visible = DataModel(historyStore: shared)
        let hidden = DataModel(historyStore: shared)

        for step in 0..<5 {
            visible.update(Self.snapshot(at: 1_000 + Double(step), cpuTotal: 0.1 * Double(step)))
        }

        #expect(visible.historyStore.current.cpuTotal.count == 5)
        #expect(hidden.historyStore.current.cpuTotal == visible.historyStore.current.cpuTotal)
    }

    @Test("the same snapshot ingested by every host is recorded once")
    func repeatedIngestOfOneSnapshotIsIdempotent() {
        let shared = MonitorHistoryStore()
        let a = DataModel(historyStore: shared)
        let b = DataModel(historyStore: shared)
        let c = DataModel(historyStore: shared)

        let frame = Self.snapshot(at: 1_000, cpuTotal: 0.42)
        a.update(frame)
        b.update(frame)
        c.update(frame)

        #expect(shared.current.sampleTimes == [1_000])
        #expect(shared.current.cpuTotal == [0.42])
    }
}
