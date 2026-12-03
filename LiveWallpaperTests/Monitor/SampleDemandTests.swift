import Testing
import Foundation
import LiveWallpaperCore
import os
@testable import LiveWallpaper

@Suite("Monitor sample demand")
struct SampleDemandTests {
    private actor MockSink: MonitorSnapshotSink {
        private(set) var lastSystem: MonitorSystemSnapshot?
        private(set) var systemUpdateCount = 0

        func updateSystem(_ snapshot: MonitorSystemSnapshot) async {
            lastSystem = snapshot
            systemUpdateCount += 1
        }
        func updateAgents(sourceID: String, sessions: [MonitorAgentSessionState]) async {}
        func updateHealth(_ health: MonitorSourceHealth) async {}
        func updateNowPlaying(_ state: MonitorNowPlayingState?) async {}

        func system() -> MonitorSystemSnapshot? { lastSystem }
        func count() -> Int { systemUpdateCount }
    }

    private func firstSnapshot(
        options: SystemMetricsSource.Options,
        loadAverageSampler: @escaping @Sendable () -> [Double]? = { [1.0, 1.0, 1.0] }
    ) async -> MonitorSystemSnapshot? {
        let sink = MockSink()
        let source = SystemMetricsSource(
            options: options,
            interval: 60,
            loadAverageSampler: loadAverageSampler
        )
        await source.start(sink: sink)
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if await sink.count() >= 1 { break }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        await source.stop()
        return await sink.system()
    }

    // MARK: - The probe itself must not run (injectable-seam proof)

    @Test("No CPU widget on the board: the load-average sampler is never invoked", .timeLimit(.minutes(1)))
    func noCPUWidgetSkipsLoadSampler() async {
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let snapshot = await firstSnapshot(
            options: Runtime.systemOptions(for: [.network]),
            loadAverageSampler: {
                calls.withLock { $0 += 1 }
                return [9.0, 9.0, 9.0]
            }
        )
        #expect(snapshot != nil)
        #expect(calls.withLock { $0 } == 0)
        #expect(snapshot?.loadAverage1 == nil)
        #expect(snapshot?.cpuLoadAvg == nil)
    }

    @Test("A network widget starts the path monitor (control)", .timeLimit(.minutes(1)))
    func networkWidgetStartsPathMonitor() async {
        let sink = MockSink()
        let source = SystemMetricsSource(
            options: Runtime.systemOptions(for: [.network]),
            interval: 60,
            loadAverageSampler: { nil }
        )
        await source.start(sink: sink)
        #if DEBUG
        #expect(source.debugNetPathStarted == true)
        #endif
        await source.stop()
    }

    @Test("Base groups union across kinds")
    func baseGroupsUnionAcrossKinds() {
        let opts = Runtime.systemOptions(for: [.cpu, .network, .power])
        #expect(opts.cpu && opts.network && opts.power)
        #expect(!opts.memory && !opts.disk)
    }

}
