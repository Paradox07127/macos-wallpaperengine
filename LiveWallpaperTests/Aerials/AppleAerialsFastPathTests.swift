import Foundation
import LiveWallpaperCore
import Testing
@testable import LiveWallpaper

/// Without host entitlements these checks can go false-green; machines without the
/// store skip the dependent cases.
struct AppleAerialsFastPathTests {
    /// The user-picked Aerials folder is the enumeration root, and
    /// `FileManager.enumerator(at:)` yields nothing when that root is a symlink.
    @Test("A recursive scan rooted at a symlink still finds the .mov files")
    func recursiveScanThroughSymlinkRoot() throws {
        let fixture = try makeMovFixture()
        defer { fixture.cleanup() }

        let assets = try AppleAerialsLibrary.scanAssets(
            in: fixture.link, recursively: true, bookmarkCreator: { _ in Data() }
        )

        #expect(assets.map(\.id) == ["clip"])
    }

    private func makeMovFixture() throws -> (directory: URL, link: URL, cleanup: () -> Void) {
        let fileManager = FileManager.default
        let directory = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let nested = directory.appendingPathComponent("nested", isDirectory: true)
        try fileManager.createDirectory(at: nested, withIntermediateDirectories: true)
        try Data([0x00]).write(to: nested.appendingPathComponent("clip.mov"))
        let link = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fileManager.createSymbolicLink(at: link, withDestinationURL: directory)
        return (directory, link, {
            try? fileManager.removeItem(at: link)
            try? fileManager.removeItem(at: directory)
        })
    }

    @Test("Duplicate ids in entries.json keep the first entry's metadata")
    func duplicateEntryIDsKeepFirst() {
        let json = #"{"entries":[{"id":"A","accessibilityLabel":"First"},{"id":"A","accessibilityLabel":"Second"}]}"#
        let metadata = AppleAerialsLibrary.metadataByAssetID(from: Data(json.utf8))

        #expect(metadata["A"]?.displayName == "First")
    }

    @Test("Fast path authorizes + populates assets with no folder-grant")
    @MainActor
    func fastPathPopulatesAssets() async {
        guard AppleAerialsLibrary.defaultReadableDirectory() != nil else {
            return
        }
        let library = AppleAerialsLibrary()
        #expect(library.isAuthorized, "standard store should authorize without a Powerbox grant")
        await library.refresh()
        #expect(library.lastScanError == nil, "scan error: \(String(describing: library.lastScanError))")
        #expect(!library.assets.isEmpty, "fast path should discover aerials from the standard store")
    }
}
