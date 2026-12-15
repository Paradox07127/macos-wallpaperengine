import AppKit
import Foundation
import LiveWallpaperCore
import Testing
@testable import LiveWallpaper

extension WallpaperPolicyInputs {
    static func test(
        powerSource: PowerMonitor.PowerSource = .external,
        isHiddenByFullScreen: Bool = false,
        isWindowOccluding: Bool = false,
        isApplicationRuleActive: Bool = false,
        thermalState: ProcessInfo.ThermalState = .nominal,
        isUserAbsent: Bool = false,
        memoryPressureLevel: SystemMemoryPressureLevel = .normal,
        isLowPowerMode: Bool = false,
        systemPrefersReducedResourceUsage: Bool = false,
        respondsToThermalThrottle: Bool = true
    ) -> WallpaperPolicyInputs {
        WallpaperPolicyInputs(
            powerSource: powerSource,
            isHiddenByFullScreen: isHiddenByFullScreen,
            isWindowOccluding: isWindowOccluding,
            isApplicationRuleActive: isApplicationRuleActive,
            thermalState: thermalState,
            isUserAbsent: isUserAbsent,
            memoryPressureLevel: memoryPressureLevel,
            isLowPowerMode: isLowPowerMode,
            systemPrefersReducedResourceUsage: systemPrefersReducedResourceUsage,
            respondsToThermalThrottle: respondsToThermalThrottle
        )
    }
}

@Suite("WallpaperPolicyEngine thermal state")
struct WallpaperPolicyEngineThermalTests {
    @Test("Thermal state participates in every power and fullscreen profile decision")
    func thermalStatePowerAndFullscreenMatrix() {
        let settings = GlobalSettings(pauseOnFullScreen: true)
        let thermalExpectations: [(state: ProcessInfo.ThermalState, suspends: Bool)] = [
            (.nominal, false),
            (.fair, false),
            // `.serious` throttles instead of suspending: a busy scene sits near it in
            // ordinary use, so suspending there would stop wallpapers with no opt-out.
            (.serious, false),
            (.critical, true),
        ]
        let powerSources: [PowerMonitor.PowerSource] = [
            .external,
            .battery(level: 0.80),
        ]
        let fullscreenStates = [false, true]

        for thermalExpectation in thermalExpectations {
            for powerSource in powerSources {
                for isHiddenByFullScreen in fullscreenStates {
                    let profile = WallpaperPolicyEngine.decision(
                        inputs: .test(
                            powerSource: powerSource,
                            isHiddenByFullScreen: isHiddenByFullScreen,
                            thermalState: thermalExpectation.state
                        ),
                        settings: settings
                    ).profile

                    let expectedProfile: WallpaperPerformanceProfile =
                        (isHiddenByFullScreen || thermalExpectation.suspends) ? .suspended : .quality

                    #expect(
                        profile == expectedProfile,
                        "thermal=\(thermalExpectation.state) power=\(powerSource) fs=\(isHiddenByFullScreen) -> expected \(expectedProfile), got \(profile)"
                    )
                }
            }
        }
    }

    @Test("Critical memory pressure suspends regardless of other signals")
    func criticalMemoryPressureSuspends() {
        let settings = GlobalSettings(pauseOnFullScreen: false)

        let decision = WallpaperPolicyEngine.decision(
            inputs: .test(memoryPressureLevel: .critical),
            settings: settings
        )

        #expect(decision.profile == .suspended)
        #expect(decision.suspendReasons == [.memoryPressure])
    }

    @Test("Serious heat suspends a session with no throttle knob instead of no-oping")
    func seriousThermalEscalatesWhenThrottleHasNoConsumer() {
        let settings = GlobalSettings()

        // Video: nothing consumes the throttle tier, so it must suspend — the
        // pre-throttle behaviour, not silence.
        let video = WallpaperPolicyEngine.decision(
            inputs: .test(thermalState: .serious, respondsToThermalThrottle: false),
            settings: settings
        )
        #expect(video.profile == .suspended)
        #expect(video.suspendReasons == [.thermal])

        // Scene: it sheds load itself, so serious stays a throttle.
        let scene = WallpaperPolicyEngine.decision(
            inputs: .test(thermalState: .serious, respondsToThermalThrottle: true),
            settings: settings
        )
        #expect(scene.profile == .quality)
        #expect(scene.throttleReasons == [.thermal])
    }
}
