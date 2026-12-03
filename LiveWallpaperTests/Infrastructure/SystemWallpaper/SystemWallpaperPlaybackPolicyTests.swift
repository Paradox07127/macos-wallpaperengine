import Foundation
import Testing

@testable import LiveWallpaper

@Suite("System wallpaper playback policy")
struct SystemWallpaperPlaybackPolicyTests {
    @Test("Ease to a still applies on the desktop but never on the lock screen")
    func stillOnDesktopOnlyOffLockScreen() {
        let desktop = PlaybackPolicyInput(
            thermalState: .nominal,
            onBattery: false,
            lowPowerMode: false,
            systemRequestedPause: false,
            isLockScreen: false,
            playbackMode: .stillOnDesktop
        )
        #expect(PlaybackPolicy.tier(for: desktop) == .minimal)
        #expect(PlaybackPolicy.rate(for: .minimal) == 0)

        var locked = desktop
        locked.isLockScreen = true
        #expect(PlaybackPolicy.tier(for: locked) == .full, "the lock screen is the one moment the system wants motion")
    }
    private func input(
        thermal: ProcessInfo.ThermalState = .nominal,
        battery: Bool = false,
        lowPower: Bool = false,
        paused: Bool = false
    ) -> PlaybackPolicyInput {
        PlaybackPolicyInput(
            thermalState: thermal,
            onBattery: battery,
            lowPowerMode: lowPower,
            systemRequestedPause: paused
        )
    }

    @Test("A system pause request outranks every other signal")
    func systemPauseWins() {
        #expect(PlaybackPolicy.tier(for: input(paused: true)) == .paused)
        #expect(PlaybackPolicy.tier(for: input(thermal: .nominal, paused: true)) == .paused)
    }

    @Test("Thermal pressure steps the tier down")
    func thermalLadder() {
        #expect(PlaybackPolicy.tier(for: input(thermal: .critical)) == .paused)
        #expect(PlaybackPolicy.tier(for: input(thermal: .serious)) == .minimal)
        #expect(PlaybackPolicy.tier(for: input(thermal: .fair)) == .reduced)
        #expect(PlaybackPolicy.tier(for: input(thermal: .nominal)) == .full)
    }
}
