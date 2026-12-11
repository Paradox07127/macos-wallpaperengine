import Testing
import Foundation
import Darwin
@testable import LiveWallpaper

@Suite("Monitor system samplers v2")
struct SystemSamplersV2Tests {
    @Test("Unknown parent or a cycle terminates instead of looping")
    func topLevelPIDGuardsCyclesAndGaps() {
        let parents: [Int32: Int32] = [500: 600, 700: 800, 800: 700]
        #expect(SystemMetricsSamplers.topLevelPID(500, parents: parents) == 600)
        let cyclic = SystemMetricsSamplers.topLevelPID(700, parents: parents)
        #expect(cyclic == 700 || cyclic == 800)
    }

    private func iface(
        _ name: String,
        ibytes: UInt64 = 0,
        obytes: UInt64 = 0,
        ipackets: UInt64 = 0,
        opackets: UInt64 = 0,
        ierrors: UInt64 = 0,
        oerrors: UInt64 = 0,
        iqdrops: UInt64 = 0,
        addresses: [String] = []
    ) -> SystemMetricsSamplers.InterfaceCounters {
        SystemMetricsSamplers.InterfaceCounters(
            name: name,
            ibytes: ibytes, obytes: obytes,
            ipackets: ipackets, opackets: opackets,
            ierrors: ierrors, oerrors: oerrors,
            iqdrops: iqdrops, addresses: addresses
        )
    }

    @Test("A counter reset (current < previous) is treated as zero, not negative")
    func interfaceCounterWrap() {
        let previous = ["en0": iface("en0", ibytes: 10_000, obytes: 8_000)]
        let current = [iface("en0", ibytes: 100, obytes: 50)]
        let rows = SystemMetricsSamplers.networkInterfaces(
            previous: previous, current: current, interval: 1.0, activeName: nil
        )
        #expect(rows[0].rxBytesPerSec == 0)
        #expect(rows[0].txBytesPerSec == 0)
    }

    @Test("allPIDs treats proc_listallpids's return value as a PID count, not a byte count")
    func allPIDsReadsWholeProcessTable() {
        let pids = CodexProcessProbe.allPIDs()
        let reported = Int(proc_listallpids(nil, 0))
        #expect(pids.contains(ProcessInfo.processInfo.processIdentifier))
        #expect(pids.count > reported / 2)
    }
}
