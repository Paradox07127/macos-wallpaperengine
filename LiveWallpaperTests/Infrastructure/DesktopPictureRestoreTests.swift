import AppKit
import Foundation
@testable import LiveWallpaper
import Testing

@MainActor
@Suite("Desktop picture restore")
struct DesktopPictureRestoreTests {
    @MainActor
    private final class Workspace {
        var current: URL?
        var installed: [URL] = []
    }

    private let workspace = Workspace()
    private let suiteName: String
    private let defaults: UserDefaults
    private let restorer: DesktopPictureRestorer
    private let capture = DesktopPictureFrameExtractor.picturesDirectory
        .appendingPathComponent("LiveWallpaper_LockScreen_1_\(UUID().uuidString).png")

    init(function: String = #function) throws {
        let suite = try TestScratch.defaultsSuite(prefix: "DesktopPictureRestoreTests", function: function)
        suiteName = suite.name
        defaults = suite.defaults
        let workspace = workspace
        restorer = DesktopPictureRestorer(
            defaults: defaults,
            currentPicture: { _ in workspace.current },
            install: { url, _ in
                workspace.installed.append(url)
                workspace.current = url
            }
        )
    }

    @Test("Quitting after a capture puts the user's own picture back and forgets it")
    func captureThenQuitRestores() throws {
        let screen = try #require(NSScreen.screens.first)
        let original = try makeOriginal()
        defer { cleanUp(original) }
        workspace.current = original

        restorer.rememberOriginal(for: screen)
        workspace.current = capture
        restorer.restoreOriginal(for: screen)

        #expect(workspace.installed == [original], "the captured frame stayed as the desktop picture")
        #expect(workspace.current == original)
        #expect(defaults.dictionaryRepresentation().keys.allSatisfy { !$0.hasPrefix("desktopPictureOriginal.") })
    }

    @Test("A picture the user chose after the capture is left alone and the record is dropped")
    func userChangedPictureIsKept() throws {
        let screen = try #require(NSScreen.screens.first)
        let original = try makeOriginal()
        let chosen = try makeOriginal()
        defer {
            cleanUp(original)
            cleanUp(chosen)
        }
        workspace.current = original
        restorer.rememberOriginal(for: screen)
        workspace.current = capture

        workspace.current = chosen
        restorer.restoreOriginal(for: screen)
        workspace.current = capture
        restorer.restoreOriginal(for: screen)

        #expect(workspace.installed.isEmpty, "the user's own later choice was overwritten")
    }

    @Test("A picture that is already one of our captures is never remembered")
    func captureIsNotRemembered() throws {
        let screen = try #require(NSScreen.screens.first)
        defer { defaults.removePersistentDomain(forName: suiteName) }
        workspace.current = capture

        restorer.rememberOriginal(for: screen)
        restorer.restoreOriginal(for: screen)

        #expect(workspace.installed.isEmpty, "a capture was restored as if it were the user's picture")
        #expect(defaults.dictionaryRepresentation().keys.allSatisfy { !$0.hasPrefix("desktopPictureOriginal.") })
    }

    @Test("An original that was deleted is not installed and the record is dropped")
    func deletedOriginalIsNotRestored() throws {
        let screen = try #require(NSScreen.screens.first)
        let original = try makeOriginal()
        defer { cleanUp(original) }
        workspace.current = original
        restorer.rememberOriginal(for: screen)
        workspace.current = capture
        try FileManager.default.removeItem(at: original)

        restorer.restoreOriginal(for: screen)
        try Data().write(to: original)
        restorer.restoreOriginal(for: screen)

        #expect(workspace.installed.isEmpty, "a missing original was installed or its record outlived the first restore")
    }

    private func makeOriginal() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("original-\(UUID().uuidString).png")
        try Data().write(to: url)
        return url
    }

    private func cleanUp(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
        defaults.removePersistentDomain(forName: suiteName)
    }
}
