import Testing
@testable import LiveWallpaper

@Suite("HTML reload scheduler lifecycle")
@MainActor
struct HTMLReloadSchedulerTests {
    @Test("Changing refresh while suspended waits until resume")
    func refreshConfiguredWhileSuspendedDoesNotStartEarly() {
        let scheduler = HTMLReloadScheduler(reload: {}) { $0 }
        scheduler.setSuspended(true)
        scheduler.setRefreshInterval(seconds: 60)

        #expect(!scheduler.hasScheduledRefresh)

        scheduler.setSuspended(false)

        #expect(scheduler.hasScheduledRefresh)
        scheduler.invalidate()
    }

    @Test("Cancelled retry is not resurrected by resume")
    func cancelledRetryStaysCancelled() {
        let scheduler = HTMLReloadScheduler(reload: {}) { $0 }
        scheduler.scheduleRetry(after: 3_600)
        scheduler.setSuspended(true)
        scheduler.cancelRetry()
        scheduler.setSuspended(false)

        #expect(!scheduler.hasPendingRetry)
        #expect(!scheduler.hasScheduledRetry)
        scheduler.invalidate()
    }
}
