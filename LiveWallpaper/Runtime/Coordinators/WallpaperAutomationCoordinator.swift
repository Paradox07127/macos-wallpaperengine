import CoreGraphics
import Foundation
import LiveWallpaperCore
import Observation

@MainActor @Observable
final class WallpaperAutomationCoordinator {
    private(set) var currentTime = Date()
    @ObservationIgnored private var automationTask: Task<Void, Never>?
    @ObservationIgnored private var taskGeneration = 0
    /// Deterministic tick seam for behavior tests. Production uses the existing
    /// one-minute clock when this is nil.
    @ObservationIgnored private let tickStreamFactory: (() -> AsyncStream<Date>)?
    @ObservationIgnored private var pendingRotationResets: [CGDirectDisplayID: Date] = [:]
    private typealias RotationSetting = (mode: WallpaperMode, minutes: Int, alignsToClock: Bool)
    @ObservationIgnored private var lastRotation: [CGDirectDisplayID: Date] = [:]
    @ObservationIgnored private var rotationSettings: [CGDirectDisplayID: RotationSetting] = [:]
    @ObservationIgnored private var frozenRotations: [CGDirectDisplayID: (setting: RotationSetting, base: Date, frozenAt: Date)] = [:]
    @ObservationIgnored private let calendar: @MainActor () -> Calendar

    init(
        tickStreamFactory: (() -> AsyncStream<Date>)? = nil,
        calendar: @MainActor @escaping () -> Calendar = {
            var calendar = Calendar.current
            calendar.timeZone = .current
            return calendar
        }
    ) {
        self.tickStreamFactory = tickStreamFactory
        self.calendar = calendar
    }

    #if DEBUG
    var hasActiveTaskForTesting: Bool {
        automationTask != nil
    }
    #endif

    static func hasDemand(_ configuration: ScreenConfiguration) -> Bool {
        switch configuration.wallpaperMode {
        case .single:
            false
        case .playlist:
            configuration.effectivePlaylistRotationMinutes > 0
                && configuration.effectiveWallpaperQueue.filter { configuration.automationFailures[$0.id]?.entry.content != $0.content }.count > 1
        case .libraryShuffle:
            // Keep polling even with an empty library, so later imports participate.
            configuration.libraryShuffleRotationMinutes > 0
        case .schedule:
            configuration.scheduleFallback != nil || configuration.scheduleSlots?.contains {
                $0.wallpaper != nil || $0.videoBookmarkData?.isEmpty == false
            } == true
        }
    }

    func start(
        screenProvider: @escaping @MainActor () -> [Screen],
        configurationProvider: @escaping @MainActor (CGDirectDisplayID) -> ScreenConfiguration?,
        scheduleHandler: @escaping @MainActor (Screen) -> Void,
        playlistHandler: @escaping @MainActor (Screen) -> Void,
        libraryShuffleHandler: @escaping @MainActor (Screen) -> Void = { _ in },
        runInitialScheduleCheck: Bool = true
    ) {
        let screens = screenProvider()
        if runInitialScheduleCheck {
            let group = WallpaperSwitchGroup(pace: .automatic)
            for screen in screens {
                WallpaperSwitchGroup.$current.withValue(group) { scheduleHandler(screen) }
            }
        }

        guard screens.contains(where: { screen in
            configurationProvider(screen.id).map(Self.hasDemand) == true
        }) else {
            stop()
            return
        }

        // Restart only on demand edge; keep lastRotation when already active.
        guard automationTask == nil else { return }
        // A reset recorded while idle predates this task's start time and would make the first tick rotate early.
        pendingRotationResets = [:]
        lastRotation = [:]
        rotationSettings = [:]

        let generation = taskGeneration
        let calendarProvider = calendar
        automationTask = Task { @MainActor [weak self] in
            defer {
                if let self, self.taskGeneration == generation {
                    self.automationTask = nil
                }
            }

            var timeZone = calendarProvider().timeZone

            // Real time starts at enable/resume, rather than one minute after the first tick.
            if let self, tickStreamFactory == nil {
                let startTime = Date()
                for screen in screens {
                    guard let config = configurationProvider(screen.id) else { continue }
                    _ = syncRotationClock(for: screen.id, with: config, at: startTime)
                }
                frozenRotations = [:]
            }

            @MainActor
            func processTick(at now: Date) -> Bool {
                // A tick already resumed when stop() ran would write into the next task's clock.
                guard let self, !Task.isCancelled else { return false }
                currentTime = now
                let screens = screenProvider()
                let configurations = Dictionary(
                    uniqueKeysWithValues: screens.compactMap { screen in
                        configurationProvider(screen.id).map { (screen.id, $0) }
                    }
                )

                guard configurations.values.contains(where: Self.hasDemand) else {
                    return false
                }

                let group = WallpaperSwitchGroup(pace: .automatic)
                for screen in screens {
                    guard let configuration = configurations[screen.id],
                          configuration.wallpaperMode == .schedule,
                          Self.hasDemand(configuration) else {
                        continue
                    }
                    WallpaperSwitchGroup.$current.withValue(group) { scheduleHandler(screen) }
                }

                let calendar = calendarProvider()
                let timeZoneChanged = calendar.timeZone != timeZone
                timeZone = calendar.timeZone
                let liveIDs = Set(screens.map(\.id))
                lastRotation = lastRotation.filter { liveIDs.contains($0.key) }
                rotationSettings = rotationSettings.filter { liveIDs.contains($0.key) }
                for screen in screens {
                    guard let configuration = configurations[screen.id],
                          configuration.wallpaperMode == .libraryShuffle || configuration.effectiveWallpaperQueue.count > 1,
                          !syncRotationClock(for: screen.id, with: configuration, at: now),
                          let setting = rotationSettings[screen.id] else {
                        continue
                    }
                    if setting.alignsToClock, timeZoneChanged {
                        lastRotation[screen.id] = now
                        continue
                    }

                    guard let lastTime = lastRotation[screen.id] else {
                        lastRotation[screen.id] = now
                        continue
                    }

                    if PlaylistPolicy.shouldRotate(
                        now: now,
                        lastRotation: lastTime,
                        rotationMinutes: setting.minutes,
                        alignedTo: setting.alignsToClock ? calendar : nil
                    ) {
                        lastRotation[screen.id] = now
                        // Advance deadline clock in schedule mode; rotate only in playlist.
                        if configuration.wallpaperMode == .playlist {
                            WallpaperSwitchGroup.$current.withValue(group) { playlistHandler(screen) }
                        } else if configuration.wallpaperMode == .libraryShuffle {
                            WallpaperSwitchGroup.$current.withValue(group) { libraryShuffleHandler(screen) }
                        }
                    }
                }
                frozenRotations = [:]
                return true
            }

            if let tickStream = self?.tickStreamFactory?() {
                for await now in tickStream {
                    guard !Task.isCancelled, processTick(at: now) else { return }
                }
                return
            }

            while !Task.isCancelled {
                let secondsIntoMinute = Date().timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 60)
                let marginPastMinuteForSleepClockDrift = 0.5
                let untilDeadline = self.flatMap { coordinator in
                    coordinator.rotationSettings.keys
                        .compactMap { coordinator.storedRotationInterval(for: $0)?.end.timeIntervalSinceNow }
                        .filter { $0 > 0 }.min()
                }
                do {
                    try await Task.sleep(for: .seconds(min(
                        60 - secondsIntoMinute + marginPastMinuteForSleepClockDrift, untilDeadline ?? .infinity
                    )))
                } catch {
                    return
                }
                guard processTick(at: Date()) else { return }
            }
        }
    }

    func rotationInterval(
        for screenID: CGDirectDisplayID, configuration: ScreenConfiguration, at now: Date = Date()
    ) -> DateInterval? {
        guard automationTask != nil else { return nil }
        _ = syncRotationClock(for: screenID, with: configuration, at: now)
        return storedRotationInterval(for: screenID)
    }

    private func storedRotationInterval(for screenID: CGDirectDisplayID) -> DateInterval? {
        guard let setting = rotationSettings[screenID], setting.minutes > 0,
              let last = lastRotation[screenID] else { return nil }
        let interval = Double(setting.minutes) * 60
        let end = setting.alignsToClock
            ? PlaylistPolicy.nextAlignedRotation(after: last, rotationMinutes: setting.minutes, calendar: calendar())
            : last.addingTimeInterval(interval)
        let start = setting.alignsToClock && last > currentTime ? last.addingTimeInterval(-interval) : last
        return DateInterval(start: start, end: max(start, end))
    }

    private func syncRotationClock(
        for screenID: CGDirectDisplayID, with configuration: ScreenConfiguration, at now: Date
    ) -> Bool {
        let minutes = configuration.wallpaperMode == .libraryShuffle
            ? configuration.libraryShuffleRotationMinutes : configuration.effectivePlaylistRotationMinutes
        guard minutes > 0 else {
            lastRotation[screenID] = nil
            rotationSettings[screenID] = nil
            return true
        }
        let setting = (
            mode: configuration.wallpaperMode, minutes: minutes,
            alignsToClock: configuration.wallpaperMode == .playlist && configuration.playlistAlignsToClock
        )
        if let resetAt = pendingRotationResets.removeValue(forKey: screenID) {
            lastRotation[screenID] = setting.alignsToClock ? resetAt.addingTimeInterval(Double(minutes) * 60) : resetAt
        }
        let previous = rotationSettings[screenID]
        rotationSettings[screenID] = setting
        guard previous.map({ $0 != setting }) ?? true else { return false }
        if let frozen = frozenRotations.removeValue(forKey: screenID), frozen.setting == setting {
            lastRotation[screenID] = setting.alignsToClock
                ? frozen.base : now.addingTimeInterval(frozen.base.timeIntervalSince(frozen.frozenAt))
        } else {
            lastRotation[screenID] = now
        }
        return true
    }

    func resetRotationClock(for screenID: CGDirectDisplayID, at now: Date = Date()) {
        pendingRotationResets[screenID] = now
    }

    /// Stops like `stop()`, but the next `start` resumes each screen's countdown from where it stood at `now`.
    func suspendForUserAbsence(at now: Date = Date()) {
        var frozen: [CGDirectDisplayID: (setting: RotationSetting, base: Date, frozenAt: Date)] = [:]
        if automationTask != nil {
            for (screenID, setting) in rotationSettings {
                let pending = pendingRotationResets[screenID].map {
                    setting.alignsToClock ? $0.addingTimeInterval(Double(setting.minutes) * 60) : $0
                }
                guard let base = pending ?? lastRotation[screenID] else { continue }
                frozen[screenID] = (setting, base, now)
            }
        }
        stop()
        frozenRotations = frozen
    }

    func stop() {
        taskGeneration &+= 1
        automationTask?.cancel()
        automationTask = nil
        frozenRotations = [:]
    }

    deinit {
        automationTask?.cancel()
    }
}
