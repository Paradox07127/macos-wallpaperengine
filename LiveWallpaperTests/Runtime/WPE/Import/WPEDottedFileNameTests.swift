#if !LITE_BUILD
import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import Testing

@Suite("WPE names containing consecutive dots", .serialized) @MainActor
struct WPEDottedFileNameTests {
    private func makeFolder(named name: String = UUID().uuidString, manifest: String) throws -> URL {
        let parent = FileManager.default.temporaryDirectory
            .appendingPathComponent("wpe-dotted-\(UUID())", isDirectory: true)
        let folder = parent.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(manifest.utf8).write(to: folder.appendingPathComponent("project.json"))
        return folder
    }

    @Test func videoWithDoubleDotFileNameImports() async throws {
        let folder = try makeFolder(manifest: #"{"title":"light like feather","file":"light like feather..mp4","type":"Video"}"#)
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        try Data([0]).write(to: folder.appendingPathComponent("light like feather..mp4"))
        let service = WallpaperEngineImportService(
            validateVideo: { _ in },
            makeBookmark: { try? $0.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil) }
        )
        let result = try await service.importProject(folder: folder)
        guard case .ready(.video, _) = result else {
            Issue.record("Expected a ready video import, got \(result)")
            return
        }
    }

    @Test func traversalEntryStillRejected() throws {
        for file in ["../x.mp4", "a/../b.mp4", "a/..", "..", "/abs.mp4"] {
            let folder = try makeFolder(manifest: #"{"file":"\#(file)","type":"video"}"#)
            defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
            #expect(throws: WPEProjectError.self, "\(file) must stay rejected") {
                try WallpaperEngineProject.read(from: folder)
            }
        }
    }
}
#endif
