import Foundation

/// Security-scoped bookmarks are device-bound, so imported bundles may require users
/// to reselect files.
@MainActor
public enum ConfigurationPorter {
    public enum ImportError: Error, LocalizedError {
        case invalidFile(reason: String)
        case fileTooLarge(bytes: Int)
        case unsupportedSchemaVersion(found: Int, supported: Int)
        case bundleMismatch(expected: String, found: String)

        public var errorDescription: String? {
            switch self {
            case .invalidFile(let reason):
                return String(
                    localized: "Couldn't read this configuration file: \(reason)",
                    bundle: .appLanguage, comment: "Import failure: the file isn't a valid LiveWallpaper config bundle."
                )
            case .fileTooLarge(let bytes):
                return String(
                    localized: "This file is too large to import (\(bytes) bytes). Configuration backups are usually well under 10 MB.",
                    bundle: .appLanguage, comment: "Import failure: the file exceeds the size cap and is likely not a real config bundle."
                )
            case .unsupportedSchemaVersion(let found, let supported):
                return String(
                    localized: "This configuration was made with a different version (schema \(found)). This build supports schema 1 through \(supported).",
                    bundle: .appLanguage, comment: "Import failure: schema is outside the supported range."
                )
            case .bundleMismatch(let expected, let found):
                return String(
                    localized: "This configuration is for a different app (\(found)). Expected \(expected).",
                    bundle: .appLanguage, comment: "Import failure: bundle identifier doesn't match."
                )
            }
        }
    }

    public static let maxImportFileSize: Int = 16 * 1024 * 1024

    public static func encode(_ bundle: ConfigurationBundle) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(bundle)
    }

    /// Decodes but does NOT apply — for preview / dialog purposes.
    public static func decode(from source: URL) throws -> ConfigurationBundle {
        if let size = try? source.resourceValues(forKeys: [.fileSizeKey]).fileSize,
           size > maxImportFileSize {
            throw ImportError.fileTooLarge(bytes: size)
        }

        let data: Data
        do {
            data = try Data(contentsOf: source)
        } catch {
            throw ImportError.invalidFile(reason: error.localizedDescription)
        }

        guard data.count <= maxImportFileSize else {
            throw ImportError.fileTooLarge(bytes: data.count)
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let bundle: ConfigurationBundle
        do {
            bundle = try decoder.decode(ConfigurationBundle.self, from: data)
        } catch {
            throw ImportError.invalidFile(reason: error.localizedDescription)
        }

        guard bundle.schemaVersion >= 1,
              bundle.schemaVersion <= ConfigurationBundle.currentSchemaVersion else {
            throw ImportError.unsupportedSchemaVersion(
                found: bundle.schemaVersion,
                supported: ConfigurationBundle.currentSchemaVersion
            )
        }

        // No fallback: a bundle-less host cannot validate provenance at all.
        guard let expectedBundleID = Bundle.main.bundleIdentifier else {
            throw ImportError.invalidFile(reason: "host bundle has no identifier")
        }
        let isProductFamily = bundle.appBundleID == expectedBundleID
            || ConfigurationBundle.productFamilyBundleIDs.contains(bundle.appBundleID)
        guard isProductFamily else {
            throw ImportError.bundleMismatch(
                expected: expectedBundleID,
                found: bundle.appBundleID
            )
        }

        return bundle
    }

    public struct ApplySummary: Sendable {
        public var displayCount: Int?
        /// Restored displays whose wallpaper this build can't run; nil when the build runs every type.
        public var unsupportedDisplayCount: Int?
        public var bookmarkCount: Int?
        public var workshopBookmarkCount: Int?
        public var schemeCount: Int?
        public var didRestoreGlobalSettings: Bool
        /// Hosts of the http(s) web wallpapers the backup can load, deduplicated and sorted.
        public var remoteURLHosts: [String]

        public init(
            displayCount: Int? = nil,
            unsupportedDisplayCount: Int? = nil,
            bookmarkCount: Int? = nil,
            workshopBookmarkCount: Int? = nil,
            schemeCount: Int? = nil,
            didRestoreGlobalSettings: Bool = false,
            remoteURLHosts: [String] = []
        ) {
            self.displayCount = displayCount
            self.unsupportedDisplayCount = unsupportedDisplayCount
            self.bookmarkCount = bookmarkCount
            self.workshopBookmarkCount = workshopBookmarkCount
            self.schemeCount = schemeCount
            self.didRestoreGlobalSettings = didRestoreGlobalSettings
            self.remoteURLHosts = remoteURLHosts
        }

        /// Input entries accepted for merging, including ones already saved; nil means neither section was accepted.
        public var totalBookmarkCount: Int? {
            guard bookmarkCount != nil || workshopBookmarkCount != nil else { return nil }
            return (bookmarkCount ?? 0) + (workshopBookmarkCount ?? 0)
        }

        public var isEmpty: Bool {
            displayCount == nil && totalBookmarkCount == nil && schemeCount == nil && !didRestoreGlobalSettings
        }
    }

    public static func suggestedExportFileName(now: Date = Date()) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withYear, .withMonth, .withDay]
        let stamp = formatter.string(from: now).replacingOccurrences(of: "-", with: "")
        return "LiveWallpaper-\(stamp).\(ConfigurationBundle.fileExtension)"
    }
}
