import Testing
import Foundation
import os
@testable import LiveWallpaper

@Suite("System metrics source")
struct SystemMetricsSourceTests {
    private actor MockSink: MonitorSnapshotSink {
        private(set) var lastSystem: MonitorSystemSnapshot?
        private(set) var systemUpdateCount = 0
        private(set) var lastHealth: MonitorSourceHealth?

        func updateSystem(_ snapshot: MonitorSystemSnapshot) async {
            lastSystem = snapshot
            systemUpdateCount += 1
        }
        func updateAgents(sourceID: String, sessions: [MonitorAgentSessionState]) async {}
        func updateHealth(_ health: MonitorSourceHealth) async { lastHealth = health }
        func updateNowPlaying(_ state: MonitorNowPlayingState?) async {}

        func system() -> MonitorSystemSnapshot? { lastSystem }
        func health() -> MonitorSourceHealth? { lastHealth }
        func count() -> Int { systemUpdateCount }
    }

    /// An undemanded group still carries a placeholder `0`; only `metricSamples`
    /// tells it from an idle disk.
    @Test("An undemanded group is published unavailable and lands in the history as absent",
          .timeLimit(.minutes(1)))
    @MainActor
    func undemandedGroupReachesHistoryAsAbsent() async {
        let sink = MockSink()
        var options = SystemMetricsSource.Options.default
        options.disk = false
        let source = SystemMetricsSource(options: options, interval: 0.5)

        await source.start(sink: sink)
        // Two polls: a CPU rate needs a previous tick, so the very first frame
        // legitimately has no CPU reading either.
        let deadline = Date().addingTimeInterval(3.0)
        while Date() < deadline {
            if await sink.count() >= 2 {
                break
            }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        await source.stop()

        guard let system = await sink.system() else {
            Issue.record("no system snapshot arrived within the timeout")
            return
        }
        #expect(system.diskReadBytesPerSec == 0)
        #expect(system.metricSamples?["disk"]?.available == false)
        #expect(system.metricSamples?["cpu"]?.available == true)

        var snapshot = MonitorSnapshot()
        snapshot.timestamp = system.sampledAt ?? 1
        snapshot.system = system
        let store = MonitorHistoryStore()
        store.ingest(snapshot)

        #expect(store.current.diskRead == [nil])
        #expect(store.current.cpuTotal == [system.cpuTotal])
    }

    @Test("Stopping halts further updates")
    func stopHaltsUpdates() async {
        let sink = MockSink()
        let source = SystemMetricsSource(includeTopProcesses: false, interval: 0.3)

        await source.start(sink: sink)
        let deadline = Date().addingTimeInterval(2.0)
        while Date() < deadline {
            if await sink.count() >= 1 { break }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        await source.stop()

        let countAfterStop = await sink.count()
        try? await Task.sleep(nanoseconds: 700_000_000)
        let countLater = await sink.count()

        #expect(countLater == countAfterStop)
    }

    private typealias Counters = SystemMetricsSamplers.InterfaceCounters

    private func link(_ name: String, rx: UInt64, tx: UInt64) -> Counters {
        Counters(name: name, ibytes: rx, obytes: tx)
    }

    private func netSample(_ interfaces: [Counters]) -> SystemMetricsSamplers.NetworkCountersSample {
        SystemMetricsSamplers.NetworkCountersSample(interfaces: interfaces)
    }

    @Test("An interface that leaves and comes back does not count its history as traffic")
    func interfaceAbsenceThenReturn() throws {
        let first = netSample([link("en0", rx: 1_000_000, tx: 500_000), link("en5", rx: 5_000_000, tx: 2_000_000)])
        let absent = netSample([link("en0", rx: 1_000_100, tx: 500_050)])
        let back = netSample([link("en0", rx: 1_000_300, tx: 500_150), link("en5", rx: 5_000_400, tx: 2_000_200)])

        var baseline = SystemMetricsSamplers.networkBaseline(first)
        let whileAbsent = SystemMetricsSamplers.networkRates(previous: baseline, current: absent, interval: 1)
        #expect(whileAbsent == .init(rx: 100, tx: 50, available: true))

        baseline = SystemMetricsSamplers.networkBaseline(absent)
        let afterReturn = SystemMetricsSamplers.networkRates(previous: baseline, current: back, interval: 1)
        #expect(afterReturn == .init(rx: 200, tx: 100, available: true),
                "the returning interface's lifetime bytes would read as one second of traffic")

        let rows = try SystemMetricsSamplers.networkInterfaces(
            previous: #require(baseline), current: back.interfaces, interval: 1, activeName: nil
        )
        #expect(rows.first { $0.name == "en5" }?.rxBytesPerSec == 0)
    }

    @Test("A counter reset contributes nothing instead of a negative or huge delta")
    func counterResetContributesNothing() {
        let before = netSample([link("en0", rx: 9_000_000, tx: 4_000_000), link("en1", rx: 1000, tx: 1000)])
        let after = netSample([link("en0", rx: 40, tx: 20), link("en1", rx: 1300, tx: 1100)])
        let rates = SystemMetricsSamplers.networkRates(
            previous: SystemMetricsSamplers.networkBaseline(before), current: after, interval: 1
        )
        #expect(rates == .init(rx: 300, tx: 100, available: true))
    }

    @Test("Link byte counters keep all 64 bits from the interface list")
    func linkCountersParseAs64Bit() throws {
        var link = sockaddr_dl()
        link.sdl_len = UInt8(MemoryLayout<sockaddr_dl>.size)
        link.sdl_family = UInt8(AF_LINK)
        link.sdl_nlen = 3
        var linkBytes = withUnsafeBytes(of: link) { Array($0) }
        let nameOffset = try #require(MemoryLayout<sockaddr_dl>.offset(of: \.sdl_data))
        let nameEnd = nameOffset + 3
        linkBytes.replaceSubrange(nameOffset ..< nameEnd, with: Array("en9".utf8))

        var header = if_msghdr2()
        header.ifm_msglen = UInt16(MemoryLayout<if_msghdr2>.size + linkBytes.count)
        header.ifm_type = UInt8(RTM_IFINFO2)
        header.ifm_addrs = RTA_IFP
        header.ifm_flags = IFF_UP
        header.ifm_data.ifi_ibytes = 0x1_0000_0010
        header.ifm_data.ifi_obytes = 0x2_0000_0020
        let buffer = withUnsafeBytes(of: header) { Array($0) } + linkBytes

        let parsed = SystemMetricsSamplers.parseLinkCounters(buffer)
        #expect(parsed.map(\.name) == ["en9"])
        #expect(parsed.first?.ibytes == 0x1_0000_0010, "a 32-bit read would truncate to 0x10")
        #expect(parsed.first?.obytes == 0x2_0000_0020, "a 32-bit read would truncate to 0x20")
    }
}

@Suite("CPU tick counters")
struct CPUTickCounterTests {
    private typealias Core = (user: UInt32, system: UInt32, idle: UInt32, nice: UInt32)

    private func sample(
        _ cores: [Core],
        previous: SystemMetricsSamplers.CPURawCounters?
    ) -> (sample: SystemMetricsSamplers.CPUSample, counters: SystemMetricsSamplers.CPURawCounters) {
        let stride = Int(CPU_STATE_MAX)
        var info = [integer_t](repeating: 0, count: cores.count * stride)
        for (index, core) in cores.enumerated() {
            info[index * stride + Int(CPU_STATE_USER)] = integer_t(bitPattern: core.user)
            info[index * stride + Int(CPU_STATE_SYSTEM)] = integer_t(bitPattern: core.system)
            info[index * stride + Int(CPU_STATE_IDLE)] = integer_t(bitPattern: core.idle)
            info[index * stride + Int(CPU_STATE_NICE)] = integer_t(bitPattern: core.nice)
        }
        return info.withUnsafeBufferPointer {
            SystemMetricsSamplers.cpuSample(loadInfo: $0, cpuCount: cores.count, previous: previous)
        }
    }

    private func close(_ lhs: Double, _ rhs: Double) -> Bool {
        abs(lhs - rhs) < 1e-9
    }

    @Test("A changed core count starts a new baseline instead of mixing topologies")
    func topologyChangeReprimes() {
        let first = sample([(100, 100, 100, 0)], previous: nil)
        let second = sample([(150, 100, 150, 0), (10, 10, 10, 0)], previous: first.counters)
        #expect(second.sample.available == false)
        let third = sample([(250, 100, 250, 0), (20, 10, 20, 0)], previous: second.counters)
        #expect(third.sample.available)
        #expect(close(third.sample.total, 0.5))
    }
}
