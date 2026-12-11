#if !LITE_BUILD
import Foundation
import Testing
@testable import LiveWallpaper

@Suite("WPE engine-assets installation and update state", .serialized)
struct WPEEngineAssetsInstallerTests {
    // MARK: - Update must run SteamCMD, not re-link the folder already on disk

    private actor Flag {
        var raised = false

        func raise() {
            raised = true
        }
    }

    @MainActor
    private func makeDoctorWithInstallOnDisk(
        function: String = #function
    ) throws -> (doctor: SteamCMDDoctorService, directory: URL) {
        let scratch = try TestScratch.defaultsSuite(
            prefix: "LiveWallpaperTests.WPEEngineAssetsInstaller", function: function
        )
        let doctor = SteamCMDDoctorService(defaults: scratch.defaults)
        let steamRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("WPEEngineAssetsInstaller-\(UUID().uuidString)", isDirectory: true)
        let assets = WPEEngineAssetsLibrary.sharedLibraryInstallRoot(steamRoot: steamRoot)
            .appendingPathComponent("assets", isDirectory: true)
        try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
        do {
            try Data().write(to: assets.appendingPathComponent("shaders.txt"))
            doctor.workdirBookmarkData = try steamRoot.bookmarkData()
        } catch {
            try? FileManager.default.removeItem(at: steamRoot)
            throw error
        }
        doctor.binaryPath = "/tmp/steamcmd"
        doctor.username = "someone"
        return (doctor, steamRoot)
    }

    @Test("Update with a managed install on disk runs SteamCMD instead of re-linking the folder")
    @MainActor
    func updateWithManagedInstallReachesConnector() async throws {
        let (doctor, steamRoot) = try makeDoctorWithInstallOnDisk()
        defer { try? FileManager.default.removeItem(at: steamRoot) }
        let installer = WPEEngineAssetsInstaller(
            managedStateForTesting: (hasManagedInstall: true, installedBuildID: nil)
        )
        let installCalled = Flag()
        installer.download(using: doctor) { _, _, _, _ in
            await installCalled.raise()
            return .failure(.fixture())
        }
        while installer.isBusy {
            await Task.yield()
        }

        #expect(await installCalled.raised)
    }

    @Test("An install the connector cancelled reports the cancellation, not an unrecognized Steam response")
    @MainActor
    func connectorCancellationReportsCancelled() async throws {
        let (doctor, steamRoot) = try makeDoctorWithInstallOnDisk()
        defer { try? FileManager.default.removeItem(at: steamRoot) }
        let installer = WPEEngineAssetsInstaller(
            managedStateForTesting: (hasManagedInstall: true, installedBuildID: nil)
        )
        installer.download(using: doctor) { _, _, _, _ in
            .success(SteamEngineAssetsResult(outcome: .cancelled, assetsPath: nil, buildID: nil, diagnosticTail: ""))
        }
        while installer.isBusy {
            await Task.yield()
        }

        #expect(installer.phase == .failed(String(localized: "Download cancelled.", bundle: .appLanguage)))
    }

    @Test("Control: a first download links the folder already on disk without running SteamCMD")
    @MainActor
    func firstDownloadAdoptsInstallOnDisk() async throws {
        let (doctor, steamRoot) = try makeDoctorWithInstallOnDisk()
        defer { try? FileManager.default.removeItem(at: steamRoot) }
        let installer = WPEEngineAssetsInstaller(
            managedStateForTesting: (hasManagedInstall: false, installedBuildID: nil)
        )
        defer {
            SettingsManager.shared.clearWPEEngineAssetsBookmark()
            SettingsManager.shared.wpeEngineAssetsManagedBuildID = nil
        }
        let installCalled = Flag()
        installer.download(using: doctor) { _, _, _, _ in
            await installCalled.raise()
            return .failure(.fixture())
        }
        while installer.isBusy {
            await Task.yield()
        }

        #expect(await !installCalled.raised)
        #expect(installer.hasManagedInstall)
    }

    @Test("Control: satisfied preconditions do enter .checking, and cancel restores idle")
    @MainActor
    func updateCheckWithSatisfiedPreconditionsGoesBusyAndCancelRecovers() {
        let installer = WPEEngineAssetsInstaller(
            managedStateForTesting: (hasManagedInstall: true, installedBuildID: "10")
        )
        installer.checkForUpdate(binaryResolvable: true) { _ in
            // Never resolves within the test; cancel() must be what recovers.
            try? await Task.sleep(nanoseconds: 60_000_000_000)
            return .failure(.fixture())
        }
        #expect(installer.isBusy)
        #expect(installer.phase == .checking)
        #expect(installer.updateCheckOutcome == .checking)

        installer.cancel()
        #expect(installer.isBusy == false)
        #expect(installer.phase == .idle)
        #expect(installer.updateCheckOutcome == .notChecked)
    }
}
#endif
