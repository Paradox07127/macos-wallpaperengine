import CryptoKit
import Foundation

enum WallpaperSceneCapsule {
    static func fingerprint(at root: URL) throws -> String {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]
        var enumerationError: (any Error)?
        guard let enumerator = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: Array(keys),
            errorHandler: { _, error in enumerationError = error; return false }
        ) else { throw CocoaError(.fileReadUnknown) }
        var entries: [String] = []
        for case let url as URL in enumerator {
            try Task.checkCancellation()
            let values = try url.resourceValues(forKeys: keys)
            if values.isRegularFile == true || values.isSymbolicLink == true {
                let modified = values.contentModificationDate?.timeIntervalSinceReferenceDate ?? 0
                entries.append("\(url.path.dropFirst(root.path.count))\0\(values.fileSize ?? 0)\0\(modified)")
            }
        }
        if let enumerationError {
            throw enumerationError
        }
        return SHA256.hash(data: Data(entries.sorted().joined(separator: "\n").utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
