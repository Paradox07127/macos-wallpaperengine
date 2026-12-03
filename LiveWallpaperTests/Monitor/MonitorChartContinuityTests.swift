import Foundation
@testable import LiveWallpaper
import Testing

/// Charts break the path at a gap rather than interpolating across it. The tolerance is
/// sized from the drawn window's own cadence, not the whole buffer's median — a buffer
/// median outlives a cadence change and shreds the window.
@Suite("Monitor chart continuity")
struct MonitorChartContinuityTests {
    private static func history(times: [Double], values: [Double?]? = nil) -> MonitorHistorySnapshot {
        var history = MonitorHistorySnapshot()
        history.sampleTimes = times
        history.cpuTotal = values ?? times.map { _ in 0.3 }
        return history
    }

    private static func times(steps: [Double], from start: Double = 0) -> [Double] {
        var times = [start]
        for step in steps {
            times.append(times[times.count - 1] + step)
        }
        return times
    }

    private static func runs(
        _ history: MonitorHistorySnapshot, seconds: Double
    ) -> (points: Int, runs: [Int]) {
        let reference = Date(timeIntervalSince1970: history.sampleTimes.last ?? 0)
        let window = history.chartWindow(reference: reference, seconds: seconds)
        let points = history.points(history.cpuTotal, in: window)
        return (points.count, ChartTimeAxis.runs(points, tolerance: window.tolerance).map(\.count))
    }

    @Test("A cadence change does not turn the drawn window into isolated dots")
    func cadenceChangeDoesNotShredTheWindow() {
        var times = Self.times(steps: Array(repeating: 0.5, count: 179))
        for _ in 0 ..< 60 {
            times.append(times[times.count - 1] + 2.0)
        }
        let history = Self.history(times: times)
        let drawn = Self.runs(history, seconds: 60)
        #expect(drawn.points == 31)
        #expect(drawn.runs == [31])
    }

    @Test("A real outage still breaks the path")
    func outageStillBreaks() {
        let paused = Self.history(times: [0, 1, 2, 3, 4, 64, 65, 66])
        let drawn = Self.runs(paused, seconds: 120)
        #expect(drawn.points == 8)
        #expect(drawn.runs == [5, 3])
    }

    @Test("A measured zero draws; an absent reading breaks even inside the bridge")
    func measuredZeroIsNotAbsence() {
        let zero = Self.history(times: [0, 1, 2, 3], values: [0.4, 0, 0, 0.2])
        #expect(Self.runs(zero, seconds: 60).runs == [4])

        let absent = Self.history(times: [0, 1, 2, 3], values: [0.4, nil, 0, 0.2])
        #expect(Self.runs(absent, seconds: 60).runs == [1, 2])
    }
}

/// A sample is a measurement, so the axis records the time the measurement was taken,
/// never the publish clock and never `Date()`.
@Suite("Monitor history sample admission")
@MainActor
struct MonitorHistoryAdmissionTests {
    private static func snapshot(
        publishedAt: Double, sampledAt: Double? = nil, cpuTotal: Double = 0.3
    ) -> MonitorSnapshot {
        var system = MonitorSystemSnapshot()
        system.cpuTotal = cpuTotal
        system.sampledAt = sampledAt
        var snapshot = MonitorSnapshot()
        snapshot.timestamp = publishedAt
        snapshot.system = system
        return snapshot
    }

    @Test("Republishing an unchanged reading with no measurement time adds no sample")
    func republishedReadingIsNotANewSample() {
        let store = MonitorHistoryStore()
        for tick in 0 ..< 8 {
            store.ingest(Self.snapshot(publishedAt: 100 + Double(tick) * 0.5))
        }
        #expect(store.current.sampleTimes == [100])

        // A changed reading with no measurement time is still a measurement.
        store.ingest(Self.snapshot(publishedAt: 104, cpuTotal: 0.9))
        #expect(store.current.sampleTimes == [100, 104])
    }
}
