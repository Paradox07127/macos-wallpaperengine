import AppKit
import Combine
import Observation

@MainActor @Observable
public final class FullScreenDetector {
    // MARK: - Observed State

    public private(set) var hiddenScreens: [CGDirectDisplayID: Bool] = [:]

    /// Per display: >= 85% covered by ordinary windows, union area (overlaps counted
    /// once). Distinct from `hiddenScreens`, which needs a single window over the whole display.
    public private(set) var occludedScreens: [CGDirectDisplayID: Bool] = [:]

    public private(set) var appWindowScreens: [CGDirectDisplayID: Bool] = [:]

    /// Union-coverage fraction (0...1) behind `occludedScreens`, quantized to
    /// `occlusionFractionStep` so observers only wake on meaningful change.
    public private(set) var occlusionFractions: [CGDirectDisplayID: CGFloat] = [:]

    @ObservationIgnored private static let occlusionFractionStep: CGFloat = 0.05

    /// Bounds the ~O(n^2 log n) union sweep; tiny windows barely move an 85% threshold,
    /// so only the largest few dozen matter.
    @ObservationIgnored private nonisolated static let occlusionWindowCap = 80

    // MARK: - Private Properties

    @ObservationIgnored private var cancellables = Set<AnyCancellable>()
    @ObservationIgnored private var pollTimer: AnyCancellable?
    @ObservationIgnored private let pollInterval: TimeInterval
    @ObservationIgnored private var tracksAppWindows = false
    @ObservationIgnored private let mouseUps = PassthroughSubject<Void, Never>()
    @ObservationIgnored private var mouseUpMonitors: [Any] = []

    // MARK: - Initialization

    public init(pollInterval: TimeInterval = 30.0) {
        self.pollInterval = pollInterval
        setupNotifications()
        checkFullScreenState()
    }

    /// Finder is deliberately absent: `.excludeDesktopElements` already drops its desktop
    /// surface, and its ordinary windows must count like any other app's.
    public nonisolated static func shouldExcludeWindowOwner(_ ownerName: String) -> Bool {
        ownerName == "Dock" || ownerName == "Window Server" || ownerName == "SystemUIServer"
    }

    /// `intersection` is the window clipped to `display`. A full-screen app hides the menu bar and
    /// spans the whole display; a zoomed window on a Dock-less display stops at the menu bar (~97%),
    /// so anything short of the full area is an ordinary window and belongs to the occlusion rule.
    nonisolated static func windowFillsDisplay(_ intersection: CGRect, display: CGRect) -> Bool {
        guard !intersection.isNull, !intersection.isEmpty else { return false }
        return areaFillsDisplay(intersection.width * intersection.height, display: display)
    }

    private nonisolated static func areaFillsDisplay(_ area: CGFloat, display: CGRect) -> Bool {
        let displayArea = display.width * display.height
        guard displayArea > 0 else { return false }
        return area >= displayArea * 0.999
    }

    nonisolated static func windowsFillDisplay(_ windows: [CGRect], display: CGRect, safeArea: CGRect) -> Bool {
        areaFillsDisplay(unionArea(of: windows.map { $0.intersection(display) }), display: display)
            || areaFillsDisplay(unionArea(of: windows.map { $0.intersection(safeArea) }), display: safeArea)
    }

    /// A full-screen window on a notched display may stop at the safe area (1728×1080 of 1728×1117 ≈ 97%),
    /// which the whole-display rule would file under occlusion. `safeArea` is the display minus its top inset.
    nonisolated static func windowFillsDisplay(_ window: CGRect, display: CGRect, safeArea: CGRect) -> Bool {
        windowFillsDisplay(window.intersection(display), display: display)
            || windowFillsDisplay(window.intersection(safeArea), display: safeArea)
    }

    // MARK: - Setup

    private func setupNotifications() {
        let workspace = NSWorkspace.shared.notificationCenter
        let workspaceEvents: [Notification.Name] = [
            NSWorkspace.activeSpaceDidChangeNotification,
            NSWorkspace.didActivateApplicationNotification,
            NSWorkspace.didHideApplicationNotification,
            NSWorkspace.didUnhideApplicationNotification,
            NSWorkspace.didLaunchApplicationNotification,
            NSWorkspace.didTerminateApplicationNotification,
            NSWorkspace.screensDidWakeNotification,
        ]
        Publishers.MergeMany(workspaceEvents.map { workspace.publisher(for: $0) })
            .merge(with: NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification))
            .map { _ in () }
            .merge(with: mouseUps)
            .debounce(for: .milliseconds(300), scheduler: DispatchQueue.main)
            .sink { [weak self] in self?.scanIfDemanded() }
            .store(in: &cancellables)

        mouseUps
            .debounce(for: .milliseconds(700), scheduler: DispatchQueue.main)
            .sink { [weak self] in self?.scanIfDemanded() }
            .store(in: &cancellables)
    }

    private func installMouseUpMonitors() {
        guard mouseUpMonitors.isEmpty else { return }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.mouseUps.send() }
        }) {
            mouseUpMonitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: .leftMouseUp, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.mouseUps.send() }
            return event
        }) {
            mouseUpMonitors.append(local)
        }
    }

    private func removeMouseUpMonitors() {
        for monitor in mouseUpMonitors {
            NSEvent.removeMonitor(monitor)
        }
        mouseUpMonitors.removeAll()
    }

    /// Gated on the same demand as the fallback timer; `checkNow()` bypasses it and
    /// enabling polling rescans, so state catches up when a consumer appears.
    private func scanIfDemanded() {
        guard isFallbackPollingEnabled else { return }
        checkFullScreenState()
    }

    public var isFallbackPollingEnabled: Bool {
        pollTimer != nil
    }

    public func setFallbackPollingEnabled(_ enabled: Bool) {
        if enabled {
            startPollingIfNeeded()
            installMouseUpMonitors()
            checkFullScreenState()
        } else {
            stopPolling()
            removeMouseUpMonitors()
        }
    }

    /// Window moves, closes and minimization need a short fallback scan, only while opted in.
    public func setAppWindowTrackingEnabled(_ enabled: Bool) {
        guard tracksAppWindows != enabled else { return }
        tracksAppWindows = enabled
        if isFallbackPollingEnabled {
            stopPolling()
            startPollingIfNeeded()
        }
    }

    private func startPollingIfNeeded() {
        guard pollTimer == nil else { return }

        // pollInterval/6 = 5s leeway at the shipped 30s interval, letting the
        // OS coalesce the fallback tick with other wakeups.
        let interval = tracksAppWindows ? min(3, pollInterval) : pollInterval
        pollTimer = Timer.publish(every: interval, tolerance: interval / 6, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in self?.checkFullScreenState() }
    }

    private func stopPolling() {
        pollTimer?.cancel()
        pollTimer = nil
    }

    public func stop() {
        stopPolling()
        removeMouseUpMonitors()
        cancellables.removeAll()
    }

    // MARK: - Detection

    private func checkFullScreenState() {
        let screens = NSScreen.screens
        let screenFrames: [(id: CGDirectDisplayID, frame: CGRect)] = screens.compactMap { screen in
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else {
                return nil
            }
            return (id, CGDisplayBounds(id))
        }
        // CG bounds are top-left origin, so the notch inset comes off the top edge.
        let safeAreaFrames: [CGDirectDisplayID: CGRect] = Dictionary(uniqueKeysWithValues: screens.compactMap { screen in
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else {
                return nil
            }
            let bounds = CGDisplayBounds(id)
            let top = screen.safeAreaInsets.top
            return (id, CGRect(x: bounds.minX, y: bounds.minY + top, width: bounds.width, height: bounds.height - top))
        })

        detect(
            screenFrames: screenFrames,
            safeAreaFrames: safeAreaFrames,
            screensHaveSeparateSpaces: NSScreen.screensHaveSeparateSpaces,
            systemFullScreen: NSApp.currentSystemPresentationOptions.contains(.fullScreen)
        ) {
            CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        }
    }

    /// `windowList` is only fetched when the result depends on it; nil means the window server gave no list.
    func detect(
        screenFrames: [(id: CGDirectDisplayID, frame: CGRect)],
        safeAreaFrames: [CGDirectDisplayID: CGRect],
        screensHaveSeparateSpaces: Bool,
        systemFullScreen: Bool,
        windowList: () -> [[String: Any]]?
    ) {
        var result = Dictionary(uniqueKeysWithValues: screenFrames.map { ($0.id, false) })
        var occlusion = result
        var fractions = Dictionary(uniqueKeysWithValues: screenFrames.map { ($0.id, CGFloat.zero) })

        if !screensHaveSeparateSpaces {
            for key in result.keys {
                result[key] = systemFullScreen; occlusion[key] = systemFullScreen; fractions[key] = systemFullScreen ? 1 : 0
            }
            // Only the app-window opt-in may scan here; otherwise the system flag is the whole answer.
            guard tracksAppWindows else {
                updateIfChanged(result, occlusion, fractions)
                return
            }
        }

        guard let windowList = windowList() else {
            for key in result.keys {
                result[key] = systemFullScreen; occlusion[key] = systemFullScreen; fractions[key] = systemFullScreen ? 1 : 0
            }
            updateIfChanged(result, occlusion, fractions)
            return
        }

        scanWindows(windowList, screenFrames: screenFrames, safeAreaFrames: safeAreaFrames, fullScreen: result)
    }

    /// Shared scan for full-screen, coverage and any-window policies; metadata only, no screen capture.
    func scanWindows(
        _ windowList: [[String: Any]],
        screenFrames: [(id: CGDirectDisplayID, frame: CGRect)],
        safeAreaFrames: [CGDirectDisplayID: CGRect] = [:],
        fullScreen: [CGDirectDisplayID: Bool] = [:]
    ) {
        var result = fullScreen
        let occlusion = Dictionary(uniqueKeysWithValues: screenFrames.map { ($0.id, false) })
        let fractions = Dictionary(uniqueKeysWithValues: screenFrames.map { ($0.id, CGFloat.zero) })
        // Clipped window rectangles per display, used for the union-area
        // occlusion test after the full-screen pass.
        var windowsByScreen: [CGDirectDisplayID: [CGRect]] = [:]
        var windowsByOwner: [CGDirectDisplayID: [Int: [CGRect]]] = [:]
        var systemPreviewFrames: [CGRect] = []

        // `layer == 0` is what keeps our own surfaces out: wallpapers sit at desktopWindow-1
        // and desktopIconWindow+1, overlays at +2, so none can occlude itself into a pause.
        // Our ordinary windows are layer 0 and cover the desktop like any other app's.
        for info in windowList {
            guard let boundsDict = info[kCGWindowBounds as String] as? [String: CGFloat],
                  let layer = info[kCGWindowLayer as String] as? Int,
                  layer == 0
            else { continue }

            let ownerName = info[kCGWindowOwnerName as String] as? String ?? ""
            if Self.shouldExcludeWindowOwner(ownerName) {
                continue
            }

            // Transparent panels (e.g. invisible overlays) don't occlude the
            // wallpaper, so they must not count toward coverage/occlusion.
            if let alpha = info[kCGWindowAlpha as String] as? Double, alpha < 0.1 {
                continue
            }

            let windowFrame = CGRect(
                x: boundsDict["X"] ?? 0,
                y: boundsDict["Y"] ?? 0,
                width: boundsDict["Width"] ?? 0,
                height: boundsDict["Height"] ?? 0
            )

            // Stage Manager keeps parked app previews at layer zero and "onscreen".
            // The list is front-to-back: only mask previews behind their system surface.
            if ownerName == "WindowManager" {
                systemPreviewFrames.append(windowFrame)
                continue
            }
            if systemPreviewFrames.contains(where: { $0.contains(windowFrame) }) {
                continue
            }

            for (screenID, cgScreenFrame) in screenFrames {
                let intersection = windowFrame.intersection(cgScreenFrame)
                guard !intersection.isNull, !intersection.isEmpty else { continue }
                if Self.windowFillsDisplay(windowFrame, display: cgScreenFrame, safeArea: safeAreaFrames[screenID] ?? cgScreenFrame) {
                    result[screenID] = true
                }
                windowsByScreen[screenID, default: []].append(intersection)
                if let pid = info[kCGWindowOwnerPID as String] as? Int {
                    windowsByOwner[screenID, default: [:]][pid, default: []].append(windowFrame)
                }
            }
        }

        for (screenID, cgScreenFrame) in screenFrames where result[screenID] != true {
            let safeArea = safeAreaFrames[screenID] ?? cgScreenFrame
            if windowsByOwner[screenID, default: [:]].values.contains(where: {
                $0.count > 1 && Self.windowsFillDisplay($0, display: cgScreenFrame, safeArea: safeArea)
            }) {
                result[screenID] = true
            }
        }

        // Must stay synchronous: callers read the published state in the same turn.
        applyOcclusionScan(
            fullScreen: result,
            seedOcclusion: occlusion,
            seedFractions: fractions,
            coverage: Self.unionCoverage(windowsByScreen: windowsByScreen, screenFrames: screenFrames)
        )
    }

    /// Raw (unquantized) union-coverage fraction per display.
    private static func unionCoverage(
        windowsByScreen: [CGDirectDisplayID: [CGRect]],
        screenFrames: [(id: CGDirectDisplayID, frame: CGRect)]
    ) -> [CGDirectDisplayID: CGFloat] {
        var coverage: [CGDirectDisplayID: CGFloat] = [:]
        for (screenID, cgScreenFrame) in screenFrames {
            let screenArea = cgScreenFrame.width * cgScreenFrame.height
            guard screenArea > 0 else { continue }
            let rects = windowsByScreen[screenID] ?? []
            coverage[screenID] = unionArea(of: rects) / screenArea
        }
        return coverage
    }

    private func applyOcclusionScan(
        fullScreen: [CGDirectDisplayID: Bool],
        seedOcclusion: [CGDirectDisplayID: Bool],
        seedFractions: [CGDirectDisplayID: CGFloat],
        coverage: [CGDirectDisplayID: CGFloat]
    ) {
        var occlusion = seedOcclusion
        var fractions = seedFractions
        for (screenID, fraction) in coverage {
            // Floor, not round, so a quantized value never exceeds true coverage - rounding
            // would shift the policy's 0.5/0.4 thresholds to ~0.475/0.375.
            let quantized = (fraction / Self.occlusionFractionStep + 1e-9).rounded(.down) * Self.occlusionFractionStep
            fractions[screenID] = min(1, max(0, quantized))
            occlusion[screenID] = fraction >= 0.85
        }
        updateIfChanged(fullScreen, occlusion, fractions, appWindows: coverage.mapValues { $0 > 0 })
    }

    /// Union area, overlaps counted once: sweep the compressed x-edges and merge the
    /// active y-intervals per strip. Only the largest `occlusionWindowCap` rects.
    nonisolated static func unionArea(of rects: [CGRect]) -> CGFloat {
        let rects = rects
            .filter { $0.width > 0 && $0.height > 0 }
            .sorted { ($0.width * $0.height) > ($1.width * $1.height) }
            .prefix(occlusionWindowCap)
        guard !rects.isEmpty else { return 0 }

        var xSet = Set<CGFloat>()
        for r in rects {
            xSet.insert(r.minX); xSet.insert(r.maxX)
        }
        let xs = xSet.sorted()

        var area: CGFloat = 0
        var intervals: [(lo: CGFloat, hi: CGFloat)] = []
        for i in 0 ..< (xs.count - 1) {
            let x0 = xs[i], x1 = xs[i + 1]
            let w = x1 - x0
            if w <= 0 {
                continue
            }
            // Strips never straddle an x-edge, so a rect is active for the
            // whole strip or none of it.
            intervals.removeAll(keepingCapacity: true)
            for r in rects where r.minX <= x0 && x1 <= r.maxX {
                intervals.append((r.minY, r.maxY))
            }
            if intervals.isEmpty {
                continue
            }
            intervals.sort { $0.lo < $1.lo }
            var covered: CGFloat = 0
            var runLo = intervals[0].lo
            var runHi = intervals[0].hi
            for interval in intervals.dropFirst() {
                if interval.lo <= runHi {
                    runHi = max(runHi, interval.hi)
                } else {
                    covered += runHi - runLo
                    runLo = interval.lo
                    runHi = interval.hi
                }
            }
            covered += runHi - runLo
            area += w * covered
        }
        return area
    }

    private func updateIfChanged(
        _ newFullScreen: [CGDirectDisplayID: Bool],
        _ newOcclusion: [CGDirectDisplayID: Bool],
        _ newFractions: [CGDirectDisplayID: CGFloat],
        appWindows: [CGDirectDisplayID: Bool] = [:]
    ) {
        if appWindows != appWindowScreens {
            appWindowScreens = appWindows
        }
        if newFullScreen != hiddenScreens {
            hiddenScreens = newFullScreen
        }
        if newOcclusion != occludedScreens {
            occludedScreens = newOcclusion
        }
        if newFractions != occlusionFractions {
            occlusionFractions = newFractions
        }
    }

    // MARK: - Public API

    public func isDesktopHidden(for screenID: CGDirectDisplayID) -> Bool {
        hiddenScreens[screenID] ?? false
    }

    public func isDesktopOccluded(for screenID: CGDirectDisplayID) -> Bool {
        occludedScreens[screenID] ?? false
    }

    public func occlusionFraction(for screenID: CGDirectDisplayID) -> Double {
        Double(occlusionFractions[screenID] ?? 0)
    }

    public func checkNow() {
        checkFullScreenState()
    }
}
