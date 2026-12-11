#if !LITE_BUILD
import AVFoundation
import Foundation
import ImageIO
@testable import LiveWallpaper
import LiveWallpaperCore
import Metal
import Testing
import UniformTypeIdentifiers

@MainActor
@Suite("User shortcut renderer link")
struct UserShortcutRendererLinkTests {
    private typealias Entry = WPEUserShortcutScriptBridge.Entry

    private static func makeStore() -> UserShortcutBindingStore {
        UserShortcutBindingStore(fileURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("UserShortcutRendererLinkTests-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("bindings.json", isDirectory: false))
    }

    private static func key(_ wallpaperID: String, _ propertyKey: String) -> UserShortcutBindingKey {
        UserShortcutBindingKey(wallpaperID: wallpaperID, propertyKey: propertyKey)
    }

    private static func makeIcons() throws -> WPEUserShortcutIconStore {
        try WPEUserShortcutIconStore(device: #require(MTLCreateSystemDefaultDevice()))
    }

    private static func hasIcon(_ icons: WPEUserShortcutIconStore, _ key: String) -> Bool {
        icons.texture(for: WPEUserImageSlot(key: key, aspect: nil, pads: false)) != nil
    }

    @Test("A bound scene texture gets its decoded image, stays out of the script bridge, and clearing restores the fallback")
    func sceneTextureBindingPushesDecodedImage() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("UserShortcutRendererLinkTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let pixel: [UInt8] = [200, 100, 50, 255]
        let png = folder.appendingPathComponent("background.png")
        try Self.writePNG(rgba: Array(repeating: pixel, count: 6 * 3).flatMap(\.self), width: 6, height: 3, to: png)
        let store = Self.makeStore()
        try store.setFile(png, arguments: nil, for: Self.key("w1", "background"))
        let link = UserShortcutRendererLink(store: store)
        let bridge = WPEUserShortcutScriptBridge()
        let icons = try Self.makeIcons()

        link.attach(bridge, icons: icons, wallpaperID: "w1", declaredKeys: ["launch"], textureKeys: ["background"])

        let texture = try #require(icons.texture(for: WPEUserImageSlot(key: "background", aspect: nil, pads: false)),
                                   "a bound scene texture must replace the author's image")
        #expect(texture.width == 6 && texture.height == 3, "the image must keep its own size and orientation")
        var bytes = [UInt8](repeating: 0, count: 4)
        texture.getBytes(&bytes, bytesPerRow: 6 * 4, from: MTLRegionMake2D(2, 1, 1, 1), mipmapLevel: 0)
        #expect(bytes == pixel)
        #expect(bridge.snapshot().declared == ["launch"])
        #expect(bridge.snapshot().bound.isEmpty, "a scene texture binding must not reach scripts as a shortcut")

        store.clear(Self.key("w1", "background"))
        #expect(!Self.hasIcon(icons, "background"), "a cleared scene texture must fall back to the author's image")
    }

    @Test("A scene texture bound to a file deleted since keeps the author's image")
    func sceneTextureBindingToDeletedFileKeepsFallback() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("UserShortcutRendererLinkTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let png = folder.appendingPathComponent("background.png")
        try Self.writePNG(rgba: [200, 100, 50, 255], width: 1, height: 1, to: png)
        let store = Self.makeStore()
        try store.setFile(png, arguments: nil, for: Self.key("w1", "background"))
        try FileManager.default.removeItem(at: png)
        let link = UserShortcutRendererLink(store: store)
        let bridge = WPEUserShortcutScriptBridge()
        let icons = try Self.makeIcons()

        link.attach(bridge, icons: icons, wallpaperID: "w1", declaredKeys: [], textureKeys: ["background"])

        #expect(!Self.hasIcon(icons, "background"), "a deleted file must leave the author's image in the slot")
    }

    private static func writePNG(rgba: [UInt8], width: Int, height: Int, to url: URL) throws {
        let provider = try #require(CGDataProvider(data: Data(rgba) as CFData))
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let image = try #require(CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: space,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        ))
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
    }

    @Test("A store change reaches every bridge of that wallpaper and no other")
    func storeChangeReachesSameWallpaperBridges() throws {
        let store = Self.makeStore()
        let link = UserShortcutRendererLink(store: store)
        let first = WPEUserShortcutScriptBridge()
        let second = WPEUserShortcutScriptBridge()
        let other = WPEUserShortcutScriptBridge()
        let icons = try Self.makeIcons()
        link.attach(first, icons: icons, wallpaperID: "w1", declaredKeys: ["run"])
        link.attach(second, icons: icons, wallpaperID: "w1", declaredKeys: ["run"])
        try link.attach(other, icons: Self.makeIcons(), wallpaperID: "w2", declaredKeys: ["run"])

        try store.setShortcut(name: "Lights", arguments: "on", for: Self.key("w1", "run"))

        let run = try #require(store.binding(for: Self.key("w1", "run")))
        let expected = ["run": Entry(commandType: "cmd", displayName: "Lights", revision: run.revision, target: "Lights")]
        #expect(first.snapshot().bound == expected)
        #expect(second.snapshot().bound == expected)
        #expect(first.snapshot().declared == ["run"])
        #expect(other.snapshot().bound.isEmpty)
    }

    @Test("The launcher runs the clicked binding, and nothing for a key cleared meanwhile", .timeLimit(.minutes(1)))
    func launcherExecutesClickedBinding() async throws {
        let store = Self.makeStore()
        let link = UserShortcutRendererLink(store: store)
        let bridge = WPEUserShortcutScriptBridge()
        try store.setShortcut(name: "Lights", arguments: nil, for: Self.key("w1", "run"))
        try store.setWebsite("https://gone.example.com", for: Self.key("w1", "gone"))
        try link.attach(bridge, icons: Self.makeIcons(), wallpaperID: "w1", declaredKeys: ["run", "gone"])

        var executed: [UserShortcutBinding] = []
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            link.execute = { binding in
                executed.append(binding)
                if executed.count == 1 {
                    done.resume()
                }
            }
            #expect(bridge.requestLaunch("gone"))
            store.clear(Self.key("w1", "gone"))
            #expect(bridge.requestLaunch("run"))
        }

        let run = try #require(store.binding(for: Self.key("w1", "run")))
        #expect(executed == [run])
    }

    @Test("A binding replaced between the click and the launch is not executed", .timeLimit(.minutes(1)))
    func launcherDropsReboundBinding() async throws {
        let store = Self.makeStore()
        let link = UserShortcutRendererLink(store: store)
        let bridge = WPEUserShortcutScriptBridge()
        try store.setWebsite("https://old.example.com", for: Self.key("w1", "open"))
        try store.setShortcut(name: "Lights", arguments: nil, for: Self.key("w1", "run"))
        try link.attach(bridge, icons: Self.makeIcons(), wallpaperID: "w1", declaredKeys: ["open", "run"])

        var executed: [UserShortcutBinding] = []
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            link.execute = { binding in
                executed.append(binding)
                if executed.count == 1 {
                    done.resume()
                }
            }
            #expect(bridge.requestLaunch("open"))
            _ = try? store.setWebsite("https://new.example.com", for: Self.key("w1", "open"))
            #expect(bridge.requestLaunch("run"))
        }

        let run = try #require(store.binding(for: Self.key("w1", "run")))
        #expect(executed == [run], "the click launched a binding the user chose after it")
    }

    @Test("A stored binding for a key the manifest doesn't declare is invisible to scripts")
    func undeclaredBindingIsNotPushed() throws {
        let store = Self.makeStore()
        try store.setWebsite("https://example.com", for: Self.key("w1", "hidden"))
        let link = UserShortcutRendererLink(store: store)
        link.execute = { _ in }
        let bridge = WPEUserShortcutScriptBridge()
        try link.attach(bridge, icons: Self.makeIcons(), wallpaperID: "w1", declaredKeys: ["open"])
        #expect(bridge.snapshot().declared == ["open"])
        #expect(!bridge.requestLaunch("hidden"))
        #expect(bridge.snapshot().bound.isEmpty)
    }
}
#endif
