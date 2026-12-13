import LiveWallpaperCore
import SwiftUI
import UniformTypeIdentifiers

struct ConfigurationDocument: FileDocument {
    /// File panels prefer the app's configuration type while accepting raw JSON imports.
    static let readableContentTypes: [UTType] = [ConfigurationBundle.contentType, .json]
    static let writableContentTypes: [UTType] = [ConfigurationBundle.contentType]

    enum Section: Hashable {
        case configurations, globalSettings, bookmarks, schemes, libraryBookmarks, workshopBookmarks
    }

    private let encodedPayload: Data
    let unreadableSections: Set<Section>

    init(encodedPayload: Data, unreadableSections: Set<Section>) {
        self.encodedPayload = encodedPayload
        self.unreadableSections = unreadableSections
    }

    @MainActor
    static func snapshot(
        from manager: SettingsManager = .shared,
        libraryBookmarks: LibraryBookmarkStore = .shared,
        workshopBookmarks: WorkshopBookmarkStore? = nil
    ) throws -> ConfigurationDocument {
        let bundle = ConfigurationPorter.currentBundle(from: manager, libraryBookmarks: libraryBookmarks, workshopBookmarks: workshopBookmarks)
        let data = try ConfigurationPorter.encode(bundle)
        var unreadable: Set<Section> = []
        if bundle.screenConfigurations == nil { unreadable.insert(.configurations) }
        if bundle.globalSettings == nil { unreadable.insert(.globalSettings) }
        if bundle.wallpaperBookmarks == nil { unreadable.insert(.bookmarks) }
        if bundle.screenSchemes == nil { unreadable.insert(.schemes) }
        if bundle.libraryBookmarks == nil { unreadable.insert(.libraryBookmarks) }
        #if !LITE_BUILD
        if (workshopBookmarks ?? .shared).isArchiveUnreadable { unreadable.insert(.workshopBookmarks) }
        #endif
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
