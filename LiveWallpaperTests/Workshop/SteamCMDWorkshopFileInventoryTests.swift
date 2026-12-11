#if !LITE_BUILD
import Foundation
@testable import LiveWallpaper
import Testing

@Suite("SteamCMD Workshop file inventory")
struct SteamCMDWorkshopFileInventoryTests {
    private let fileManager = FileManager.default

    private func makeSteamRoot() throws -> (root: URL, content: URL) {
        let root = fileManager.temporaryDirectory
            .appendingPathComponent("WorkshopFileInventory-\(UUID().uuidString)", isDirectory: true)
        let content = root.appendingPathComponent("steamapps/workshop/content/431960", isDirectory: true)
        try fileManager.createDirectory(at: content, withIntermediateDirectories: true)
        return (root, content)
    }

    private func makeItem(_ id: String, in content: URL, withProjectJSON: Bool = true) throws -> URL {
        let item = content.appendingPathComponent(id, isDirectory: true)
        try fileManager.createDirectory(at: item, withIntermediateDirectories: true)
        if withProjectJSON {
            try Data("{}".utf8).write(to: item.appendingPathComponent("project.json"))
        }
        return item
    }

    @Test("A numeric item folder with a regular project.json is listed")
    func listsValidItem() throws {
        let steam = try makeSteamRoot()
        defer { try? fileManager.removeItem(at: steam.root) }
        _ = try makeItem("123", in: steam.content)

        let items = SteamCMDWorkshopFileInventory().projectFolders(under: steam.root, anchoredTo: steam.root)

        #expect(items.map(\.url.lastPathComponent) == ["123"])
    }

    @Test("A symlinked item folder is rejected")
    func rejectsSymlinkedItem() throws {
        let steam = try makeSteamRoot()
        defer { try? fileManager.removeItem(at: steam.root) }
        let real = try makeItem("456", in: steam.root)
        try fileManager.createSymbolicLink(at: steam.content.appendingPathComponent("123"), withDestinationURL: real)

        let items = SteamCMDWorkshopFileInventory().projectFolders(under: steam.root, anchoredTo: steam.root)

        #expect(items.isEmpty)
    }

    @Test("An item folder without project.json is rejected")
    func rejectsItemWithoutProjectJSON() throws {
        let steam = try makeSteamRoot()
        defer { try? fileManager.removeItem(at: steam.root) }
        _ = try makeItem("123", in: steam.content, withProjectJSON: false)

        let items = SteamCMDWorkshopFileInventory().projectFolders(under: steam.root, anchoredTo: steam.root)

        #expect(items.isEmpty)
    }

    @Test("Revalidation fails once the folder is replaced by a different directory")
    func revalidationRejectsReplacedFolder() throws {
        let steam = try makeSteamRoot()
        defer { try? fileManager.removeItem(at: steam.root) }
        let item = try makeItem("123", in: steam.content)
        let inventory = SteamCMDWorkshopFileInventory()
        let candidate = try #require(inventory.projectFolders(under: steam.root, anchoredTo: steam.root).first)
        #expect(inventory.revalidatedURL(for: candidate, requiringProjectJSON: true) != nil)

        try fileManager.moveItem(at: item, to: steam.root.appendingPathComponent("moved-aside", isDirectory: true))
        _ = try makeItem("123", in: steam.content)

        #expect(inventory.revalidatedURL(for: candidate, requiringProjectJSON: true) == nil)
    }
}
#endif
