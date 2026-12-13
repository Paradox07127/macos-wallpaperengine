import AppKit
import Foundation
import ImageIO
import LiveWallpaperCore
import UniformTypeIdentifiers

@MainActor
final class WallpaperCoverStore {
    static let shared = WallpaperCoverStore()

    private let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 128
        c.totalCostLimit = 48 * 1024 * 1024
        LocalImageCacheRegistry.shared.register(c)
        return c
    }()

    private let reads: PreviewRequestPool<CGImage>
    private let readGate: PreviewWorkGate
    private var readGenerations: [String: UUID] = [:]
    /// Covers by file name: 0 for one found on disk, the write count at its write for one written since; nil until read.
    private var revisions: [String: Int]?
    private var writeCount = 0

    private let root: URL
    private let fileManager: FileManager
    private let bookmarkArchive: AtomicFileStore<[WallpaperBookmark]>
    private let schemeArchive: AtomicFileStore<[ScreenScheme]>
    private let globalSettingsArchive: AtomicFileStore<GlobalSettings>

    init(
        directory: ConfigurationDirectory = ConfigurationDirectory(),
        fileManager: FileManager = .default,
        readGate: PreviewWorkGate = .shared
    ) {
        root = directory.root.appendingPathComponent("Covers", isDirectory: true)
        self.fileManager = fileManager
        bookmarkArchive = AtomicFileStore(fileURL: directory.url(for: .wallpaperBookmarks), fileManager: fileManager)
        schemeArchive = AtomicFileStore(fileURL: directory.url(for: .screenSchemes), fileManager: fileManager)
        globalSettingsArchive = AtomicFileStore(fileURL: directory.url(for: .globalSettings), fileManager: fileManager)
        self.readGate = readGate
        reads = PreviewRequestPool(gate: readGate)
    }

    // MARK: - Read

    func cover(named fileName: String) async -> NSImage? {
        guard !Task.isCancelled else { return nil }
        if let cached = cache.object(forKey: fileName as NSString) {
            return cached
        }
        let generation = readGenerations[fileName] ?? UUID()
        readGenerations[fileName] = generation
        let url = root.appendingPathComponent(fileName, isDirectory: false)
        let decoded = await reads.value(for: fileName) {
            let worker = Task.detached(priority: .utility) { () -> CGImage? in
                guard !Task.isCancelled,
                      let data = try? Data(contentsOf: url),
                      let source = CGImageSourceCreateWithData(data as CFData, nil),
                      !Task.isCancelled else { return nil }
                return CGImageSourceCreateImageAtIndex(source, 0, [
                    kCGImageSourceShouldCacheImmediately: true,
                ] as CFDictionary)
            }
            return await withTaskCancellationHandler {
                await worker.value
            } onCancel: { worker.cancel() }
        }
        guard !Task.isCancelled else { return nil }
        guard readGenerations[fileName] == generation else {
            return cache.object(forKey: fileName as NSString)
        }
        guard let decoded else { return nil }
        let image = NSImage(cgImage: decoded, size: NSSize(width: decoded.width, height: decoded.height))
        cache.setObject(image, forKey: fileName as NSString, cost: decoded.bytesPerRow * decoded.height)
        return image
    }

    func cover(named fileName: String, filling box: CGSize) async -> CGImage? {
        guard box.width.isFinite, box.height.isFinite, box.width > 0, box.height > 0, !Task.isCancelled else { return nil }
        let generation = readGenerations[fileName] ?? UUID()
        readGenerations[fileName] = generation
        let url = root.appendingPathComponent(fileName, isDirectory: false)
        let decoded: CGImage? = await readGate.runDetached {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = info[kCGImagePropertyPixelWidth] as? Int, width > 0,
                  let height = info[kCGImagePropertyPixelHeight] as? Int, height > 0 else { return nil }
            let scale = min(1, max(box.width / CGFloat(width), box.height / CGFloat(height)))
            let longSide = ceil(CGFloat(max(width, height)) * scale)
            let maxPixelSize = Int(min(longSide, 8192))
            return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            ] as CFDictionary)
        }
        guard !Task.isCancelled else { return nil }
        guard readGenerations[fileName] == generation else {
            return cache.object(forKey: fileName as NSString)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        }
        return decoded
    }

    /// New with every write of `fileName`; nil while no such cover is stored.
    func revision(of fileName: String) -> Int? {
        if revisions == nil {
            let names = (try? fileManager.contentsOfDirectory(atPath: root.path)) ?? []
            revisions = Dictionary(uniqueKeysWithValues: names.map { ($0, 0) })
        }
        return revisions?[fileName]
    }

    private func invalidateRead(_ fileName: String) {
        readGenerations.removeValue(forKey: fileName)
        reads.invalidate(fileName)
    }

    // MARK: - Write

    /// Returns the stored file name, or nil when encode/write failed — callers keep their existing cover rather than recording a name that resolves to nothing.
    @discardableResult
    func store(_ image: NSImage, for id: UUID) -> String? {
        guard let data = Self.pngData(from: image) else { return nil }
        return write(data, named: Self.fileName(for: id), image: image)
    }

    /// A JPEG at most `workshopCoverWidth` wide; nil when the ID is not one file name or the encode or write failed.
    @discardableResult
    func storeWorkshopCover(_ image: CGImage, workshopID: String, importedAt: Date) -> String? {
        guard let fileName = Self.workshopFileName(workshopID: workshopID, importedAt: importedAt),
              let cover = Self.scaled(image, toWidthAtMost: Self.workshopCoverWidth),
              let data = Self.jpegData(from: cover) else { return nil }
        return write(data, named: fileName, image: NSImage(cgImage: cover, size: NSSize(width: cover.width, height: cover.height)))
    }

    private func write(_ data: Data, named fileName: String, image: NSImage) -> String? {
        let url = root.appendingPathComponent(fileName, isDirectory: false)
        do {
            try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        } catch {
            Logger.warning("Cover write failed: \(error.localizedDescription)", category: .ui)
            return nil
        }
        invalidateRead(fileName)
        cache.setObject(image, forKey: fileName as NSString, cost: Self.cost(of: image))
        writeCount += 1
        revisions?[fileName] = writeCount
        return fileName
    }

    func remove(named fileName: String) {
        invalidateRead(fileName)
        cache.removeObject(forKey: fileName as NSString)
        revisions?[fileName] = nil
        try? fileManager.removeItem(at: root.appendingPathComponent(fileName, isDirectory: false))
    }

    /// Also keeps whatever the archives on disk name, since the stores behind `liveFileNames` can hold a fallback.
    func removeOrphans(keeping liveFileNames: Set<String>) {
        guard let bookmarks = archived(bookmarkArchive, orEmpty: []),
              let schemes = archived(schemeArchive, orEmpty: []),
              let globalSettings = archived(globalSettingsArchive, orEmpty: GlobalSettings()),
              let names = try? fileManager.contentsOfDirectory(atPath: root.path) else { return }
        let kept = liveFileNames.union(
            Self.keptFileNames(bookmarks: bookmarks, schemes: schemes, workshopImports: globalSettings.recentWPEImports)
        )
        for name in names where !kept.contains(name) {
            remove(named: name)
        }
    }

    /// `empty` when neither the archive nor its backup exists; nil when one exists but neither decodes.
    private func archived<Value>(_ archive: AtomicFileStore<Value>, orEmpty empty: Value) -> Value? {
        if let value = archive.read() { return value }
        let exists = [archive.fileURL, archive.backupURL].contains { fileManager.fileExists(atPath: $0.path(percentEncoded: false)) }
        return exists ? nil : empty
    }

    /// What the orphan sweep keeps: the covers bookmarks and schemes name, and each listed Workshop import's own.
    static func keptFileNames(bookmarks: [WallpaperBookmark], schemes: [ScreenScheme], workshopImports: [WPEHistoryEntry]) -> Set<String> {
        Set(
            bookmarks.compactMap(\.coverFileName) + schemes.compactMap(\.coverFileName)
                + workshopImports.compactMap { workshopFileName(workshopID: $0.origin.workshopID, importedAt: $0.importedAt) }
        )
    }

    /// The same, read from the stores as they are now.
    static func keptFileNames() -> Set<String> {
        keptFileNames(
            bookmarks: BookmarkStore.shared.bookmarks, schemes: SchemeStore.shared.schemes,
            workshopImports: SettingsManager.shared.loadGlobalSettings().recentWPEImports
        )
    }

    func removeAll() {
        readGenerations.removeAll()
        reads.invalidateAll()
        cache.removeAllObjects()
        revisions = [:]
        try? fileManager.removeItem(at: root)
    }

    // MARK: - Naming and encoding

    /// One cover per entry id. A replaced cover overwrites its predecessor, so
    /// there is never a second file to garbage-collect for the same entry.
    static func fileName(for id: UUID) -> String {
        "\(id.uuidString).png"
    }

    /// The name carries the import it shows: re-importing an update renames it, and the orphan sweep takes the old
    /// file. nil for an ID that is not one file name.
    static func workshopFileName(workshopID: String, importedAt: Date) -> String? {
        guard !workshopID.isEmpty, workshopID != ".", workshopID != "..",
              !workshopID.contains("/"), !workshopID.contains("\\"), !workshopID.contains("\0") else { return nil }
        return "workshop-\(workshopID)-\(Int64((importedAt.timeIntervalSince1970 * 1000).rounded())).jpg"
    }

    /// Past the modal preview's 680-pixel box on a 2× display, and as wide as the stage's own covers.
    static let workshopCoverWidth = 1024

    private static func scaled(_ image: CGImage, toWidthAtMost width: Int) -> CGImage? {
        guard image.width > width else { return image }
        let height = max(1, Int((CGFloat(image.height) * CGFloat(width) / CGFloat(image.width)).rounded()))
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    private static func jpegData(from image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    private static func pngData(from image: NSImage) -> Data? {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return nil
        }
        let rep = NSBitmapImageRep(cgImage: cgImage)
        // `size` follows the CGImage's pixels so the written PNG is not scaled
        // by whatever backing scale the source NSImage happened to carry.
        rep.size = NSSize(width: cgImage.width, height: cgImage.height)
        return rep.representation(using: .png, properties: [:])
    }

    private static func cost(of image: NSImage) -> Int {
        let pixels = image.representations
            .compactMap { $0 as? NSBitmapImageRep }
            .map { $0.pixelsWide * $0.pixelsHigh }
            .max()
            ?? Int(image.size.width * image.size.height)
        return pixels * 4
    }
}
