import AVFoundation
import AppKit
import CoreGraphics
import LiveWallpaperCore

@MainActor
enum DesktopPictureFrameExtractor {
    nonisolated static var picturesDirectory: URL {
        ConfigurationDirectory().root.appendingPathComponent("DesktopPictures", isDirectory: true)
    }

    /// Returning true as soon as the player had an item, before decode/encode/write/install, would let every async failure below reach the log while the UI played a captured animation.
    enum Outcome: Equatable, Sendable {
        case captured
        /// Nothing is playing to capture.
        case noFrameAvailable
        case encodingFailed
        /// macOS refused the new desktop picture, or the file could not be written.
        case installFailed
        /// A later request for the same screen started while this one decoded; that one installs.
        case superseded
    }

    static func applyCurrentFrame(
        from player: AVPlayer,
        screenID: CGDirectDisplayID,
        nsScreen: NSScreen?,
        install: @MainActor (URL, NSScreen) throws -> Void = { url, screen in
            DesktopPictureRestorer().rememberOriginal(for: screen)
            try NSWorkspace.shared.setDesktopImageURL(url, for: screen, options: [:])
        }
    ) async -> Outcome {
        guard let currentItem = player.currentItem else { return .noFrameAvailable }

        let imageGenerator = AVAssetImageGenerator(asset: currentItem.asset)
        imageGenerator.appliesPreferredTrackTransform = true
        imageGenerator.requestedTimeToleranceBefore = .zero
        imageGenerator.requestedTimeToleranceAfter = CMTime(seconds: 1, preferredTimescale: 600)

        let currentTime = player.currentTime()
        // A fresh local generator: the one `frame` call below is its only user, so it never has two concurrent callers.
        nonisolated(unsafe) let generator = imageGenerator

        return await applyFrame(
            { try await generator.image(at: currentTime).image },
            screenID: screenID,
            nsScreen: nsScreen,
            install: install
        )
    }

    /// Newest request number per screen; a request that finds a larger one after its decode is stale.
    fileprivate static var latestRequest: [CGDirectDisplayID: UInt64] = [:]

    /// `frame` and `install` are the two side effects tests replace.
    static func applyFrame(
        _ frame: @MainActor () async throws -> CGImage,
        screenID: CGDirectDisplayID,
        nsScreen: NSScreen?,
        install: @MainActor (URL, NSScreen) throws -> Void
    ) async -> Outcome {
        let request = (latestRequest[screenID] ?? 0) &+ 1
        latestRequest[screenID] = request
        let cgImage: CGImage
        do {
            cgImage = try await frame()
        } catch {
            Logger.error("Failed to extract desktop picture frame: \(error.localizedDescription)", category: .screenManager)
            return .noFrameAvailable
        }
        guard latestRequest[screenID] == request else { return .superseded }

        let pictureURL: URL
        do {
            pictureURL = try await writePicture(cgImage, screenID: screenID)
        } catch WriteFailure.encoding {
            Logger.error("Failed to encode desktop picture frame for screen \(screenID)", category: .screenManager)
            return .encodingFailed
        } catch {
            Logger.error("Failed to write desktop picture frame: \(error.localizedDescription)", category: .screenManager)
            return .installFailed
        }
        // Encoding and writing suspended this request too; a newer one may have installed meanwhile.
        guard latestRequest[screenID] == request else {
            await removePicture(at: pictureURL)
            return .superseded
        }

        do {
            guard let nsScreen else { throw CocoaError(.fileNoSuchFile) }
            try install(pictureURL, nsScreen)
        } catch {
            await removePicture(at: pictureURL)
            Logger.error("Failed to set desktop picture: \(error.localizedDescription)", category: .screenManager)
            return .installFailed
        }
        await removeOlderPictures(for: screenID, keeping: pictureURL)
        Logger.info("Updated desktop picture for screen \(screenID)", category: .screenManager)
        return .captured
    }

    private enum WriteFailure: Error {
        case encoding
    }

    @concurrent
    private nonisolated static func writePicture(_ image: CGImage, screenID: CGDirectDisplayID) async throws -> URL {
        guard let pngData = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw WriteFailure.encoding
        }
        let directory = picturesDirectory
        // A fresh URL prevents macOS from reusing a cached image, including after relaunch.
        let pictureURL = directory
            .appendingPathComponent("LiveWallpaper_LockScreen_\(screenID)_\(UUID().uuidString).png")
        // `.atomic` writes a uniquely named sibling and renames it over the target, so the system never reads a half-written PNG.
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try pngData.write(to: pictureURL, options: .atomic)
        return pictureURL
    }

    @concurrent
    private nonisolated static func removePicture(at url: URL) async {
        try? FileManager.default.removeItem(at: url)
    }

    /// Keep the installed image and one previous image; failed installs never change either file.
    @concurrent
    private nonisolated static func removeOlderPictures(for screenID: CGDirectDisplayID, keeping current: URL) async {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey]
        let pictures = (try? FileManager.default.contentsOfDirectory(
            at: picturesDirectory, includingPropertiesForKeys: Array(keys)
        )) ?? []
        let previous = pictures.filter {
            $0 != current && $0.lastPathComponent.hasPrefix("LiveWallpaper_LockScreen_\(screenID)_")
                && $0.pathExtension == "png"
        }.sorted {
            let lhs = (try? $0.resourceValues(forKeys: keys).contentModificationDate) ?? .distantPast
            let rhs = (try? $1.resourceValues(forKeys: keys).contentModificationDate) ?? .distantPast
            return lhs > rhs
        }
        for url in previous.dropFirst() {
            try? FileManager.default.removeItem(at: url)
        }
    }
}

@MainActor
struct DesktopPictureRestorer {
    var defaults: UserDefaults = .appScoped()
    var currentPicture: @MainActor (NSScreen) -> URL? = { NSWorkspace.shared.desktopImageURL(for: $0) }
    var currentOptions: @MainActor (NSScreen) -> [NSWorkspace.DesktopImageOptionKey: Any] = {
        NSWorkspace.shared.desktopImageOptions(for: $0) ?? [:]
    }

    var install: @MainActor (URL, NSScreen, [NSWorkspace.DesktopImageOptionKey: Any]) throws -> Void = { url, screen, options in
        try NSWorkspace.shared.setDesktopImageURL(url, for: screen, options: options)
    }

    var picturesDirectory = DesktopPictureFrameExtractor.picturesDirectory

    func rememberOriginal(for screen: NSScreen) {
        guard let current = currentPicture(screen), !isCapture(current) else { return }
        let key = key(for: screen)
        defaults.set(current, forKey: key)
        let options = Dictionary(uniqueKeysWithValues: currentOptions(screen).map { ($0.key.rawValue, $0.value) })
        defaults.set(
            try? NSKeyedArchiver.archivedData(withRootObject: options, requiringSecureCoding: true),
            forKey: key + ".options"
        )
    }

    func restoreOriginal(for screen: NSScreen) {
        if let screenID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID {
            DesktopPictureFrameExtractor.latestRequest[screenID, default: 0] &+= 1
        }
        let key = key(for: screen)
        guard let original = defaults.url(forKey: key) else { return }
        if let current = currentPicture(screen), isCapture(current),
           FileManager.default.fileExists(atPath: original.path) {
            let archived = defaults.data(forKey: key + ".options").flatMap {
                try? NSKeyedUnarchiver.unarchivedObject(
                    ofClasses: [NSDictionary.self, NSString.self, NSNumber.self, NSColor.self], from: $0
                ) as? [String: Any]
            } ?? [:]
            let options = Dictionary(uniqueKeysWithValues: archived.map {
                (NSWorkspace.DesktopImageOptionKey(rawValue: $0.key), $0.value)
            })
            do {
                try install(original, screen, options)
            } catch {
                Logger.error("Failed to restore desktop picture: \(error.localizedDescription)", category: .screenManager)
                return
            }
        }
        defaults.removeObject(forKey: key)
        defaults.removeObject(forKey: key + ".options")
    }

    private func isCapture(_ url: URL) -> Bool {
        url.deletingLastPathComponent().standardizedFileURL.path == picturesDirectory.standardizedFileURL.path
    }

    private func key(for screen: NSScreen) -> String {
        "desktopPictureOriginal.\(screen.displayFingerprint)"
    }
}
