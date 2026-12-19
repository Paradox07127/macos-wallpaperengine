import AppKit
import Foundation
@testable import LiveWallpaper
import Testing

@Suite("System wallpaper extension health")
struct SystemWallpaperExtensionHealthTests {
    private static let host = "/Applications/Loomscreen Pro.app"

    private static func listing(_ election: String, path: String = host + "/Contents/Extensions/SystemWallpaperProvider.appex") -> String {
        "     com.loomscreen.pro.wallpaper(1.0.3)\tUUID-OTHER\t2026-12-03 05:41:15 +0000\t/tmp/Build/Loomscreen Pro.app/Contents/Extensions/SystemWallpaperProvider.appex\n"
            + "\(election)    com.loomscreen.pro.wallpaper(1.0.4)\tUUID\t2026-12-03 05:41:15 +0000\t\(path)\n"
    }

    @Test func pluginkitListingReadsTheElectionOfThisHostsRecord() {
        #expect(SystemWallpaperExtensionState.parse(Self.listing("+"), hostPath: Self.host) == .enabled)
        #expect(SystemWallpaperExtensionState.parse(Self.listing(" "), hostPath: Self.host) == .enabled)
        #expect(SystemWallpaperExtensionState.parse(Self.listing("-"), hostPath: Self.host) == .disabled)
        #expect(SystemWallpaperExtensionState.parse("  (no matches)\n", hostPath: Self.host) == .notRegistered)
        #expect(SystemWallpaperExtensionState.parse(Self.listing("-", path: "/Applications/Loomscreen Pro Copy.app/Contents/Extensions/X.appex"),
                                                    hostPath: Self.host) == .notRegistered,
                "a record of another copy whose path merely starts like this host's")
        let translocated = "/private/var/folders/3x/T/AppTranslocation/0A1B/d/Loomscreen Pro.app"
        #expect(SystemWallpaperExtensionState.parse(Self.listing("+", path: translocated + "/Contents/Extensions/X.appex"),
                                                    hostPath: translocated) == .translocated)
    }

    @Test func translocationIsReadFromTheBundlePath() {
        #expect(SystemWallpaperExtensionState.isTranslocated("/private/var/folders/3x/T/AppTranslocation/0A1B/d/Loomscreen Pro.app"))
        #expect(!SystemWallpaperExtensionState.isTranslocated("/Applications/Loomscreen Pro.app"))
    }

    @Test(.timeLimit(.minutes(1))) @MainActor
    func switchedOffExtensionBecomesAProviderIssue() async throws {
        let suite = try TestScratch.defaultsSuite(prefix: "SystemWallpaperExtensionHealthTests")
        defer { suite.discard() }
        let defaults = suite.defaults
        let controller = SystemWallpaperMaintenanceController(defaults: defaults, perform: { _ in
            .init(outcome: .inspected, extensionState: .disabled)
        })
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let service = WallpaperExportService(dependencies: Self.dependencies(root: root), maintenance: controller)
        #expect(service.providerIssue == nil)
        await controller.inspect()
        #expect(service.providerIssue == .extensionDisabled)
        #expect(SystemWallpaperHealth.evaluate(status: .empty, providerIssue: service.providerIssue, activeDisplayCount: 1)
            == .extensionDisabled)
    }

    @Test @MainActor func translocatedLaunchBecomesAProviderIssue() {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var dependencies = Self.dependencies(root: root)
        dependencies.isTranslocated = true
        let service = WallpaperExportService(dependencies: dependencies)
        #expect(service.providerIssue == .translocated)
        #expect(SystemWallpaperHealth.evaluate(status: .empty, providerIssue: service.providerIssue, activeDisplayCount: 1)
            == .translocated)
    }

    @Test(.timeLimit(.minutes(1))) @MainActor
    func displaySetChangeInspectsWithoutRestarting() async throws {
        let suite = try TestScratch.defaultsSuite(prefix: "SystemWallpaperExtensionHealthTests")
        defer { suite.discard() }
        let defaults = suite.defaults
        let (operations, continuation) = AsyncStream<String>.makeStream()
        let controller = SystemWallpaperMaintenanceController(defaults: defaults, perform: { operation in
            continuation.yield("\(operation)")
            return .init(outcome: .inspected, extensionState: .enabled)
        })
        controller.automaticRecovery = true
        let center = NotificationCenter()
        controller.observeInspectionTriggers(center: center)
        center.post(name: .displaySetDidChange, object: nil)
        var iterator = operations.makeAsyncIterator()
        #expect(await iterator.next() == "inspect")
        while controller.isBusy {
            await Task.yield()
        }
        continuation.finish()
        #expect(await iterator.next() == nil, "a display change only refreshes the inspection")
        #expect(controller.report?.extensionState == .enabled)
    }

    @Test(.timeLimit(.minutes(1))) @MainActor
    func reactivatingTheAppClearsAnExtensionReEnabledInSystemSettings() async throws {
        let suite = try TestScratch.defaultsSuite(prefix: "SystemWallpaperExtensionHealthTests")
        defer { suite.discard() }
        var state = SystemWallpaperExtensionState.disabled
        let controller = SystemWallpaperMaintenanceController(defaults: suite.defaults, perform: { _ in
            .init(outcome: .inspected, extensionState: state)
        })
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let service = WallpaperExportService(dependencies: Self.dependencies(root: root), maintenance: controller)
        let center = NotificationCenter()
        controller.observeInspectionTriggers(center: center)
        await controller.inspect()
        try #require(service.providerIssue == .extensionDisabled)

        state = .enabled
        center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        while controller.extensionState != .enabled {
            await Task.yield()
        }
        #expect(service.providerIssue != .extensionDisabled)
    }

    @Test(.timeLimit(.minutes(1))) @MainActor
    func unopenableSharedRootDoesNotStackDisplaySetObservers() async throws {
        let suite = try TestScratch.defaultsSuite(prefix: "SystemWallpaperExtensionHealthTests")
        defer { suite.discard() }
        let defaults = suite.defaults
        var inspections = 0
        let controller = SystemWallpaperMaintenanceController(defaults: defaults, perform: { _ in
            inspections += 1
            return .init(outcome: .inspected, extensionState: .enabled)
        })
        let blocker = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data().write(to: blocker)
        defer { try? FileManager.default.removeItem(at: blocker) }
        let service = WallpaperExportService(dependencies: Self.dependencies(root: blocker.appendingPathComponent("shared")),
                                             maintenance: controller)
        service.startObservingSharedRoot()
        service.startObservingSharedRoot()
        service.startObservingSharedRoot()
        NotificationCenter.default.post(name: .displaySetDidChange, object: nil)
        for _ in 0 ..< 50 {
            await Task.yield()
        }
        #expect(inspections == 1, "every retried start would add another display-set observer")
    }

    private static func dependencies(root: URL) -> WallpaperExportService.Dependencies {
        .init(sharedRoot: root, resolver: WallpaperExportService.Dependencies.live().resolver, now: Date.init,
              makeThumbnailJPEG: { _ in nil })
    }
}
