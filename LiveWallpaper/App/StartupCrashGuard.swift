import Foundation

struct StartupCrashGuard {
    static let unfinishedLaunchCount = "StartupCrashGuard.unfinishedLaunchCount"

    let defaults: UserDefaults
    let threshold: Int

    /// true = the previous `threshold` launches neither stayed up nor quit normally, so skip restoring wallpapers.
    func beginLaunch() -> Bool {
        let count = defaults.integer(forKey: Self.unfinishedLaunchCount)
        if count >= threshold {
            markStable()
            return true
        }
        defaults.set(count + 1, forKey: Self.unfinishedLaunchCount)
        // A wallpaper that crashes the app can kill it before the asynchronous defaults flush.
        defaults.synchronize()
        return false
    }

    func markStable() {
        defaults.set(0, forKey: Self.unfinishedLaunchCount)
    }
}
