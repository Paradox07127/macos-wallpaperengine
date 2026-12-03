import LiveWallpaperCore
import Testing

@MainActor
@Suite("WallpaperPlaybackStateMachine")
struct WallpaperPlaybackStateMachineTests {
    private static let qualityClean = WallpaperPolicyDecision(profile: .quality)
    private static let suspendedSafety = WallpaperPolicyDecision(
        profile: .suspended,
        suspendReasons: [.thermal, .memoryPressure]
    )

    @Test("userPause survives subsequent policy changes")
    func pauseSurvivesPolicyChanges() {
        let machine = WallpaperPlaybackStateMachine(userIntendsToPlay: true)
        machine.userPause()
        machine.policyChanged(Self.suspendedSafety)
        machine.policyChanged(Self.qualityClean)
        #expect(machine.userIntendsToPlay == false)
        #expect(machine.outputs.userPaused == true)
        #expect(machine.outputs.effectiveProfile == .suspended)
    }
}
