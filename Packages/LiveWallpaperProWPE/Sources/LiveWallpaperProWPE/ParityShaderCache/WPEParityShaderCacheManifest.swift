import Foundation

public struct WPEParityShaderCacheManifest: Codable, Sendable, Equatable {
    public struct FileRecord: Codable, Sendable, Equatable {
        public let byteCount: Int

        public init(data: Data) {
            byteCount = data.count
        }
    }

    public let key: String
    public let stages: [WPEParityShaderKey.Stage]
    public let files: [String: FileRecord]
    public let createdAt: Date

    public init(key: WPEParityShaderKey, stages: [WPEParityShaderKey.Stage],
                files: [String: FileRecord], createdAt: Date = Date()) {
        self.key = key.rawValue
        self.stages = stages
        self.files = files
        self.createdAt = createdAt
    }
}
