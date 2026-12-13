import Foundation
import LiveWallpaperCore
import Testing
@testable import LiveWallpaper

@MainActor
@Suite("WallpaperPlaybackStateMachine differential vs WallpaperPolicyEngine")
struct WallpaperPlaybackStateMachineDifferentialTests {
    /// The engine is the oracle: a red here means the machine is wrong, and the
    /// engine must not be changed to make it pass.
    @Test("Machine mirrors the engine across the full input lattice")
    func machineMirrorsEngineAcrossInputLattice() {
        let settings = GlobalSettings(
            globalPauseOnBattery: true,
            pauseOnFullScreen: true,
            pauseOnWindowOcclusion: true,
            pauseInLowPowerMode: true
        )
        let thermalStates: [ProcessInfo.ThermalState] = [.nominal, .fair, .serious, .critical]
        let bools = [false, true]
        // One machine across the whole sweep: also proves policy events never
        // disturb the stored intent.
        let machine = WallpaperPlaybackStateMachine(userIntendsToPlay: true)
        var combinations = 0

        for thermalState in thermalStates {
            for memoryLevel in SystemMemoryPressureLevel.allCases {
                for isOnBattery in bools {
                    for isHiddenByFullScreen in bools {
                        for isWindowOccluding in bools {
                            for isApplicationRuleActive in bools {
                                for isUserAbsent in bools {
                                    for isLowPowerMode in bools {
                                        let inputs = WallpaperPolicyInputs(
                                            powerSource: isOnBattery ? .battery(level: 0.5) : .external,
                                            isHiddenByFullScreen: isHiddenByFullScreen,
                                            isWindowOccluding: isWindowOccluding,
                                            isApplicationRuleActive: isApplicationRuleActive,
                                            thermalState: thermalState,
                                            isUserAbsent: isUserAbsent,
                                            memoryPressureLevel: memoryLevel,
                                            isLowPowerMode: isLowPowerMode
                                        )
                                        let decision = WallpaperPolicyEngine.decision(
                                            inputs: inputs,
                                            settings: settings
                                        )
                                        let outputs = machine.policyChanged(decision)
                                        combinations += 1

                                        let label = "thermal=\(thermalState) memory=\(memoryLevel) "
                                            + "battery=\(isOnBattery) fs=\(isHiddenByFullScreen) "
                                            + "occl=\(isWindowOccluding) appRule=\(isApplicationRuleActive) "
                                            + "absent=\(isUserAbsent) lpm=\(isLowPowerMode)"
                                        #expect(
                                            outputs.policyProfile == decision.profile,
                                            "policyProfile diverged: \(label)"
                                        )
                                        #expect(
                                            outputs.suspendReasons == decision.suspendReasons,
                                            "suspendReasons diverged: \(label)"
                                        )
                                        #expect(
                                            outputs.throttleActive == !decision.throttleReasons.isEmpty,
                                            "throttleActive diverged: \(label)"
                                        )
                                        #expect(
                                            machine.userIntendsToPlay,
                                            "policy event rewrote intent: \(label)"
                                        )
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        #expect(combinations == 768)
    }
}
