import CryptoKit
import Foundation
import UniformTypeIdentifiers

@MainActor
public final class ResourceUtilities {
    /// Root-contained symlinks are allowed; an escaping target is never returned.
    /// Scope acquisition and lifetime stay with the caller.
    public nonisolated static func containedRegularFileURL(_ url: URL, inside root: URL) -> URL? {
        guard url.isFileURL, root.isFileURL else { return nil }
        let rootURL = root.standardizedFileURL.resolvingSymlinksInPath()
        let target = url.standardizedFileURL.resolvingSymlinksInPath()
        guard target.pathComponents.starts(with: rootURL.pathComponents),
              let values = try? target.resourceValues(forKeys: [.isRegularFileKey]),
              values.isRegularFile == true else { return nil }
        return target
    }

    /// Stored project filenames may use Windows separators. Reject traversal
    /// components before joining; containment then checks the resolved target.
    public nonisolated static func containedRegularFileURL(
        relativePath: String, inside root: URL
    ) -> URL? {
        let path = relativePath.replacingOccurrences(of: "\\", with: "/")
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\0"),
              !path.split(separator: "/").contains("..") else { return nil }
        return containedRegularFileURL(root.appendingPathComponent(path), inside: root)
    }

    /// nil when `project.json` is missing, not a regular file inside `folderURL`, unreadable, over 4 MiB, or not NUL-free UTF-8.
    public nonisolated static func boundedProjectManifestData(inFolder folderURL: URL) -> Data? {
        let maxBytes = 4 * 1024 * 1024
        guard let manifestURL = containedRegularFileURL(
                  folderURL.appendingPathComponent("project.json"), inside: folderURL
              ),
              let handle = try? FileHandle(forReadingFrom: manifestURL) else { return nil }
        defer { try? handle.close() }
        // read(upToCount:) returns nil at EOF, so an empty file reads as empty data.
        guard let data = try? handle.read(upToCount: maxBytes + 1) ?? Data(), data.count <= maxBytes,
              String(data: data, encoding: .utf8) != nil, !data.contains(0) else { return nil }
        return data
    }

    // MARK: - Security-Scoped Bookmarks

    public nonisolated static let bookmarkCreationOptions: URL.BookmarkCreationOptions = [
        .withSecurityScope,
        .securityScopeAllowOnlyReadAccess
    ]
    public static let supportedVideoContentTypes: [UTType] = [
        .movie,
        .video,
        .quickTimeMovie,
        .mpeg4Movie,
        .avi
    ]
    public static let supportedHTMLContentTypes: [UTType] = [.html]

    public nonisolated static func createBookmark(for url: URL) -> Data? {
        let didStartScope = url.startAccessingSecurityScopedResource()
        defer {
            if didStartScope {
                url.stopAccessingSecurityScopedResource()
            }
        }

        let primaryOptions = SecurityScopedBookmarkResolver.creationOptions(bookmarkCreationOptions)
        let snapshotKeys: Set<URLResourceKey> = [.isReadableKey, .fileSizeKey, .contentTypeKey]

        if let data = tryBookmark(url, options: primaryOptions, keys: snapshotKeys) {
            return data
        }
        Logger.info(
            "Bookmark step 1 (security-scope + resource keys) failed; retrying without resource keys",
            category: .fileAccess
        )

        if let data = tryBookmark(url, options: primaryOptions, keys: nil) {
            return data
        }
        Logger.error(
            "Bookmark creation failed in both tiers for \(url.lastPathComponent); refusing to persist a non-security-scoped placeholder",
            category: .fileAccess
        )
        return nil
    }

    public static func isSupportedVideoURL(_ url: URL) -> Bool {
        guard url.isFileURL, !isDirectory(url) else { return false }
        if let contentType = try? url.resourceValues(forKeys: [.contentTypeKey]).contentType,
           supportedVideoContentTypes.contains(where: { contentType.conforms(to: $0) }) {
            return true
        }
        return ["mp4", "m4v", "mov", "avi"].contains(url.pathExtension.lowercased())
    }

    public static func isSupportedHTMLResourceURL(_ url: URL) -> Bool {
        guard url.isFileURL else { return false }
        if isDirectory(url) {
            return true
        }
        if let contentType = try? url.resourceValues(forKeys: [.contentTypeKey]).contentType,
           supportedHTMLContentTypes.contains(where: { contentType.conforms(to: $0) }) {
            return true
        }
        return ["html", "htm"].contains(url.pathExtension.lowercased())
    }

    public enum VideoBookmarkFailure: Error, Equatable, Sendable {
        /// No scoped bookmark, and copying it into the app's own storage failed
        /// too — out of space, or the source became unreadable.
        case couldNotCopy
        case couldNotBookmarkCopy
    }

    public static func videoBookmark(
        for url: URL,
        applicationSupportRootURL: URL? = nil,
        secureBookmarkCreator: (URL) -> Data? = { createBookmark(for: $0) },
        localBookmarkCreator: (URL) -> Data? = { createLocalBookmark(for: $0) }
    ) -> Result<Data, VideoBookmarkFailure> {
        if let secureBookmark = secureBookmarkCreator(url) {
            return .success(secureBookmark)
        }

        // createBookmark closed its scope on return; the copy fallback reads the
        // source (copyItem + fingerprint resourceValues) and needs its own scope.
        let didStartScope = url.startAccessingSecurityScopedResource()
        defer {
            if didStartScope {
                url.stopAccessingSecurityScopedResource()
            }
        }

        guard let copiedURL = copyVideoIntoApplicationSupport(
            from: url,
            applicationSupportRootURL: applicationSupportRootURL
        ) else {
            return .failure(.couldNotCopy)
        }

        guard let localBookmark = localBookmarkCreator(copiedURL) else {
            Logger.error(
                "Failed to bookmark app-owned video copy '\(copiedURL.lastPathComponent)'",
                category: .fileAccess
            )
            return .failure(.couldNotBookmarkCopy)
        }

        Logger.info(
            "Using app-owned video copy after scoped bookmark creation failed: \(copiedURL.lastPathComponent)",
            category: .fileAccess
        )
        return .success(localBookmark)
    }

    public static func createVideoBookmark(
        for url: URL,
        applicationSupportRootURL: URL? = nil,
        secureBookmarkCreator: (URL) -> Data? = { createBookmark(for: $0) },
        localBookmarkCreator: (URL) -> Data? = { createLocalBookmark(for: $0) }
    ) -> Data? {
        try? videoBookmark(
            for: url,
            applicationSupportRootURL: applicationSupportRootURL,
            secureBookmarkCreator: secureBookmarkCreator,
            localBookmarkCreator: localBookmarkCreator
        ).get()
    }

    private nonisolated static func tryBookmark(
        _ url: URL,
        options: URL.BookmarkCreationOptions,
        keys: Set<URLResourceKey>?
    ) -> Data? {
        do {
            return try url.bookmarkData(
                options: options,
                includingResourceValuesForKeys: keys,
                relativeTo: nil
            )
        } catch let error as NSError {
            Logger.error(
                "createBookmark failed [\(safeErrorMetadata(error))] for '\(url.lastPathComponent)' — \(error.localizedDescription)",
                category: .fileAccess
            )
            return nil
        }
    }

    /// NSError values may contain failing URLs, absolute paths, response
    /// bodies, or credentials. Emit only stable classification and key names.
    nonisolated static func safeErrorMetadata(_ error: NSError) -> String {
        let contextKeys = error.userInfo.keys
            .map { String(describing: $0) }
            .sorted()
            .joined(separator: ",")
        return "domain=\(error.domain) code=\(error.code) contextKeys=\(contextKeys)"
    }

    public static func createLocalBookmark(for url: URL) -> Data? {
        do {
            return try url.bookmarkData(
                options: [],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
        } catch let error as NSError {
            Logger.error(
                "createLocalBookmark failed [domain=\(error.domain) code=\(error.code)] for '\(url.lastPathComponent)' — \(error.localizedDescription)",
                category: .fileAccess
            )
            return nil
        }
    }

    private static func copyVideoIntoApplicationSupport(
        from sourceURL: URL,
        applicationSupportRootURL: URL?
    ) -> URL? {
        let fileManager = FileManager.default
        let supportRoot: URL

        if let applicationSupportRootURL {
            supportRoot = applicationSupportRootURL
        } else if let resolved = try? fileManager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        ) {
            supportRoot = resolved.appendingPathComponent("LiveWallpaper", isDirectory: true)
        } else {
            Logger.error("Unable to resolve Application Support for video import fallback", category: .fileAccess)
            return nil
        }

        let importDirectory = supportRoot
            .appendingPathComponent("ImportedVideos", isDirectory: true)
            .appendingPathComponent(importIdentifier(for: sourceURL), isDirectory: true)
        let targetName = sourceURL.lastPathComponent.isEmpty ? "video" : sourceURL.lastPathComponent
        let targetURL = importDirectory.appendingPathComponent(targetName, isDirectory: false)

        do {
            try fileManager.createDirectory(at: importDirectory, withIntermediateDirectories: true)
            if fileManager.fileExists(atPath: targetURL.path(percentEncoded: false)),
               importedCopyMatchesSource(sourceURL, targetURL: targetURL) {
                return targetURL
            }
            if fileManager.fileExists(atPath: targetURL.path(percentEncoded: false)) {
                try fileManager.removeItem(at: targetURL)
            }
            try fileManager.copyItem(at: sourceURL, to: targetURL)
            return targetURL
        } catch let error as NSError {
            Logger.error(
                "Failed to copy video into Application Support [domain=\(error.domain) code=\(error.code)] for '\(sourceURL.lastPathComponent)' — \(error.localizedDescription)",
                category: .fileAccess
            )
            try? fileManager.removeItem(at: importDirectory)
            return nil
        }
    }

    private static func importIdentifier(for sourceURL: URL) -> String {
        let resourceValues = try? sourceURL.resourceValues(forKeys: [
            .fileSizeKey,
            .contentModificationDateKey
        ])
        let fingerprint = [
            sourceURL.standardizedFileURL.resolvingSymlinksInPath().path(percentEncoded: false),
            String(resourceValues?.fileSize ?? -1),
            String(resourceValues?.contentModificationDate?.timeIntervalSince1970 ?? -1)
        ].joined(separator: "\n")
        let digest = SHA256.hash(data: Data(fingerprint.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func importedCopyMatchesSource(_ sourceURL: URL, targetURL: URL) -> Bool {
        let keys: Set<URLResourceKey> = [.fileSizeKey]
        let sourceSize = try? sourceURL.resourceValues(forKeys: keys).fileSize
        let targetSize = try? targetURL.resourceValues(forKeys: keys).fileSize
        return sourceSize != nil && sourceSize == targetSize
    }

    private static func isDirectory(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path(percentEncoded: false), isDirectory: &isDirectory)
            && isDirectory.boolValue
    }

    // MARK: - Bookmark Resolution

    /// Resolves a bookmark to a display name (its `lastPathComponent`). Returns
    /// `nil` if the bookmark is empty or the security-scoped URL can't resolve.
    public nonisolated static func resolveBookmarkName(_ data: Data) -> String? {
        guard !data.isEmpty else { return nil }
        guard case .success(let resolved) = SecurityScopedBookmarkResolver.shared.resolve(
            data,
            target: .transient
        ) else { return nil }
        return resolved.url.lastPathComponent
    }

    // MARK: - HTML Source Bookmarking

    public static func htmlSourceFromPickedFile(_ fileURL: URL) -> HTMLSource? {
        if let fileBookmark = createBookmark(for: fileURL) {
            return .file(bookmarkData: fileBookmark)
        }
        return nil
    }

    public static func inferHTMLIndexFileName(from entries: [String]) -> String {
        for standardName in ["index.html", "index.htm"] {
            if let entry = entries.first(where: { $0.lowercased() == standardName }) {
                return entry
            }
        }
        return entries.first { $0.lowercased().hasSuffix(".html") } ?? "index.html"
    }
}
