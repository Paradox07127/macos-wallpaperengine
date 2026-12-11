import AppKit
import Foundation
@testable import LiveWallpaper
@testable import LiveWallpaperCore
import Testing

@Suite("Application lifecycle gate")
@MainActor
struct ApplicationLifecycleControllerTests {
    @Test("Queued work rechecks the lifecycle before entering")
    func queuedWorkRechecksLifecycle() async {
        let lifecycle = ApplicationLifecycleController()
        var executionCount = 0

        #expect(lifecycle.schedule(after: .milliseconds(50)) {
            executionCount += 1
        })
        #expect(lifecycle.beginTermination() == .begin)

        for _ in 0 ..< 4 {
            await Task.yield()
        }
        #expect(executionCount == 0)
    }
}
