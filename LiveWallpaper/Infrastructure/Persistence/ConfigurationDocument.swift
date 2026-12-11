import LiveWallpaperCore
import SwiftUI
import UniformTypeIdentifiers

struct ConfigurationDocument: FileDocument {
    /// File panels prefer the app's configuration type while accepting raw JSON imports.
    static let readableContentTypes: [UTType] = [ConfigurationBundle.contentType, .json]
    static let writableContentTypes: [UTType] = [ConfigurationBundle.contentType]

    private let encodedPayload: Data
    let unreadableSections: Set<SettingsPersistenceDomain>

    init(encodedPayload: Data, unreadableSections: Set<SettingsPersistenceDomain>) {
        self.encodedPayload = encodedPayload
        self.unreadableSections = unreadableSections
    }

    @MainActor
    static func snapshot(from manager: SettingsManager = .shared) throws -> ConfigurationDocument {
        let bundle = ConfigurationPorter.currentBundle(from: manager)
        let data = try ConfigurationPorter.encode(bundle)
        var unreadable: Set<SettingsPersistenceDomain> = []
        if bundle.screenConfigurations == nil { unreadable.insert(.configurations) }
        if bundle.globalSettings == nil { unreadable.insert(.globalSettings) }
        if bundle.wallpaperBookmarks == nil { unreadable.insert(.bookmarks) }
        if bundle.screenSchemes == nil { unreadable.insert(.schemes) }
        return ConfigurationDocument(encodedPayload: data, unreadableSections: unreadable)
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.encodedPayload = data
        unreadableSections = []
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: encodedPayload)
    }
}
