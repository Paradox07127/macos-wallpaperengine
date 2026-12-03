import AppKit
import Foundation
import LiveWallpaperCore

enum ApplicationPerformanceRuleEngine {
    /// Evaluates configured application rules without enumerating processes unless required.
    @MainActor
    static func evaluate(for settings: GlobalSettings) -> (shouldPause: Bool, frontmostExcluded: Bool, shouldMuteAudio: Bool) {
        let rules = settings.applicationPerformanceRules
        guard !rules.isEmpty else { return (false, false, false) }
        return evaluate(
            frontmostBundleID: NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
            rules: rules,
            runningBundleIDs: { Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)) }
        )
    }

    /// Snapshot running processes at most once, and only if no frontmost rule already pauses.
    static func evaluate(
        frontmostBundleID: String?,
        rules: [ApplicationPerformanceRule],
        runningBundleIDs: () -> Set<String>
    ) -> (shouldPause: Bool, frontmostExcluded: Bool, shouldMuteAudio: Bool) {
        var pause = false
        var excluded = false
        var mute = false
        var needsRunningApps = false
        for rule in rules {
            switch rule.trigger {
            case .frontmost:
                pause = pause || rule.bundleID == frontmostBundleID
            case .neverPause:
                excluded = excluded || rule.bundleID == frontmostBundleID
            case .running:
                needsRunningApps = true
            case .muteWhileFrontmost:
                mute = mute || rule.bundleID == frontmostBundleID
            }
        }
        if !pause, needsRunningApps {
            let running = runningBundleIDs()
            pause = rules.contains { $0.trigger == .running && running.contains($0.bundleID) }
        }
        return (pause, excluded, mute && !pause)
    }
}
