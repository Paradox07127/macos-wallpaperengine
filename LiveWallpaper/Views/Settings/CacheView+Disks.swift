#if !LITE_BUILD
import AppKit
import LiveWallpaperCore
import SwiftUI

extension WPECacheManagementView {
    private enum RowAction {
        case clear(AppStorageMeasurement)
        case link(SettingsCrossLink)
        case wallpaperLocations
        case reveal(URL)
        case none
    }

    private func diskColor(_ kind: AppStorageLocation.Kind) -> Color {
        switch kind {
        case .video, .configuration: DesignTokens.Colors.accent
        case .query, .shaders, .compressedTextures, .temporary: DesignTokens.Colors.LibraryTint.schemes
        case .previews, .diagnostics: DesignTokens.Colors.Gauge.medium
        case .audio, .webData: DesignTokens.Colors.LibraryTint.aerials
        case .webCache, .covers, .legacyScenes: DesignTokens.Colors.Gauge.low
        case .preferences, .systemMetadata: DesignTokens.Colors.LibraryTint.systemWallpaper
        case .logs: DesignTokens.Colors.rating
        case .support: DesignTokens.Colors.accent.opacity(0.6)
        case .systemCaches, .steamTools, .steamProfiles, .credentials: DesignTokens.Colors.textSecondary
        case .application: DesignTokens.Colors.LibraryTint.systemWallpaper
        case .localWallpapers: DesignTokens.Colors.Gauge.low
        }
    }

    private var storageDiskItems: [StorageDiskItem] {
        var items: [StorageDiskItem] = [
            StorageDiskItem(
                id: "wallpapers",
                title: "Wallpapers",
                bytes: wallpaperBytes,
                color: DesignTokens.Colors.Gauge.low,
                searchTitles: ["Workshop Wallpapers", "Local Wallpaper Files", "Wallpaper Locations", "Linked Original Files", "Legacy Scene Files"],
                icon: "photo.on.rectangle.angled",
                url: inventory?.projectsRootURL,
                scopeRootURL: inventory?.projectsScopeRootURL,
                canRevealInFinder: inventory?.projectsRootURL != nil || !linkedSources.isEmpty || storageMeasurements.contains { $0.location.kind == .legacyScenes && $0.bytes > 0 },
                canClear: false,
                status: StorageDiskItem.summaryStatus(
                    inventoryIncomplete: inventory?.isIncomplete == true,
                    componentStatuses: storageMeasurements.filter { [.localWallpapers, .legacyScenes].contains($0.location.kind) }.map(\.status),
                    unresolvedSources: unresolvedSources
                ),
                detail: "Steam downloads, local imports and linked Apple Aerials. Each location is counted once. Choose a location to reveal its files in Finder."
            ),
            StorageDiskItem(
                id: "engine",
                title: "Wallpaper Engine Assets",
                bytes: engineAssetBytes,
                color: DesignTokens.Colors.accent,
                searchTitles: ["Wallpaper Engine Assets"],
                icon: "shippingbox",
                url: inventory?.engineAssetsURL,
                scopeRootURL: inventory?.engineAssetsScopeRootURL,
                canRevealInFinder: inventory?.engineAssetsURL != nil,
                canClear: false,
                status: inventory?.isIncomplete == true ? .partial : .complete,
                detail: "Shared scene materials, models, and shaders. Required by scenes that reference these files.",
                link: .sceneResources
            ),
        ]
        if #available(macOS 26.0, *) {
            items.append(
                StorageDiskItem(
                    id: "systemWallpaper",
                    title: "System Wallpaper",
                    bytes: systemWallpaperBytes,
                    color: DesignTokens.Colors.LibraryTint.systemWallpaper,
                    searchTitles: ["System Wallpaper"],
                    icon: "display",
                    url: exportService.videosDirectory,
                    canRevealInFinder: true,
                    canClear: false,
                    status: .complete,
                    detail: "Video copies used by macOS. Remove videos from System Wallpaper to free space.",
                    link: .systemWallpaperStorage
                )
            )
        }
        let wallpaperIDs = Set(storageMeasurements.filter { [.localWallpapers, .legacyScenes].contains($0.location.kind) }.map(\.id))
        let nonCache = storageMeasurements.filter { !$0.location.kind.isCache && !wallpaperIDs.contains($0.id) }.map { measurement in
            StorageDiskItem(
                id: measurement.id,
                title: measurement.location.kind.title,
                bytes: measurement.bytes,
                color: diskColor(measurement.location.kind),
                searchTitles: [measurement.location.kind.title],
                icon: measurement.location.kind.symbol,
                url: measurement.location.url,
                canRevealInFinder: measurement.location.kind.canRevealInFinder,
                canClear: false,
                status: measurement.status,
                detail: measurement.location.kind.detail,
                measurement: measurement
            )
        }
        return items + nonCache
    }

    private var cacheDiskItems: [StorageDiskItem] {
        storageMeasurements.filter(\.location.kind.isCache).map { measurement in
            StorageDiskItem(
                id: measurement.id,
                title: measurement.location.kind.title,
                bytes: measurement.bytes,
                color: diskColor(measurement.location.kind),
                searchTitles: [measurement.location.kind.title],
                icon: measurement.location.kind.symbol,
                url: measurement.location.url,
                canRevealInFinder: measurement.location.kind.canRevealInFinder,
                canClear: measurement.location.kind.canClear,
                status: measurement.status,
                detail: measurement.location.kind.detail,
                measurement: measurement
            )
        }
    }

    private var hasMeasured: Bool {
        inventory != nil || !storageMeasurements.isEmpty
    }

    @ViewBuilder
    var storageSection: some View {
        Section {
            StorageSummary(
                rings: [
                    StorageRingSpec(id: "storage", title: "Storage", items: storageDiskItems),
                    StorageRingSpec(id: "caches", title: "Caches", items: cacheDiskItems),
                ],
                isMeasured: hasMeasured,
                formatBytes: formattedDiskBytes,
                hoveredItemID: $hoveredItemID,
                selectedItemID: $selectedItemID
            )
            if isLoading {
                ProgressView(
                    value: scanModel.totalLocations > 0 ? Double(min(scanModel.completedLocations, scanModel.totalLocations)) : nil,
                    total: Double(max(scanModel.totalLocations, 1))
                ) {
                    Text("Calculating storage footprint…")
                } currentValueLabel: {
                    if scanModel.totalLocations > 0 {
                        Text(verbatim: "\(min(scanModel.completedLocations, scanModel.totalLocations)) / \(scanModel.totalLocations)")
                            .monospacedDigit()
                            .contentTransition(reduceMotion ? .opacity : .numericText())
                    }
                }
                .font(DesignTokens.Typography.caption)
                .foregroundStyle(DesignTokens.Colors.textSecondary)
                .transition(.opacity)
            }
            ForEach(hasMeasured ? StorageDiskItem.listed(storageDiskItems) : storageDiskItems) { item in
                storageItemRow(item)
            }
        } header: {
            HStack {
                SettingsSearchSectionHeader("Storage", anchor: .storageDashboard)
                Spacer()
                Button {
                    exportService.refresh()
                    Task { await refreshInventory() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .help(Text("Refresh"))
                .accessibilityLabel(Text("Refresh"))
                .disabled(isLoading || isClearing)
            }
        }

        Section {
            ForEach(StorageDiskItem.listed(cacheDiskItems)) { item in
                storageItemRow(item)
            }
        } header: {
            HStack {
                SettingsSearchSectionHeader("Caches", anchor: .storageCaches)
                Spacer()
                if isClearing {
                    ProgressView().controlSize(.small)
                }
                Button("Clear All Caches", role: .destructive) { confirmClearAllCaches() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .destructiveControlTint()
                    .disabled(isLoading || isClearing || clearableBytes == 0)
            }
        } footer: {
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                if let cleared = lastStorageFreedBytes {
                    if let freed = cleared {
                        Text("Freed \(Int64(clamping: freed), format: .byteCount(style: .file)).")
                    } else {
                        Text("Freed space could not be measured.")
                    }
                }
                HStack(spacing: DesignTokens.Spacing.xs) {
                    Text("Memory Caches")
                        .settingsSearchRow("Memory Caches")
                    InfoTooltipButton(text: "Decoded images, library thumbnails, scene textures, animation frames, compiled Metal pipelines and recent query results live in memory. They do not count toward disk storage and are released by their owners or when Loomscreen quits.")
                }
            }
            .font(DesignTokens.Typography.caption)
            .foregroundStyle(DesignTokens.Colors.textSecondary)
        }
    }

    private func action(for item: StorageDiskItem) -> RowAction {
        if item.canClear, let measurement = item.measurement {
            return .clear(measurement)
        }
        if let link = item.link, link.isAvailable(in: featureCatalog) {
            return .link(link)
        }
        if item.id == "wallpapers" {
            return .wallpaperLocations
        }
        if item.canRevealInFinder, let url = item.url {
            return .reveal(url)
        }
        return .none
    }

    private func storageItemRow(_ item: StorageDiskItem) -> some View {
        let isHovered = hoveredItemID == item.id
        let isSelected = selectedItemID == item.id
        let rowAction = action(for: item)
        let cannotReveal = item.status == .missing || item.status == .unavailable

        return StorageSearchTitleReader(item: item) { searchTitle in
            SettingRow(
                icon: item.icon,
                iconColor: item.color,
                title: searchTitle,
                valueSubtitle: displayPath(for: item),
                titleBadge: statusBadge(for: item.status, canReveal: item.canRevealInFinder),
                info: item.detail
            ) {
                HStack(spacing: DesignTokens.Spacing.sm) {
                    switch rowAction {
                    case let .clear(measurement):
                        Button("Clear", role: .destructive) { pendingCache = measurement }
                            .buttonStyle(.bordered)
                            .destructiveControlTint()
                            .fixedSize()
                            .disabled(isLoading || isClearing || item.bytes == 0)
                            .accessibilityLabel(Text("Clear Cache") + Text(verbatim: " · ") + Text(item.title))
                    case let .link(link):
                        SettingsPageLink(link)
                    case .wallpaperLocations:
                        wallpaperLocationMenu
                    case let .reveal(url):
                        ExternalLinkButton("Show in Finder") { openFolder(url, scopeRoot: item.scopeRootURL) }
                            .fixedSize()
                            .disabled(cannotReveal)
                    case .none:
                        EmptyView()
                    }

                    Text(verbatim: (item.status == .partial ? "≥ " : "") + formattedDiskBytes(item.bytes))
                        .font(DesignTokens.Typography.metric)
                        .foregroundStyle(DesignTokens.Colors.textPrimary)
                        .monospacedDigit()
                        .contentTransition(reduceMotion ? .opacity : .numericText())
                        .frame(minWidth: 64, alignment: .trailing)
                        .redacted(reason: hasMeasured ? [] : .placeholder)
                }
            }
        }
        .padding(.horizontal, DesignTokens.Spacing.xs)
        .background {
            if isHovered || isSelected {
                RoundedRectangle(cornerRadius: DesignTokens.Corner.sm, style: .continuous)
                    .fill(DesignTokens.Colors.accent.opacity(
                        isSelected ? DesignTokens.Opacity.selectedFill : DesignTokens.Opacity.hoverFill
                    ))
            }
        }
        .contentShape(Rectangle())
        .contextMenu {
            switch rowAction {
            case .clear, .link:
                if item.canRevealInFinder, let url = item.url {
                    Button("Show in Finder") { openFolder(url, scopeRoot: item.scopeRootURL) }
                        .disabled(cannotReveal)
                }
            case .wallpaperLocations, .reveal, .none:
                EmptyView()
            }
        }
        .settledHover { hov in
            hoveredItemID = hov ? item.id : (hoveredItemID == item.id ? nil : hoveredItemID)
        }
        .onTapGesture {
            selectedItemID = (selectedItemID == item.id ? nil : item.id)
        }
        // `.activate` keeps clicks from moving focus; the row only joins the Tab loop under keyboard navigation.
        .focusable(interactions: .activate)
        .onKeyPress(keys: [.space, .return]) { _ in
            selectedItemID = (selectedItemID == item.id ? nil : item.id)
            return .handled
        }
        // A container element, so the trait and action stay off the row's Finder/clear/info buttons.
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(item.title))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction {
            selectedItemID = (selectedItemID == item.id ? nil : item.id)
        }
    }

    private func displayPath(for item: StorageDiskItem) -> String? {
        guard let url = item.url else { return nil }
        let rawPath = url.path(percentEncoded: false)
        // NSHomeDirectory() is the sandbox container; abbreviate only the real home.
        return StorageDiskItem.abbreviatingHome(rawPath, home: SystemWallpaperPaths.realHomeDirectory.path)
    }

    private func statusBadge(for status: AppStorageMeasurement.Status, canReveal: Bool) -> SettingRowTitleBadge? {
        switch status {
        case .partial:
            return SettingRowTitleBadge(
                systemImage: "clock.arrow.circlepath",
                tint: DesignTokens.Colors.Status.caution,
                accessibilityLabel: Text("At least · scan incomplete")
            )
        case .unavailable:
            return SettingRowTitleBadge(
                systemImage: "exclamationmark.circle",
                tint: DesignTokens.Colors.Status.warning,
                accessibilityLabel: Text("Access unavailable")
            )
        case .missing:
            return SettingRowTitleBadge(
                systemImage: "minus.circle",
                tint: DesignTokens.Colors.textTertiary,
                accessibilityLabel: Text("No files yet")
            )
        case .complete:
            if !canReveal {
                return SettingRowTitleBadge(
                    systemImage: "lock",
                    tint: DesignTokens.Colors.textTertiary,
                    accessibilityLabel: Text("Read Only")
                )
            }
            return nil
        }
    }

    private func formattedDiskBytes(_ bytes: UInt64) -> String {
        byteFormatter.string(fromByteCount: Int64(clamping: bytes))
    }

    private var wallpaperLocationMenu: some View {
        let legacyScenes = storageMeasurements.filter { $0.location.kind == .legacyScenes && $0.bytes > 0 }
        let hasLocations = inventory?.projectsRootURL != nil || !linkedSources.isEmpty || !legacyScenes.isEmpty
        return Menu {
            if let url = inventory?.projectsRootURL {
                Menu {
                    Button("Open Folder") { openFolder(url, scopeRoot: inventory?.projectsScopeRootURL) }
                    Divider()
                    ForEach(inventory?.projects ?? []) { project in
                        Button { openFolder(project.folderURL, scopeRoot: inventory?.projectsScopeRootURL) } label: {
                            Text(verbatim: (project.title ?? project.workshopID) + " · " + formattedDiskBytes(project.sizeBytes))
                        }
                    }
                } label: {
                    Text("Workshop Wallpapers") + Text(verbatim: " · " + formattedDiskBytes(inventory?.projectsTotalBytes ?? 0))
                }
            }
            ForEach(linkedSources) { source in
                let measurement = storageMeasurements.first { $0.location.kind == .localWallpapers && $0.location.url == source.url }
                Button {
                    guard case let .success(resolved) = SecurityScopedBookmarkResolver.shared.resolve(source.bookmark, target: .transient) else { return }
                    openFolder(resolved.url, scopeRoot: resolved.url)
                } label: {
                    Text(verbatim: source.url.path(percentEncoded: false) + " · " + formattedDiskBytes(measurement?.bytes ?? 0))
                }
                .disabled(measurement?.status == .missing || measurement?.status == .unavailable)
            }
            ForEach(legacyScenes) { measurement in
                Button { openFolder(measurement.location.url, scopeRoot: nil) } label: {
                    Text(measurement.location.kind.title) + Text(verbatim: " · " + formattedDiskBytes(measurement.bytes))
                }
            }
            if unresolvedSources > 0 {
                if hasLocations {
                    Divider()
                }
                Text("Some source bookmarks could not be resolved. Reconnect them in the Wallpaper Library.")
            }
        } label: {
            HStack(spacing: DesignTokens.Spacing.xs) {
                Text("Show in Finder")
                Image(systemName: "arrow.up.right")
            }
        }
        .menuStyle(.button)
        .buttonStyle(.bordered)
        .fixedSize()
        .atlasRole("StorageLocationMenu")
        .disabled(isLoading || (!hasLocations && unresolvedSources == 0))
        .accessibilityLabel(Text("Show Wallpaper Files"))
    }
}
#endif
