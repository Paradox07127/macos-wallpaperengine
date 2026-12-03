import AppKit
@testable import LiveWallpaper
import LiveWallpaperCore
import Testing

@Suite("Independent clock overlay")
struct ClockOverlayTests {
    @Test func twelveHourMidnightNoonAndUnlitLeadingTube() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        #expect(NixieClockView.digits(at: Date(timeIntervalSince1970: 0), calendar: calendar,
                                      uses24HourTime: false) == [1, 2, 0, 0, 0, 0])
        #expect(NixieClockView.digits(at: Date(timeIntervalSince1970: 43200), calendar: calendar,
                                      uses24HourTime: false) == [1, 2, 0, 0, 0, 0])
        #expect(NixieClockView.digits(at: Date(timeIntervalSince1970: 46800), calendar: calendar,
                                      uses24HourTime: false, padsHour: false) == [-1, 1, 0, 0, 0, 0])
    }

    @Test func scheduleAlignsToWallClockAndStopsWhenSuspended() {
        let date = Date(timeIntervalSince1970: 100.2)
        let running = ClockOverlaySchedule(suspended: false, blinking: true).entries(from: date, mode: .normal)
        #expect(running.next() == date)
        #expect(running.next() == Date(timeIntervalSince1970: 100.5))
        #expect(running.next() == Date(timeIntervalSince1970: 101))
        let stopped = ClockOverlaySchedule(suspended: true, blinking: true).entries(from: date, mode: .normal)
        #expect(stopped.next() == date)
        #expect(stopped.next() == nil)
    }

    @Test func splitFlapScheduleRunsAtSixtyHertzOnlyWhileFlapsMove() {
        let flap = ClockOverlayConfiguration(style: .splitFlap)
        let schedule = ClockOverlaySchedule(suspended: false, blinking: false, splitFlap: flap)
        let oneStep = schedule.entries(from: Date(timeIntervalSince1970: 100), mode: .normal)
        for i in 0 ... 18 {
            #expect(oneStep.next() == Date(timeIntervalSince1970: 100 + Double(i) / 60), "entry \(i)")
        }
        #expect(oneStep.next() == Date(timeIntervalSince1970: 101))

        let chain = schedule.entries(from: Date(timeIntervalSince1970: 120), mode: .normal)
        var previous: Date?
        var current = chain.next()
        while let date = current, date < Date(timeIntervalSince1970: 121), previous.map({ $0 < date }) ?? true {
            previous = date
            current = chain.next()
        }
        #expect(previous == Date(timeIntervalSince1970: 120 + Double(38) / 60))
        #expect(current == Date(timeIntervalSince1970: 121))

        let stopped = ClockOverlaySchedule(suspended: true, blinking: false, splitFlap: flap)
            .entries(from: Date(timeIntervalSince1970: 100), mode: .normal)
        #expect(stopped.next() == Date(timeIntervalSince1970: 100))
        #expect(stopped.next() == nil)
    }

    @MainActor @Test func realClockHostRunsWithoutWidgetBoard() async {
        let runtime = Runtime()
        let controller = OverlayController(runtime: runtime)
        controller.apply(overlay: MonitorOverlayConfiguration(clock: ClockOverlayConfiguration(enabled: true)),
                         screenID: 601, screenFrame: NSRect(x: 0, y: 0, width: 800, height: 600))
        await controller.waitUntilRuntimeSettled()
        #expect(controller.activeHostKeys == [MonitorOverlayHostKey(screenID: 601, module: .clock)])
        #expect(controller.board(screenID: 601, module: .monitor) == nil)
        #expect(OverlayController.stackingOrder([.music, .clock, .monitor]) == [.monitor, .clock, .music])
        controller.teardownAll()
        await controller.waitUntilRuntimeSettled()
        await runtime.shutdown()
    }
}
