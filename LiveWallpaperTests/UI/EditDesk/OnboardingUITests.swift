import CoreGraphics
import Foundation
@testable import LiveWallpaper
import Testing

/// Covers the floating guide, replay entry points and the separate Steam setup form.
@Suite("Edit Desk onboarding UI")
struct OnboardingUITests {
    private static let wizard = "LiveWallpaper/Views/EditDesk/Onboarding/SteamWizard.swift"

    @Test("The wizard's primary step is the first thing a download still lacks")
    @MainActor
    func wizardStepFollowsTheFirstBlocker() {
        let table: [(SteamCMDDoctorService.DownloadBlocker?, Bool, SteamWizardStep)] = [
            (.steamCMD, false, .installSteamCMD),
            (.library, false, .chooseLibrary),
            (.account, false, .signIn),
            (.session, false, .signIn),
            (nil, false, .signIn),
            (nil, true, .done),
        ]
        for (blocker, isConfirmed, expected) in table {
            #expect(
                SteamWizardStep.make(blocker: blocker, isConfirmed: isConfirmed) == expected,
                Comment(rawValue: "\(String(describing: blocker)), confirmed \(isConfirmed)")
            )
        }
    }

    // MARK: Tokens

}
