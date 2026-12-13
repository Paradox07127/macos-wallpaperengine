import AppKit
import CoreGraphics
import Foundation
@testable import LiveWallpaper
import os
import Testing

@MainActor
final class DisplaySettingsCoordinatorTests {
    private static let native = DisplayModeKey(width: 3024, height: 1964, pixelWidth: 3024, pixelHeight: 1964, refreshRate: 60)
    private static let looksLike1512 = DisplayModeKey(width: 1512, height: 982, pixelWidth: 3024, pixelHeight: 1964, refreshRate: 120)
    private static let looksLike1800 = DisplayModeKey(width: 1800, height: 1169, pixelWidth: 3600, pixelHeight: 2338, refreshRate: 120)

    private let displays = FakeDisplays()
    /// Named after the first test function that asks for it; every coordinator in that test shares it.
    private var suite: TestScratch.DefaultsSuite?

    isolated deinit {
        suite?.discard()
    }

    private func makeCoordinator(
        confirmationTimeout: TimeInterval = 15, function: String = #function
    ) throws -> DisplaySettingsCoordinator {
        let suite = try suite ?? TestScratch.defaultsSuite(prefix: "LiveWallpaperTests.DisplaySettingsCoordinator", function: function)
        self.suite = suite
        return DisplaySettingsCoordinator(hardware: displays.hardware, defaults: suite.defaults, confirmationTimeout: confirmationTimeout)
    }

    /// No NSScreenNumber, so the fingerprint is keyed by the name and the ID derives from the frame.
    private static func makeScreen(_ index: Int, nameIndex: Int? = nil) -> Screen {
        let nsScreen = FakeNSScreen()
        nsScreen.index = index
        nsScreen.nameIndex = nameIndex
        return Screen(nsScreen: nsScreen, displayPixelSize: { _ in nil })
    }

    @Test func turnOnUsesTheNewIDOfADisplayThatCameBackUnderAnotherOne() async throws {
        let coordinator = try makeCoordinator()
        let screen = Self.makeScreen(1)
        try await coordinator.turnOff(screen)
        let newID = screen.id &+ 1
        displays.resolve(screen.displayFingerprint, to: newID)

        try await coordinator.turnOn(coordinator.disabledDisplays[0])

        #expect(displays.calls == [.setEnabled(false, screen.id), .setEnabled(true, newID)])
        #expect(coordinator.disabledDisplays.isEmpty)
    }

    @Test func turningOffKeepsOneRecordPerDisplayID() async throws {
        let coordinator = try makeCoordinator()
        let earlier = Self.makeScreen(1)
        let sameID = Self.makeScreen(1, nameIndex: 2)
        try #require(sameID.id == earlier.id && sameID.displayFingerprint != earlier.displayFingerprint)

        try await coordinator.turnOff(earlier)
        try await coordinator.turnOff(sameID)

        #expect(coordinator.disabledDisplays.map(\.fingerprint) == [sameID.displayFingerprint])
    }

    @Test func choosingTheCurrentModeChangesNothing() async throws {
        let coordinator = try makeCoordinator()
        let screen = Self.makeScreen(1)
        displays.setMode(Self.native, for: screen.id)

        try await coordinator.applyMode(Self.native, to: screen)

        #expect(displays.calls.isEmpty)
        #expect(coordinator.pendingConfirmation == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func aChangeMadeWhileARevertRunsLandsAfterIt() async throws {
        let coordinator = try makeCoordinator(confirmationTimeout: 0.05)
        let screen = Self.makeScreen(1)
        displays.setMode(Self.native, for: screen.id)
        displays.delay(Self.native, by: 0.3)

        try await coordinator.applyMode(Self.looksLike1512, to: screen)
        // The revert clears the pending change before its hardware call starts.
        while coordinator.pendingConfirmation != nil {
            try await Task.sleep(for: .milliseconds(5))
        }
        try await coordinator.applyMode(Self.looksLike1800, to: screen)
        coordinator.keepPendingChange()
        while displays.calls.count < 4 {
            try await Task.sleep(for: .milliseconds(10))
        }

        let expected: [FakeDisplayCall] = [
            .applyMode(Self.looksLike1512, screen.id),
            .applyMode(Self.native, screen.id),
            .applyMode(Self.looksLike1800, screen.id),
            .persistMode(screen.id),
        ]
        #expect(displays.calls == expected)
        #expect(displays.mode(of: screen.id) == Self.looksLike1800)
    }

    @Test func turningOffRecordsTheDisplayAndTheRecordSurvivesRelaunch() async throws {
        let coordinator = try makeCoordinator()
        let screen = Self.makeScreen(1)

        try await coordinator.turnOff(screen)

        let expected = DisabledDisplay(
            fingerprint: screen.displayFingerprint,
            lastDisplayID: screen.id,
            name: screen.name,
            frame: screen.frame,
            isBuiltin: false
        )
        #expect(displays.calls == [.setEnabled(false, screen.id)])
        #expect(coordinator.disabledDisplays == [expected])
        #expect(try makeCoordinator().disabledDisplays == [expected])
    }

    @Test(.timeLimit(.minutes(1)))
    func quittingDuringASwitchOffSwitchesTheDisplayBackOn() async throws {
        let coordinator = try makeCoordinator()
        let screen = Self.makeScreen(1)
        displays.hold(screen.id)
        let turningOff = Task { try await coordinator.turnOff(screen) }
        while displays.calls.isEmpty {
            try await Task.sleep(for: .milliseconds(5))
        }

        let restoring = Task { await coordinator.restoreAll() }
        // Lets a restore that does not wait for the switch-off finish before the commit lands.
        try await Task.sleep(for: .milliseconds(100))
        displays.release(screen.id)
        try await turningOff.value
        await restoring.value

        #expect(displays.isOnline(screen.id))
        #expect(coordinator.disabledDisplays.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func aSecondSwitchOffWaitsForTheFirstAndKeepsADisplayOnline() async throws {
        let coordinator = try makeCoordinator()
        let first = Self.makeScreen(1)
        let second = Self.makeScreen(2)
        displays.connect([first.id, second.id])
        displays.hold(first.id)
        displays.hold(second.id)
        let turningOffFirst = Task { try await coordinator.turnOff(first) }
        while displays.calls.isEmpty {
            try await Task.sleep(for: .milliseconds(5))
        }

        let turningOffSecond = Task { try await coordinator.turnOff(second) }
        // Lets a second switch-off that does not wait read the online list before the first commit lands.
        try await Task.sleep(for: .milliseconds(100))
        displays.release(first.id)
        displays.release(second.id)
        try await turningOffFirst.value
        await #expect(throws: DisplayControlError.wouldLeaveNoOnlineDisplay) { try await turningOffSecond.value }

        #expect(displays.isOnline(second.id))
        #expect(coordinator.disabledDisplays.map(\.fingerprint) == [first.displayFingerprint])
    }

    @Test func aSwitchOffTheOnlineListHasNotCaughtUpWithKeepsItsRecord() async throws {
        let coordinator = try makeCoordinator()
        let screen = Self.makeScreen(1)
        displays.lag(screen.id)

        await #expect(throws: DisplayControlError.stateNotReached) { try await coordinator.turnOff(screen) }

        #expect(coordinator.disabledDisplays.map(\.fingerprint) == [screen.displayFingerprint])
        #expect(try makeCoordinator().disabledDisplays.map(\.fingerprint) == [screen.displayFingerprint])
    }

    @Test func restoreAllSkipsADisplayTheWindowServerNoLongerLists() async throws {
        let coordinator = try makeCoordinator()
        let unplugged = Self.makeScreen(1)
        let present = Self.makeScreen(2)
        try await coordinator.turnOff(unplugged)
        try await coordinator.turnOff(present)
        displays.unplug(unplugged.id)

        await coordinator.restoreAll()

        #expect(!displays.calls.contains(.setEnabled(true, unplugged.id)))
        #expect(displays.isOnline(present.id))
        #expect(coordinator.disabledDisplays.map(\.fingerprint) == [unplugged.displayFingerprint])
    }

    @Test func failedTurnOffRecordsNothing() async throws {
        let coordinator = try makeCoordinator()
        let screen = Self.makeScreen(1)
        displays.fail(screen.id)

        await #expect(throws: FakeDisplayFailure.self) { try await coordinator.turnOff(screen) }

        #expect(coordinator.disabledDisplays.isEmpty)
        #expect(try makeCoordinator().disabledDisplays.isEmpty)
    }

    @Test func failedTurnOffThatBlankedTheDisplayKeepsItsRecord() async throws {
        let coordinator = try makeCoordinator()
        let screen = Self.makeScreen(1)
        displays.failAfterBlanking(screen.id)

        await #expect(throws: FakeDisplayFailure.self) { try await coordinator.turnOff(screen) }

        #expect(coordinator.disabledDisplays.map(\.fingerprint) == [screen.displayFingerprint])
        #expect(try makeCoordinator().disabledDisplays.map(\.fingerprint) == [screen.displayFingerprint])
    }

    @Test func turnOnRemovesTheRecordOnlyWhenItSucceeds() async throws {
        let coordinator = try makeCoordinator()
        let succeeding = Self.makeScreen(1)
        let failing = Self.makeScreen(2)
        try await coordinator.turnOff(succeeding)
        try await coordinator.turnOff(failing)
        displays.fail(failing.id)
        let records = coordinator.disabledDisplays

        try await coordinator.turnOn(records[0])
        await #expect(throws: FakeDisplayFailure.self) { try await coordinator.turnOn(records[1]) }

        #expect(coordinator.disabledDisplays.map(\.fingerprint) == [failing.displayFingerprint])
        #expect(try makeCoordinator().disabledDisplays.map(\.fingerprint) == [failing.displayFingerprint])
    }

    @Test func restoreAllSwitchesEveryRecordOnPastAFailure() async throws {
        let coordinator = try makeCoordinator()
        let screens = [Self.makeScreen(1), Self.makeScreen(2), Self.makeScreen(3)]
        for screen in screens {
            try await coordinator.turnOff(screen)
        }
        displays.fail(screens[1].id)

        await coordinator.restoreAll()

        let switchedOn = displays.calls.filter { $0 == .setEnabled(true, $0.displayID) }
        #expect(switchedOn == screens.map { .setEnabled(true, $0.id) })
        #expect(coordinator.disabledDisplays.map(\.fingerprint) == [screens[1].displayFingerprint])
    }

    @Test func aRecordIsDroppedWhenItsDisplayComesBackOnline() async throws {
        let coordinator = try makeCoordinator()
        let returning = Self.makeScreen(1)
        let stillOff = Self.makeScreen(2)
        try await coordinator.turnOff(returning)
        try await coordinator.turnOff(stillOff)

        coordinator.forgetDisplaysBackOnline(in: [returning, Self.makeScreen(3)])

        #expect(coordinator.disabledDisplays.map(\.fingerprint) == [stillOff.displayFingerprint])
        #expect(try makeCoordinator().disabledDisplays.map(\.fingerprint) == [stillOff.displayFingerprint])
    }

    @Test(.timeLimit(.minutes(1)))
    func anUnconfirmedModeChangeRevertsAfterTheTimeout() async throws {
        let coordinator = try makeCoordinator(confirmationTimeout: 0.05)
        let screen = Self.makeScreen(1)
        displays.setMode(Self.native, for: screen.id)

        try await coordinator.applyMode(Self.looksLike1512, to: screen)
        #expect(coordinator.pendingConfirmation?.displayID == screen.id)

        while displays.mode(of: screen.id) != Self.native {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(coordinator.pendingConfirmation == nil)
        #expect(displays.calls == [.applyMode(Self.looksLike1512, screen.id), .applyMode(Self.native, screen.id)])
    }

    @Test(.timeLimit(.minutes(1)))
    func aKeptModeChangeIsNotReverted() async throws {
        let coordinator = try makeCoordinator(confirmationTimeout: 0.05)
        let screen = Self.makeScreen(1)
        displays.setMode(Self.native, for: screen.id)

        try await coordinator.applyMode(Self.looksLike1512, to: screen)
        coordinator.keepPendingChange()
        try await Task.sleep(for: .milliseconds(300))

        #expect(coordinator.pendingConfirmation == nil)
        #expect(displays.mode(of: screen.id) == Self.looksLike1512)
        #expect(displays.calls == [.applyMode(Self.looksLike1512, screen.id), .persistMode(screen.id)])
    }

    @Test(.timeLimit(.minutes(1)))
    func aSecondChangeKeepsTheFirst() async throws {
        let coordinator = try makeCoordinator(confirmationTimeout: 0.1)
        let screen = Self.makeScreen(1)
        displays.setMode(Self.native, for: screen.id)

        try await coordinator.applyMode(Self.looksLike1512, to: screen)
        try await coordinator.applyMode(Self.looksLike1800, to: screen)

        while displays.mode(of: screen.id) != Self.looksLike1512 {
            try await Task.sleep(for: .milliseconds(10))
        }
        try await Task.sleep(for: .milliseconds(300))
        #expect(displays.mode(of: screen.id) == Self.looksLike1512)
        #expect(displays.calls == [
            .applyMode(Self.looksLike1512, screen.id),
            .applyMode(Self.looksLike1800, screen.id),
            .applyMode(Self.looksLike1512, screen.id),
        ])
    }

    @Test(.timeLimit(.minutes(1)))
    func aChangeOnAnotherDisplayRevertsTheUnconfirmedOne() async throws {
        let coordinator = try makeCoordinator()
        let first = Self.makeScreen(1)
        let second = Self.makeScreen(2)
        displays.setMode(Self.native, for: first.id)
        displays.setMode(Self.native, for: second.id)

        try await coordinator.applyMode(Self.looksLike1512, to: first)
        try await coordinator.applyMode(Self.looksLike1800, to: second)

        #expect(displays.mode(of: first.id) == Self.native)
        #expect(coordinator.pendingConfirmation?.displayID == second.id)
        #expect(!displays.calls.contains(.persistMode(first.id)))
    }

    @Test(.timeLimit(.minutes(1)))
    func aFailedChangeLeavesThePreviousOneAwaitingConfirmation() async throws {
        let coordinator = try makeCoordinator()
        let screen = Self.makeScreen(1)
        displays.setMode(Self.native, for: screen.id)

        try await coordinator.applyMode(Self.looksLike1512, to: screen)
        displays.fail(screen.id)
        await #expect(throws: FakeDisplayFailure.self) {
            try await coordinator.applyMode(Self.looksLike1800, to: screen)
        }

        #expect(coordinator.pendingConfirmation?.displayID == screen.id)
    }
}

private struct FakeDisplayFailure: Error {}

private enum FakeDisplayCall: Equatable {
    case setEnabled(Bool, CGDirectDisplayID)
    case applyMode(DisplayModeKey, CGDirectDisplayID)
    case persistMode(CGDirectDisplayID)
    case setRotation(DisplayRotation, CGDirectDisplayID)

    var displayID: CGDirectDisplayID {
        switch self {
        case let .setEnabled(_, id), let .applyMode(_, id), let .persistMode(id), let .setRotation(_, id): id
        }
    }
}

/// Stands in for the window server; every call is recorded and none reaches a real display.
private final class FakeDisplays: Sendable {
    private struct State {
        var calls: [FakeDisplayCall] = []
        var modes: [CGDirectDisplayID: DisplayModeKey] = [:]
        var failingIDs: Set<CGDirectDisplayID> = []
        var offlineIDs: Set<CGDirectDisplayID> = []
        var resolvedIDs: [String: CGDirectDisplayID] = [:]
        var modeDelays: [DisplayModeKey: TimeInterval] = [:]
        /// nil = every ID counts as connected, and switching off the last online display is not refused.
        var connectedIDs: Set<CGDirectDisplayID>?
        var unpluggedIDs: Set<CGDirectDisplayID> = []
        var laggingIDs: Set<CGDirectDisplayID> = []
        var heldIDs: Set<CGDirectDisplayID> = []
        var heldCommits: [CGDirectDisplayID: CheckedContinuation<Void, Never>] = [:]
    }

    func connect(_ displayIDs: Set<CGDirectDisplayID>) {
        state.withLock { $0.connectedIDs = displayIDs }
    }

    /// The window server no longer lists the display.
    func unplug(_ displayID: CGDirectDisplayID) {
        state.withLock { _ = $0.unpluggedIDs.insert(displayID) }
    }

    /// Switching the display off commits, but the online list still shows it when the call gives up.
    func lag(_ displayID: CGDirectDisplayID) {
        state.withLock { _ = $0.laggingIDs.insert(displayID) }
    }

    /// The next power change on the display waits in its commit until `release(_:)`.
    func hold(_ displayID: CGDirectDisplayID) {
        state.withLock { _ = $0.heldIDs.insert(displayID) }
    }

    func release(_ displayID: CGDirectDisplayID) {
        let commit = state.withLock {
            $0.heldIDs.remove(displayID)
            return $0.heldCommits.removeValue(forKey: displayID)
        }
        commit?.resume()
    }

    func isOnline(_ displayID: CGDirectDisplayID) -> Bool {
        state.withLock { !$0.offlineIDs.contains(displayID) }
    }

    /// Follows `DisplayPower.setEnabled`: reads the online list once, then commits.
    private func setEnabled(_ enabled: Bool, _ displayID: CGDirectDisplayID) async throws {
        try record(.setEnabled(enabled, displayID))
        // nil = the display is already in the requested state, so nothing commits.
        let held = try state.withLock { state -> Bool? in
            guard state.offlineIDs.contains(displayID) == enabled else { return nil }
            if !enabled, let connected = state.connectedIDs {
                try DisplayPower.requireAnotherOnlineDisplay(disabling: displayID, online: Array(connected.subtracting(state.offlineIDs)))
            }
            return state.heldIDs.contains(displayID)
        }
        guard let held else { return }
        if held {
            await withCheckedContinuation { commit in
                state.withLock {
                    if $0.heldIDs.contains(displayID) {
                        $0.heldCommits[displayID] = commit
                    } else {
                        commit.resume()
                    }
                }
            }
        }
        try state.withLock {
            if enabled {
                if $0.unpluggedIDs.contains(displayID) {
                    throw DisplayControlError.stateNotReached
                }
                $0.offlineIDs.remove(displayID)
            } else if $0.laggingIDs.contains(displayID) {
                throw DisplayControlError.stateNotReached
            } else {
                $0.offlineIDs.insert(displayID)
            }
        }
    }

    func resolve(_ fingerprint: String, to displayID: CGDirectDisplayID) {
        state.withLock { $0.resolvedIDs[fingerprint] = displayID }
    }

    /// Applying `key` blocks this long before it is recorded, so calls are listed in the order they finish.
    func delay(_ key: DisplayModeKey, by seconds: TimeInterval) {
        state.withLock { $0.modeDelays[key] = seconds }
    }

    /// The display goes dark even though the call reports failure.
    func failAfterBlanking(_ displayID: CGDirectDisplayID) {
        state.withLock {
            _ = $0.failingIDs.insert(displayID)
            _ = $0.offlineIDs.insert(displayID)
        }
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    var calls: [FakeDisplayCall] {
        state.withLock { $0.calls }
    }

    func mode(of displayID: CGDirectDisplayID) -> DisplayModeKey? {
        state.withLock { $0.modes[displayID] }
    }

    func setMode(_ key: DisplayModeKey, for displayID: CGDirectDisplayID) {
        state.withLock { $0.modes[displayID] = key }
    }

    func fail(_ displayID: CGDirectDisplayID) {
        state.withLock { _ = $0.failingIDs.insert(displayID) }
    }

    var hardware: DisplayHardware {
        DisplayHardware(
            applyMode: { key, displayID in
                if let delay = self.state.withLock({ $0.modeDelays[key] }) {
                    Thread.sleep(forTimeInterval: delay)
                }
                try self.record(.applyMode(key, displayID))
                self.setMode(key, for: displayID)
            },
            persistMode: { try self.record(.persistMode($0)) },
            currentMode: { self.mode(of: $0) },
            setEnabled: { try await self.setEnabled($0, $1) },
            setRotation: { try self.record(.setRotation($0, $1)) },
            currentRotation: { _ in .degrees0 },
            isBuiltin: { _ in false },
            isOnline: { self.isOnline($0) },
            resolveDisplayID: { display in
                self.state.withLock {
                    $0.resolvedIDs[display.fingerprint] ?? ($0.unpluggedIDs.contains(display.lastDisplayID) ? nil : display.lastDisplayID)
                }
            }
        )
    }

    private func record(_ call: FakeDisplayCall) throws {
        try state.withLock {
            $0.calls.append(call)
            if $0.failingIDs.contains(call.displayID) {
                throw FakeDisplayFailure()
            }
        }
    }
}

private final class FakeNSScreen: NSScreen {
    var index = 0
    /// nil = named after `index`.
    var nameIndex: Int?

    override var frame: NSRect {
        NSRect(x: CGFloat(index) * 1000, y: 0, width: 800, height: 600)
    }

    override var deviceDescription: [NSDeviceDescriptionKey: Any] {
        [:]
    }

    override var localizedName: String {
        "Display Settings Test \(nameIndex ?? index)"
    }
}
