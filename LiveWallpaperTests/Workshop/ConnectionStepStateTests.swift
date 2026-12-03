#if !LITE_BUILD
import Foundation
@testable import LiveWallpaper
import SwiftUI
import Testing

@Suite("Workshop connection step state", .serialized)
@MainActor
struct ConnectionStepStateTests {
    private func makeService(function: String = #function) throws -> (SteamCMDDoctorService, UserDefaults) {
        let scratch = try TestScratch.defaultsSuite(
            prefix: "LiveWallpaperTests.ConnectionStepState", function: function
        )
        let service = SteamCMDDoctorService(defaults: scratch.defaults)
        return (service, scratch.defaults)
    }

    @Test("A binding carried across launches does not offer to install again")
    func boundBinarySurvivesRelaunchWithoutOfferingInstall() throws {
        let (service, _) = try makeService()
        service.binaryPath = "/tmp/steamcmd"

        #expect(service.isBinaryPresumedReady)   // the UI still offers "Change"
    }

    @Test("Green probes cannot outrank a library grant that no longer resolves")
    func unresolvableLibraryGrantIsNotReady() throws {
        let (service, _) = try makeService()
        service.workdirBookmarkData = Data([0x01])
        service.binaryPath = "/tmp/steamcmd"
        service.setProbe(.binaryIdentity, status: .green(detail: "ok"))
        service.username = "someone"
        service.setProbe(.cachedLogin, status: .green(detail: "someone"))

        #expect(service.libraryStepState == .attention)
        #expect(service.steamLibraryAndAccountState == .attention)
    }
}
#endif
