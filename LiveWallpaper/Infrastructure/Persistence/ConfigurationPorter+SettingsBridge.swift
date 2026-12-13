import Foundation
import LiveWallpaperCore

@MainActor
extension ConfigurationPorter {
    static func currentBundle(
        from manager: SettingsManager = .shared,
        libraryBookmarks: LibraryBookmarkStore = .shared,
        workshopBookmarks: WorkshopBookmarkStore? = nil
    ) -> ConfigurationBundle {
        var global = manager.loadGlobalSettings()
        // Paused displays belong to this machine; a backup never carries them.
        global.pausedDisplayKeys = []
        let configurations = manager.loadConfigurations()
        let wallpaperBookmarks = manager.loadWallpaperBookmarks()
        let screenSchemes = manager.loadScreenSchemes()
        var bundle = ConfigurationBundle(
            screenConfigurations: manager.isArchiveUnreadable(.configurations) ? nil : configurations,
            globalSettings: manager.isArchiveUnreadable(.globalSettings) ? nil : global,
            wallpaperBookmarks: manager.isArchiveUnreadable(.bookmarks) ? nil : wallpaperBookmarks,
            screenSchemes: manager.isArchiveUnreadable(.schemes) ? nil : screenSchemes
        )
        bundle.libraryBookmarks = libraryBookmarks.isArchiveUnreadable ? nil : libraryBookmarks.ids
        #if !LITE_BUILD
        let workshop = workshopBookmarks ?? .shared
        bundle.workshopBookmarks = workshop.isArchiveUnreadable || workshop.bookmarks.isEmpty ? nil : workshop.bookmarks
        #endif
        return bundle
    }

    #if LITE_BUILD
    static let runsScenes = false
    #else
    static let runsScenes = true
    #endif

    /// The sections this SKU accepts, shared by confirmation and the result of applying the bundle.
    static func importSummary(for bundle: ConfigurationBundle, runsScenes: Bool = ConfigurationPorter.runsScenes) -> ApplySummary {
        #if LITE_BUILD
        let workshopBookmarkCount: Int? = nil
        #else
        let workshopBookmarkCount = bundle.workshopBookmarks?.count
        #endif
        // Library bookmarks are reported on the saved-bookmarks line; a mark on an entry of this backup is that entry.
        let entryMarks = Set((bundle.wallpaperBookmarks ?? []).map { "bookmark:\($0.id)" })
        let otherMarkCount = bundle.libraryBookmarks?.count(where: { !entryMarks.contains($0) })
        let bookmarkCounts = [bundle.wallpaperBookmarks?.count, otherMarkCount].compactMap(\.self)
        let configurations = (bundle.screenConfigurations ?? []) + (bundle.screenSchemes ?? []).map(\.configuration)
        var contents: [WallpaperContent] = (bundle.wallpaperBookmarks ?? []).map(\.content)
        var sources: [HTMLSource] = []
        for configuration in configurations {
            contents.append(configuration.activeWallpaper)
            contents += [configuration.scheduleFallback].compactMap { $0?.content }
            contents += (configuration.wallpaperQueue ?? []).map(\.content)
            contents += (configuration.scheduleSlots ?? []).compactMap { $0.wallpaper?.content }
            sources += [configuration.savedHTMLSource].compactMap(\.self)
        }
        sources += contents.compactMap(\.htmlSource)
        let remoteURLHosts = Set(sources.compactMap { source -> String? in
            guard case let .url(url) = source, ["http", "https"].contains(url.scheme?.lowercased()) else { return nil }
            return url.host?.lowercased()
        }).sorted()
        return ApplySummary(
            displayCount: bundle.screenConfigurations?.count,
            unsupportedDisplayCount: runsScenes ? nil : bundle.screenConfigurations?.count(where: { $0.wallpaperType == .scene }),
            bookmarkCount: bookmarkCounts.isEmpty ? nil : bookmarkCounts.reduce(0, +),
            workshopBookmarkCount: workshopBookmarkCount,
            schemeCount: bundle.screenSchemes?.count,
            didRestoreGlobalSettings: bundle.globalSettings != nil,
            remoteURLHosts: remoteURLHosts
        )
    }

    @discardableResult
    static func apply(
        _ bundle: ConfigurationBundle, manager: SettingsManager = .shared, runsScenes: Bool = ConfigurationPorter.runsScenes
    ) -> ApplySummary {
        if let configurations = bundle.screenConfigurations {
            manager.replaceAllConfigurations(configurations)
        }

        if var global = bundle.globalSettings {
            global.pausedDisplayKeys = manager.loadGlobalSettings().pausedDisplayKeys
            manager.saveGlobalSettings(global)
            NotificationCenter.default.post(name: .wpeHistoryDidChange, object: nil)
            // The imported library may rename or delete presets the cached
            // configurations still carry snapshots of.
            manager.reconcileScenePresetSnapshots()
        }
        manager.migrateLegacyWeatherOverlaysIfNeeded()
        manager.migrateRetiredAppWindowPauseIfNeeded()

        var renamedLibraryBookmarks: [String: String] = [:]
        var refusedBookmarks = false
        if let bookmarks = bundle.wallpaperBookmarks {
            let merged = mergingWallpaperBookmarks(
                existing: manager.loadWallpaperBookmarks(),
                imported: bookmarks
            )
            refusedBookmarks = !manager.saveWallpaperBookmarks(merged.bookmarks)
            BookmarkStore.shared.reload()
            for (dropped, kept) in merged.keptIDs {
                renamedLibraryBookmarks["bookmark:\(dropped)"] = "bookmark:\(kept)"
            }
        }

        // Schemes are per-machine archives like bookmarks, so a backup that
        // ignored them would silently drop every saved scheme on restore.
        var refusedSchemes = false
        if let schemes = bundle.screenSchemes {
            let merged = mergingScreenSchemes(
                existing: manager.loadScreenSchemes(),
                imported: schemes
            )
            refusedSchemes = !manager.saveScreenSchemes(merged)
            SchemeStore.shared.reload()
        }

        bundle.mergeLibraryBookmarks(into: .shared, renaming: renamedLibraryBookmarks)

        #if !LITE_BUILD
        // A backup from before library bookmarks: this machine's one-time carry-over has long run.
        if bundle.libraryBookmarks == nil, bundle.wallpaperBookmarks != nil {
            let installed = Set(manager.loadGlobalSettings().recentWPEImports.map(\.id))
            LibraryBookmarkStore.shared.merge(
                SavedLibraryModel.foldedBookmarkMarks(manager.loadWallpaperBookmarks(), installed: installed)
            )
        }
        bundle.mergeWorkshopBookmarks(into: .shared)
        #endif

        // An unreadable archive refused every imported mark.
        var counted = bundle
        if LibraryBookmarkStore.shared.isArchiveUnreadable {
            counted.libraryBookmarks = nil
        }
        if manager.isArchiveUnreadable(.configurations) {
            counted.screenConfigurations = nil
        }
        if manager.isArchiveUnreadable(.globalSettings) {
            counted.globalSettings = nil
        }
        if refusedBookmarks {
            counted.wallpaperBookmarks = nil
        }
        if refusedSchemes {
            counted.screenSchemes = nil
        }
        let summary = importSummary(for: counted, runsScenes: runsScenes)

        Logger.info(
            "Configuration import applied (displays=\(summary.displayCount ?? 0), global=\(summary.didRestoreGlobalSettings), bookmarks=\(summary.bookmarkCount ?? 0), schemes=\(summary.schemeCount ?? 0))",
            category: .settings
        )

        return summary
    }

    /// Import merges: an existing entry with the same identity or content source is kept; only backup entries pointing at new sources are appended.
    static func mergingWallpaperBookmarks(
        existing: [WallpaperBookmark],
        imported: [WallpaperBookmark]
    ) -> (bookmarks: [WallpaperBookmark], keptIDs: [UUID: UUID]) {
        var merged = existing
        var ids = Set(existing.map(\.id))
        var entries = Dictionary(grouping: existing, by: { mergeBucket($0.content) })
        var keptIDs: [UUID: UUID] = [:]
        for candidate in imported where !ids.contains(candidate.id) {
            let bucket = mergeBucket(candidate.content)
            if let kept = entries[bucket]?.first(where: { $0.content == candidate.content }) {
                keptIDs[candidate.id] = kept.id
                continue
            }
            merged.append(candidate)
            ids.insert(candidate.id)
            entries[bucket, default: []].append(candidate)
        }
        return (merged, keptIDs)
    }

    /// Built only from fields `WallpaperContent.==` compares, so equal contents always share a bucket.
    private static func mergeBucket(_ content: WallpaperContent) -> [AnyHashable] {
        switch content {
        case let .video(bookmarkData, packageEntryName):
            ["video", bookmarkData, packageEntryName]
        case let .html(source, _):
            switch source {
            case let .file(bookmarkData): ["html.file", bookmarkData]
            case let .folder(bookmarkData, indexFileName): ["html.folder", bookmarkData, indexFileName]
            case let .url(url): ["html.url", url]
            case let .inline(html): ["html.inline", html]
            }
        case let .scene(descriptor):
            ["scene", descriptor.workshopID, descriptor.cacheRelativePath]
        }
    }

    /// Same merge rule as bookmarks: an existing scheme wins over an imported
    /// one with the same id, and only genuinely new archives are appended.
    static func mergingScreenSchemes(
        existing: [ScreenScheme],
        imported: [ScreenScheme]
    ) -> [ScreenScheme] {
        var merged = existing
        for candidate in imported where !merged.contains(where: { $0.id == candidate.id }) {
            merged.append(candidate)
        }
        return merged
    }
}
