@testable import LiveWallpaper
import LiveWallpaperCore
import Testing

@Suite("History window option resolution")
struct HistoryWindowResolutionTests {
    private static func window(_ size: MonitorWidgetSize, _ value: Double?, clearValue: Int) -> Int {
        var placement = MonitorWidgetPlacement(kind: .cpu, size: size)
        if let value { placement.options["historyWindow"] = .number(value) }
        return MonitorWidgetDraft.historyWindowTag(placement, clearValue: clearValue)
    }

    @Test("CPU keeps catalog windows and otherwise uses its size default")
    func cpuWindow() {
        let cpuDefault = MonitorCPUDraft.defaultHistoryWindow(for:)
        #expect(Self.window(.small, nil, clearValue: cpuDefault(.small)) == 30)
        #expect(Self.window(.medium, nil, clearValue: cpuDefault(.medium)) == 60)
        #expect(Self.window(.large, nil, clearValue: cpuDefault(.large)) == 120)
        #expect(Self.window(.small, 120, clearValue: cpuDefault(.small)) == 120)
        #expect(Self.window(.small, 60.4, clearValue: cpuDefault(.small)) == 60)
        #expect(Self.window(.large, 45, clearValue: cpuDefault(.large)) == 120)
        #expect(Self.window(.medium, -5, clearValue: cpuDefault(.medium)) == 60)
        #expect(Self.window(.medium, 1e300, clearValue: cpuDefault(.medium)) == 60)
    }

    @Test("GPU keeps catalog windows and otherwise uses sixty seconds")
    func gpuWindow() {
        #expect(Self.window(.medium, nil, clearValue: 60) == 60)
        #expect(Self.window(.medium, 30, clearValue: 60) == 30)
        #expect(Self.window(.medium, 120, clearValue: 60) == 120)
        #expect(Self.window(.medium, 45, clearValue: 60) == 60)
        #expect(Self.window(.medium, 30.4, clearValue: 60) == 30)
        #expect(Self.window(.medium, 1e300, clearValue: 60) == 60)
    }

    @Test("Memory and Disk keep catalog windows and otherwise use their default")
    func memoryDiskWindow() {
        #expect(Self.window(.large, nil, clearValue: 120) == 120)
        #expect(Self.window(.large, 30, clearValue: 120) == 30)
        #expect(Self.window(.large, 45, clearValue: 120) == 120)
        #expect(Self.window(.medium, 1, clearValue: 60) == 60)
        #expect(Self.window(.medium, 1e300, clearValue: 60) == 60)
        #expect(Self.window(.medium, -5, clearValue: 60) == 60)
        #expect(Self.window(.medium, .nan, clearValue: 60) == 60)
    }
}

@Suite("Process ranking and CPU text")
struct ProcessRankingTests {
    private static func sample(_ name: String, _ cpu: Double) -> MonitorProcessSample {
        MonitorProcessSample(name: name, cpuPercent: cpu, memBytes: 0)
    }

    private static let samples = [sample("a", 5), sample("b", 40), sample("c", 5), sample("d", 90)]

    @Test("Ranking is by CPU, keeps input order on ties, and honours the limit")
    func ranking() {
        #expect(CPUWidgetView.topCPUProcesses(Self.samples, limit: 3).map(\.name) == ["d", "b", "a"])
        #expect(CPUWidgetView.topCPUProcesses(Self.samples, limit: 10).map(\.name) == ["d", "b", "a", "c"])
        #expect(CPUWidgetView.topCPUProcesses(Self.samples, limit: -1).isEmpty)
        #expect(CPUWidgetView.topCPUProcesses(nil, limit: 4).isEmpty)
        #expect(CPUWidgetView.topCPUProcesses([], limit: 4).isEmpty)
    }

    @Test("Bar fraction is the share of the busiest process, clamped to zero to one")
    func barFraction() {
        #expect(CPUWidgetView.barFraction(50, maxCPU: 100) == 0.5)
        #expect(CPUWidgetView.barFraction(150, maxCPU: 100) == 1)
        #expect(CPUWidgetView.barFraction(-5, maxCPU: 100) == 0)
        #expect(CPUWidgetView.barFraction(5, maxCPU: 0) == 1)
        #expect(CPUWidgetView.barFraction(0, maxCPU: 0) == 0)
    }

    @Test("CPU text shows one decimal under ten percent and whole numbers above")
    func cpuText() {
        #expect(CPUWidgetView.cpuText(9.94) == "9.9")
        #expect(CPUWidgetView.cpuText(9.96) == "10.0")
        #expect(CPUWidgetView.cpuText(12.4) == "12")
        #expect(CPUWidgetView.cpuText(-3) == "0.0")
        #expect(CPUWidgetView.cpuText(.nan) == "0.0")
    }
}
