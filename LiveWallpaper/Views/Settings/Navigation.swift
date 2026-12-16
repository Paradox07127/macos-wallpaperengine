import Foundation
import LiveWallpaperCore
import SwiftUI

enum SettingsSearchAnchor: String, Hashable, Identifiable, Sendable {
    case generalLanguage
    case generalStartup
    case generalWallpaper
    case appearanceWindow
    case appearanceLibrary
    case displayDefaultsArrangement
    case displayDefaultsVideo
    case displayDefaultsWeb
    case displayDefaultsScene
    case systemWallpaperPlayback
    case systemWallpaperLiveScenes
    case systemWallpaperStorage
    case systemWallpaperMaintenance
    case integrationsAudio
    case integrationsWeather
    case overlaysAppearance
    case performancePause
    case performanceRendering
    case shortcutsMaster
    case shortcutsGlobal
    case storageDashboard
    case storageCaches
    case workshopSetup
    case workshopConnection
    case workshopAssets
    case workshopContent
    case workshopDiagnostics
    case workshopLegal
    case workshopBadges

    var id: String { rawValue }
}

struct SettingsNavigationSearchResult: Identifiable, Equatable {
    let item: SettingsNavigationItem
    let anchor: SettingsSearchAnchor?
    let matchHint: String?

    var id: String {
        "\(item.destination.rawValue):\(anchor?.rawValue ?? "category")"
    }

    var destination: SettingsNavigation { item.destination }
    var title: String { item.title }
    var systemImage: String { item.systemImage }
}

/// Where a settings search lands on one page: the section, the rows it found and the row to bring into view.
struct SettingsSearchFocus: Equatable {
    /// nil on a page whose rows sit in no searchable section (Advanced, About, Backup).
    let anchor: SettingsSearchAnchor?
    /// Catalog keys of every row on the page whose name matches, in page order.
    let rows: [String]
    /// The landing section's matched row when that name appears once on the page; nil scrolls to the section instead.
    let scrollRow: String?
}

/// Sidebar grouping. Names avoid every page title so the sidebar never reads
/// "General > General".
enum SettingsNavigationGroup: String, CaseIterable, Hashable, Identifiable {
    case setup
    case playback
    case content
    case data
    case support

    var id: String {
        rawValue
    }

    var title: LocalizedStringKey {
        switch self {
        case .setup: "Setup"
        case .playback: "Playback"
        case .content: "Content"
        case .data: "Data"
        case .support: "Support"
        }
    }
}

enum SettingsNavigation: String, CaseIterable, Hashable, Identifiable {
    case general
    case appearance
    case displayDefaults
    case systemWallpaper
    case performancePower
    case integrations
    case overlays
    case shortcuts
    case storage
    case backupRestore
    case workshopSetup
    case advanced
    case about

    var id: String { rawValue }

    static func availableItems(
        capabilities: ProductCapabilities,
        includeWorkshopOnline: Bool = false
    ) -> [SettingsNavigationItem] {
        allItems.filter { item in
            switch item.destination {
            case .systemWallpaper:
                #if MAS_BUILD
                false
                #else
                if #available(macOS 26.0, *) {
                    true
                } else {
                    false
                }
                #endif
            case .integrations, .overlays:
                // Weather and overlay widgets ship on every SKU; only the audio row
                // inside Integrations compiles out of Lite.
                true
            case .storage:
                capabilities.enabledFeatures.contains(.wpeImport)
            case .workshopSetup:
                capabilities.sku == .pro
                    && (includeWorkshopOnline || capabilities.enabledFeatures.contains(.workshopOnline))
            default:
                true
            }
        }
    }

    static func filteredResults(
        matching query: String,
        capabilities: ProductCapabilities,
        includeWorkshopOnline: Bool = false
    ) -> [SettingsNavigationSearchResult] {
        let items = availableItems(
            capabilities: capabilities,
            includeWorkshopOnline: includeWorkshopOnline
        )
        let terms = query
            .localizedStandardTokens
            .filter { !$0.isEmpty }

        guard !terms.isEmpty else {
            return items.map {
                SettingsNavigationSearchResult(item: $0, anchor: nil, matchHint: nil)
            }
        }

        let wholeQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return items.compactMap { item in
            let targets = item.searchTargets(capabilities: capabilities)
            if let target = SettingsNavigationSearchTarget.landing(in: targets, wholeQuery: wholeQuery, terms: terms) {
                return SettingsNavigationSearchResult(
                    item: item,
                    anchor: target.anchor,
                    matchHint: target.matchHint(matching: terms)
                )
            }

            let searchableText = item.searchableText()
            guard terms.allSatisfy({ searchableText.localizedCaseInsensitiveContains($0) }) else {
                return nil
            }
            return SettingsNavigationSearchResult(
                item: item,
                anchor: nil,
                matchHint: item.searchMatchHint(matching: query, capabilities: capabilities)
            )
        }
    }

    static let allItems: [SettingsNavigationItem] = [
        SettingsNavigationItem(
            destination: .general,
            group: .setup,
            title: "General",
            systemImage: "gearshape",
            keywords: generalKeywords
        ),
        SettingsNavigationItem(
            destination: .appearance,
            group: .setup,
            title: "Appearance",
            systemImage: "paintbrush",
            keywords: [
                "theme", "dark", "light", "background", "tile size", "shelf style", "launch", "startup page",
                "外观", "外觀", "外観", "apariencia", "架子样式",
            ]
        ),
        SettingsNavigationItem(
            destination: .displayDefaults,
            group: .setup,
            title: "Display Defaults",
            systemImage: "rectangle.3.group",
            keywords: [
                "screen defaults", "screen default",
                "playback defaults", "reset display", "new display", "baseline",
                "frame rate", "fps", "volume", "mute", "scaling", "color space", "interaction",
                "帧率", "屏幕默认", "显示默认", "影格率", "フレームレート",
                "fotogramas",
            ]
        ),
        SettingsNavigationItem(
            destination: .overlays,
            group: .setup,
            title: "Overlays",
            systemImage: "square.on.square.badge.person.crop",
            keywords: overlaysKeywords
        ),
        SettingsNavigationItem(
            destination: .shortcuts,
            group: .setup,
            title: "Shortcuts",
            systemImage: "command",
            keywords: ["global shortcuts", "hotkeys", "keyboard"]
        ),
        SettingsNavigationItem(
            destination: .performancePower,
            group: .playback,
            title: "Performance",
            systemImage: "bolt.circle",
            keywords: [
                "power", "battery", "fullscreen", "game", "covered", "frame rate", "fps",
                "帧率", "fotogramas", "memory", "video preload", "Adaptive frame rate",
                "自适应帧率", "自適應影格率", "適応フレームレート", "Frecuencia de fotogramas adaptativa",
            ]
        ),
        SettingsNavigationItem(
            destination: .integrations,
            group: .playback,
            title: "Integrations",
            systemImage: "app.connected.to.app.below.fill",
            // Audio terms stay out: they belong to a Pro-only section, and the
            // capability-gated search target below is what must decide their visibility.
            keywords: [
                "weather", "location", "rain", "snow", "fog", "conditions",
                "天气", "位置", "天氣", "天気", "clima",
            ]
        ),
        SettingsNavigationItem(
            destination: .systemWallpaper,
            group: .content,
            title: "System Wallpaper",
            systemImage: "macwindow.on.rectangle",
            keywords: [
                "Video playback", "Lock screen only", "extension", "Spaces", "Maintenance",
                "Manage Extension Registrations", "Restart Wallpaper Service", "Automatically recover stalled connections",
                "解锁", "锁屏", "播放", "维护", "修复", "重启", "扩展", "維護", "修復", "延伸功能",
                "保守", "修復", "再起動", "mantenimiento", "reparar", "reiniciar",
            ]
        ),
        SettingsNavigationItem(
            destination: .workshopSetup,
            group: .content,
            title: "Workshop",
            systemImage: "cube.transparent",
            keywords: ["steam", "api key", "steamcmd", "doctor", "online browse"]
        ),
        SettingsNavigationItem(
            destination: .storage,
            group: .data,
            title: "Storage",
            systemImage: "internaldrive",
            keywords: ["cache", "disk", "wallpaper engine", "downloaded projects", "clear"]
        ),
        SettingsNavigationItem(
            destination: .backupRestore,
            group: .data,
            title: "Backup & Restore",
            systemImage: "arrow.triangle.2.circlepath",
            keywords: ["import", "export", "configuration", "display defaults", "bookmarks"],
            rows: ["Export Configuration", "Import Configuration"]
        ),
        SettingsNavigationItem(
            destination: .advanced,
            group: .support,
            title: "Advanced",
            systemImage: "slider.horizontal.3",
            keywords: advancedKeywords,
            rows: advancedRows
        ),
        SettingsNavigationItem(
            destination: .about,
            group: .support,
            title: "About",
            systemImage: "info.circle",
            keywords: aboutKeywords,
            rows: aboutRows
        ),
    ]

    #if MAS_BUILD
    private static let generalKeywords = [
        "language", "login", "dock", "behavior",
        "Show wallpaper in screen captures", "screenshots", "recording", "screen sharing",
        "在截屏与共享中显示壁纸", "在截圖與共享中顯示桌布",
        "画面キャプチャに壁紙を表示", "Mostrar el fondo en capturas de pantalla",
    ]
    private static let advancedKeywords = ["logs", "diagnostics"]
    private static let advancedRows = [
        "Copy Diagnostic Summary", "Export Diagnostics", "Log Files", "Reset All Settings",
    ]
    private static let aboutKeywords = ["version", "website", "privacy", "report bug", "welcome tour"]
    private static let aboutRows = ["Website", "Privacy Policy", "Report a Bug", "Welcome Tour"]
    private static let overlaysKeywords = [
        "monitor", "widget", "tint", "opacity", "liquid glass",
        "组件", "浮层", "浮層", "ウィジェット", "widget",
    ]
    #else
    private static let generalKeywords = [
        "language", "login", "dock", "lock screen", "behavior",
        "Show wallpaper in screen captures", "screenshots", "recording", "screen sharing",
        "在截屏与共享中显示壁纸", "在截圖與共享中顯示桌布",
        "画面キャプチャに壁紙を表示", "Mostrar el fondo en capturas de pantalla",
    ]
    #if LITE_BUILD
    private static let advancedKeywords = ["logs", "diagnostics", "privacy", "hardware", "analytics"]
    private static let advancedRows = [
        "Copy Diagnostic Summary", "Export Diagnostics", "Log Files",
        "Share anonymous hardware info", "Reset All Settings",
    ]
    #else
    private static let advancedKeywords = [
        "logs", "diagnostics", "privacy", "hardware", "analytics", "multithreaded", "rendering",
    ]
    private static let advancedRows = [
        "Copy Diagnostic Summary", "Export Diagnostics", "Log Files", "Multithreaded rendering",
        "Share anonymous hardware info", "Reset All Settings",
    ]
    #endif
    private static let aboutKeywords = ["version", "github", "report bug", "welcome tour"]
    private static let aboutRows = ["View on GitHub", "Discussions", "Report a Bug", "Welcome Tour"]
    private static let overlaysKeywords = [
        "monitor", "widget", "tint", "opacity", "liquid glass",
        "temperature", "celsius", "fahrenheit",
        "组件", "浮层", "温度", "浮層", "溫度", "ウィジェット", "温度", "widget",
    ]
    #endif
}

struct SettingsNavigationItem: Identifiable, Equatable {
    let destination: SettingsNavigation
    let group: SettingsNavigationGroup
    let title: String
    let systemImage: String
    let keywords: [String]
    /// Catalog keys of the rows on a page that has no section targets.
    var rows: [String] = []

    var id: SettingsNavigation { destination }

    func searchableText() -> String {
        Self.searchIndexes[destination] ?? buildSearchableText()
    }

    private func buildSearchableText() -> String {
        (title.localizedInEveryLanguage + keywords + rows.flatMap(\.localizedInEveryLanguage)).joined(separator: " ")
    }

    private static let searchIndexes: [SettingsNavigation: String] = Dictionary(
        uniqueKeysWithValues: SettingsNavigation.allItems.map { ($0.destination, $0.buildSearchableText()) }
    )

    func searchTargets(capabilities: ProductCapabilities) -> [SettingsNavigationSearchTarget] {
        switch destination {
        case .displayDefaults:
            var targets: [SettingsNavigationSearchTarget] = [
                SettingsNavigationSearchTarget(
                    label: "Displays",
                    anchor: .displayDefaultsArrangement,
                    rows: [],
                    keywords: []
                ),
            ]
            if capabilities.canRender(.video) {
                targets.append(
                    SettingsNavigationSearchTarget(
                        label: "Video",
                        anchor: .displayDefaultsVideo,
                        rows: ["Volume", "Frame Rate", "Scaling", "Color Space"],
                        keywords: [
                            "video", "frame rate", "fps", "volume", "mute", "scaling",
                            "span displays", "color space", "帧率", "影格率", "フレームレート",
                        ]
                    )
                )
            }
            if capabilities.canRender(.html) {
                targets.append(
                    SettingsNavigationSearchTarget(
                        label: "Web",
                        anchor: .displayDefaultsWeb,
                        rows: ["Volume", "Frame Rate", "Interaction"],
                        keywords: [
                            "web", "html", "interaction", "pointer", "click", "mute audio",
                            "web audio",
                        ]
                    )
                )
            }
            if capabilities.canRender(.scene) {
                targets.append(
                    SettingsNavigationSearchTarget(
                        label: "Scene",
                        anchor: .displayDefaultsScene,
                        rows: ["Volume", "Frame Rate", "Scaling", "Follow Cursor", "Interaction"],
                        keywords: [
                            "scene", "wallpaper engine", "frame rate", "fps", "scaling",
                            "interaction", "follow cursor",
                        ]
                    )
                )
            }
            return targets
        case .integrations:
            var targets: [SettingsNavigationSearchTarget] = []
            if capabilities.sku == .pro {
                targets.append(
                    SettingsNavigationSearchTarget(
                        label: "Audio",
                        anchor: .integrationsAudio,
                        rows: ["Audio Response"],
                        keywords: ["audio", "music", "sound", "reactive", "frequency spectrum", "声音", "音乐"]
                    )
                )
            }
            targets.append(
                SettingsNavigationSearchTarget(
                    label: "Weather",
                    anchor: .integrationsWeather,
                    rows: ["Weather Location"],
                    keywords: ["weather", "location", "rain", "snow", "fog", "conditions"]
                )
            )
            return targets
        case .general:
            var languageRows = ["Language"]
            var languageKeywords = ["language"]
            if capabilities.sku == .pro, #available(macOS 15.0, *) {
                languageRows.append("Translate wallpaper text")
                languageKeywords += ["translate", "translation", "翻译", "翻譯", "翻訳", "traducir", "traducción"]
            }
            #if MAS_BUILD
            let startupRows = ["Start at login", "Show in Dock"]
            let startupKeywords = ["login", "start", "launch", "dock", "menu bar", "开机启动", "开机自启", "登录时打开", "菜单栏"]
            let wallpaperRows = ["Show wallpaper in screen captures", "Opening animation", "Wallpaper transition"]
            let wallpaperKeywords = ["capture", "screenshot", "screen capture", "recording", "sharing", "transition", "animation", "crossfade", "截图", "录屏"]
            #else
            let startupRows = ["Start at login", "Check for updates automatically", "Update channel", "Show in Dock"]
            let startupKeywords = ["login", "start", "launch", "update", "beta", "channel", "dock", "menu bar", "开机启动", "开机自启", "登录时打开", "菜单栏"]
            let wallpaperRows = ["Keep a video frame as the desktop picture", "Show wallpaper in screen captures", "Opening animation", "Wallpaper transition"]
            let wallpaperKeywords = ["lock", "lock screen", "capture", "screenshot", "screen capture", "recording", "sharing", "desktop picture", "transition", "animation", "crossfade", "锁屏", "截图", "录屏"]
            #endif
            return [
                SettingsNavigationSearchTarget(
                    label: "Language",
                    anchor: .generalLanguage,
                    rows: languageRows,
                    keywords: languageKeywords
                ),
                SettingsNavigationSearchTarget(
                    label: "Startup",
                    anchor: .generalStartup,
                    rows: startupRows,
                    keywords: startupKeywords
                ),
                SettingsNavigationSearchTarget(
                    label: "Wallpaper",
                    anchor: .generalWallpaper,
                    rows: wallpaperRows,
                    keywords: wallpaperKeywords
                ),
            ]
        case .appearance:
            return [
                SettingsNavigationSearchTarget(
                    label: "Window",
                    anchor: .appearanceWindow,
                    rows: ["Appearance", "Setting icons", "Light", "Dark", "Liquid Glass", "Main window background", "Home background ripples"],
                    keywords: [
                        "appearance", "theme", "dark", "light", "background", "ripple", "ripples", "水波", "主题",
                        "icons", "monochrome", "图标",
                    ]
                ),
                SettingsNavigationSearchTarget(
                    label: "Library & Shelf",
                    anchor: .appearanceLibrary,
                    rows: [
                        "Library tile size", "Shelf style", "Autoplay preview on hover", "Open at launch",
                    ],
                    keywords: [
                        "tile size", "library",
                        "shelf style", "facing in", "crate", "folders", "fan", "focus row",
                        "autoplay preview", "hover", "launch", "startup page",
                        "架子样式", "两侧朝中", "木箱", "文件夹", "扇形", "焦点横排",
                        "兩側朝中", "資料夾", "焦點橫排", "内向き", "クレート", "フォルダ", "フォーカス",
                        "hacia dentro", "cajón", "carpetas", "abanico", "fila con foco",
                    ] + ["Facing In", "Crate", "Folders", "Fan", "Focus Row"].flatMap(\.localizedInEveryLanguage)
                ),
            ]
        case .performancePower:
            var targets: [SettingsNavigationSearchTarget] = [
                SettingsNavigationSearchTarget(
                    label: "Performance & Battery",
                    anchor: .performancePause,
                    rows: [
                        "Pause when covered by windows", "Pause in Low Power Mode", "Pause on battery",
                        "Covered area", "Application Pause Rules", "Video preload (RAM)",
                    ],
                    keywords: [
                        "pause", "full-screen", "fullscreen", "battery", "low power",
                        "cover", "occlusion", "application", "window", "visible", "per display", "rules", "exceptions",
                        "memory", "ram", "video preload", "preload", "cache",
                        "全屏", "游戏", "省电",
                    ]
                ),
            ]
            if capabilities.canRender(.scene) {
                targets.append(
                    SettingsNavigationSearchTarget(
                        label: "Rendering",
                        anchor: .performanceRendering,
                        rows: ["Adaptive frame rate", "MetalFX upscaling", "Anti-aliasing", "Quality preset", "Shadows", "Soft shadows",
                               "Volumetric lighting", "Ambient occlusion", "HDR output"],
                        keywords: [
                            "frame rate", "fps", "adaptive", "metalfx", "upscaling", "anti-aliasing", "msaa", "hdr", "rendering",
                            "quality", "shadow", "pcss", "volumetric", "ssao", "ambient occlusion",
                            "抗锯齿", "画质", "阴影", "体积光",
                        ]
                    )
                )
            }
            return targets
        case .overlays:
            #if MAS_BUILD
            let unitRows: [String] = []
            let unitKeywords: [String] = []
            #else
            let unitRows = ["Temperature"]
            let unitKeywords = ["temperature", "celsius", "fahrenheit", "unit"]
            #endif
            return [
                SettingsNavigationSearchTarget(
                    label: "Widgets",
                    anchor: .overlaysAppearance,
                    rows: ["Widget tint", "Widget opacity", "Liquid Glass"] + unitRows,
                    keywords: ["widget", "tint", "opacity", "liquid glass", "panel", "appearance"] + unitKeywords
                ),
            ]
        case .shortcuts:
            return [
                SettingsNavigationSearchTarget(
                    label: "Shortcuts",
                    anchor: .shortcutsMaster,
                    rows: ["Enable Global Shortcuts"],
                    keywords: ["enable global shortcuts", "master switch", "shortcuts"]
                ),
                SettingsNavigationSearchTarget(
                    label: "Global Shortcuts",
                    anchor: .shortcutsGlobal,
                    rows: [
                        "Play / Pause All Wallpapers", "Pause / Resume Display Under Pointer",
                        "Next Wallpaper (Active Display)", "Previous Wallpaper (Active Display)", "Toggle Mute",
                        "Toggle Interaction", "Show / Hide All Wallpapers", "Reload All Wallpapers", "Open Loomscreen",
                    ],
                    keywords: ["global shortcuts", "hotkeys", "keyboard", "bindings", "热键", "键盘"]
                )
            ]
        case .storage:
            #if MAS_BUILD
            let steamCMDRows: [String] = []
            #else
            let steamCMDRows = ["SteamCMD Installation"]
            #endif
            return [
                SettingsNavigationSearchTarget(
                    label: "Storage",
                    anchor: .storageDashboard,
                    rows: ["Wallpapers", "Wallpaper Engine Assets", "System Wallpaper",
                           "Settings & Library", "Saved Covers", "Legacy Scene Files", "Scene Diagnostics",
                           "Runtime Logs", "Web Wallpaper Data", "App Preferences", "Other App Support",
                           "Temporary Files", "System Wallpaper Metadata"] + steamCMDRows + ["Steam Sign-in Profiles",
                           "Linked Original Files", "Wallpaper Locations", "Workshop Wallpapers",
                           "Local Wallpaper Files", "Credential Files", "Application"],
                    keywords: [
                        "storage", "downloaded projects", "engine assets", "projects",
                        "archives", "download archives", "reclaim", "磁盘",
                    ]
                ),
                SettingsNavigationSearchTarget(
                    label: "Caches",
                    anchor: .storageCaches,
                    rows: ["Scene Video Texture Cache", "Workshop Search Cache", "Workshop Preview Images",
                           "Shader Translation Cache", "Compressed Texture Cache", "Audio Transcode Cache", "Web Wallpaper Cache", "Other System Caches",
                           "Memory Caches"],
                    keywords: [
                        "cache", "caches", "video cache", "scene video texture cache",
                        "clear all caches", "wallpaper engine cache", "shader", "audio", "preview", "WebKit", "清理",
                    ]
                )
            ]
        case .workshopSetup:
            #if MAS_BUILD
            return []
            #else
            return [
                SettingsNavigationSearchTarget(
                    label: "Steam connection",
                    anchor: .workshopConnection,
                    rows: ["Steam library", "SteamCMD", "Steam account", "Subscribed wallpapers"],
                    keywords: [
                        "steam", "steamcmd", "doctor", "diagnostics",
                        "steam library", "steam account", "sign in",
                    ]
                ),
                SettingsNavigationSearchTarget(
                    label: "Scene resources",
                    anchor: .workshopAssets,
                    rows: ["Wallpaper Engine assets", "Check for asset updates at launch"],
                    keywords: [
                        "wallpaper engine assets", "engine assets",
                        "download from steam", "link folder",
                    ]
                ),
                SettingsNavigationSearchTarget(
                    label: "Steam Web API key (optional)",
                    anchor: .workshopSetup,
                    rows: ["Steam Web API key"],
                    keywords: ["api key", "steam web api key", "web api", "key"]
                ),
                SettingsNavigationSearchTarget(
                    label: "Content",
                    anchor: .workshopContent,
                    rows: [
                        "Blur mature thumbnails", "Hide items already in your library", "Show presets as wallpapers",
                        "Default sort", "Search scope",
                    ],
                    keywords: [
                        "mature", "blur mature thumbnails", "hide downloaded", "library", "search scope", "title", "description",
                    ],
                    rowAliases: ["Default time frame": "Default sort"]
                ),
                SettingsNavigationSearchTarget(
                    label: "Thumbnail badges",
                    anchor: .workshopBadges,
                    rows: ["Info badges", "Status badges"],
                    keywords: ["badge", "thumbnail badges"],
                    rowAliases: [
                        "Rating": "Info badges", "Resolution": "Info badges",
                        "Already installed": "Status badges", "Update available": "Status badges",
                        "Currently in use": "Status badges",
                    ]
                ),
                SettingsNavigationSearchTarget(
                    label: "Diagnostics",
                    anchor: .workshopDiagnostics,
                    rows: [
                        "SteamCMD binary identity", "Code signature", "Gatekeeper / quarantine",
                        "Steam Library access", "Steam sign-in", "Workshop content folder", "Scene resources",
                        "Background Steam connector",
                    ],
                    keywords: []
                ),
                SettingsNavigationSearchTarget(
                    label: "Privacy & terms",
                    anchor: .workshopLegal,
                    rows: ["File access", "Steam sign-in", "Web API key", "Where requests go", "Wallpaper Engine assets"],
                    keywords: []
                ),
            ]
            #endif
        case .systemWallpaper:
            var targets = [
                SettingsNavigationSearchTarget(
                    label: "Playback",
                    anchor: .systemWallpaperPlayback,
                    rows: ["Video playback"],
                    keywords: []
                ),
            ]
            if capabilities.sku == .pro {
                targets += [
                    SettingsNavigationSearchTarget(
                        label: "Live scenes",
                        anchor: .systemWallpaperLiveScenes,
                        rows: [
                            "Scene playback", "Resolution limit", "Frame Rate",
                            "Hide the wallpaper's clock and calendar on the lock screen", "Loop length",
                        ],
                        keywords: ["resolution", "fps", "lock screen clock", "video copies", "recording", "duration"]
                    ),
                ]
            }
            targets += [
                SettingsNavigationSearchTarget(
                    label: "Storage",
                    anchor: .systemWallpaperStorage,
                    rows: ["Storage used", "Remove All from System Wallpaper"],
                    keywords: []
                ),
                SettingsNavigationSearchTarget(
                    label: "Maintenance",
                    anchor: .systemWallpaperMaintenance,
                    rows: [
                        "Manage Extension Registrations", "Restart Wallpaper Service",
                        "Automatically recover stalled connections",
                    ],
                    keywords: []
                ),
            ]
            return targets
        default:
            return []
        }
    }

    func searchFocus(matching query: String, capabilities: ProductCapabilities) -> SettingsSearchFocus? {
        let terms = query.localizedStandardTokens.filter { !$0.isEmpty }
        guard !terms.isEmpty else { return nil }
        let wholeQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let targets = searchTargets(capabilities: capabilities)
        let landing = SettingsNavigationSearchTarget.landing(in: targets, wholeQuery: wholeQuery, terms: terms)
        let pageRows = rows.filter { row in
            row.localizedInEveryLanguage.contains { text in terms.allSatisfy { text.localizedCaseInsensitiveContains($0) } }
        }
        let hits = targets.flatMap { target in target.matchingRows(terms: terms).map { (anchor: Optional(target.anchor), key: $0) } }
            + pageRows.map { (anchor: SettingsSearchAnchor?.none, key: $0) }
        guard landing != nil || !hits.isEmpty else { return nil }

        let landingRows = hits.filter { $0.anchor == landing?.anchor }.map(\.key)
        let exactRow = landingRows.first { row in
            row.localizedInEveryLanguage.contains { $0.localizedCaseInsensitiveCompare(wholeQuery) == .orderedSame }
        }
        // A row named exactly like its section (General's "Language") still wins over the section.
        let landingRow: String? = if let exactRow {
            exactRow
        } else if landing?.hasLabel(equalTo: wholeQuery) == true {
            nil
        } else {
            landingRows.first
        }
        let everyRow = targets.flatMap(\.rows) + rows
        let isUnique = landingRow.map { key in everyRow.filter { $0 == key }.count == 1 } ?? false
        var marked: [String] = []
        for hit in hits where !marked.contains(hit.key) {
            marked.append(hit.key)
        }
        return SettingsSearchFocus(anchor: landing?.anchor, rows: marked, scrollRow: isUnique ? landingRow : nil)
    }

    func searchMatchHint(matching query: String, capabilities: ProductCapabilities) -> String? {
        let terms = query.localizedStandardTokens.filter { !$0.isEmpty }
        guard !terms.isEmpty else { return nil }

        if let row = rows.first(where: { row in
            row.localizedInEveryLanguage.contains { text in terms.allSatisfy { text.localizedCaseInsensitiveContains($0) } }
        }) {
            return row.localized(in: .appLanguage)
        }

        var keys: [String] = []
        for key in searchTargets(capabilities: capabilities).flatMap({ $0.hintKeys(matchingAny: terms) })
        where key != title && !keys.contains(key) {
            keys.append(key)
        }
        guard !keys.isEmpty else { return nil }
        return keys.prefix(2).map { $0.localized(in: .appLanguage) }.joined(separator: ", ")
    }
}

struct SettingsNavigationSearchTarget: Hashable {
    let label: String
    let anchor: SettingsSearchAnchor
    /// Catalog keys of the section's rows, searched in every shipped language like `label`.
    let rows: [String]
    let keywords: [String]
    var rowAliases: [String: String] = [:]

    /// Built once over the Pro superset and keyed by the whole target: a section whose rows
    /// differ by capability (General's Language in Lite) must miss rather than reuse Pro's names.
    private static let indexes: [Self: SearchIndex] = Dictionary(
        uniqueKeysWithValues: SettingsNavigation.allItems
            .flatMap { $0.searchTargets(capabilities: ProductCapabilities.pro.withWorkshopOnline()) }
            .map { ($0, SearchIndex($0)) }
    )

    private var index: SearchIndex {
        Self.indexes[self] ?? SearchIndex(self)
    }

    /// The section a query lands in: exact name first, since "Global Shortcuts" also sits inside the earlier
    /// "Enable Global Shortcuts" section.
    static func landing(in targets: [Self], wholeQuery: String, terms: [String]) -> Self? {
        targets.first { $0.hasName(equalTo: wholeQuery) } ?? targets.first { $0.matches(terms: terms) }
    }

    func matches(terms: [String]) -> Bool {
        let text = index.text
        return terms.allSatisfy { text.localizedCaseInsensitiveContains($0) }
    }

    func hasLabel(equalTo query: String) -> Bool {
        index.names.first?.texts.contains { $0.localizedCaseInsensitiveCompare(query) == .orderedSame } ?? false
    }

    /// Rows only, never the label: a label names the section, which the page marks on its header.
    func matchingRows(terms: [String]) -> [String] {
        index.names.dropFirst().filter { name in
            name.texts.contains { text in terms.allSatisfy { text.localizedCaseInsensitiveContains($0) } }
        }.map(\.key)
    }

    func hasName(equalTo query: String) -> Bool {
        index.names.contains { name in
            name.texts.contains { $0.localizedCaseInsensitiveCompare(query) == .orderedSame }
        }
    }

    func matchHint(matching terms: [String]) -> String {
        let name = index.names.first { name in
            name.texts.contains { text in terms.allSatisfy { text.localizedCaseInsensitiveContains($0) } }
        }
        if let name {
            return name.key.localized(in: .appLanguage)
        }

        let localizedLabel = label.localized(in: .appLanguage)
        // Keywords are untranslated synonyms: only a language-neutral token such as FPS or 4K may reach the screen.
        guard let keyword = keywords.first(where: { keyword in
            terms.allSatisfy { keyword.localizedCaseInsensitiveContains($0) }
        })?.formattedSearchHint, keyword.allSatisfy({ $0.isASCII && ($0.isUppercase || $0.isNumber) }) else {
            return localizedLabel
        }

        return String(localized: "\(localizedLabel): \(keyword)", bundle: .appLanguage)
    }

    /// Catalog keys saying where any of `terms` hit this section: its matching rows, else its label when the label or a keyword holds one.
    func hintKeys(matchingAny terms: [String]) -> [String] {
        let holdsTerm = { (text: String) in terms.contains { text.localizedCaseInsensitiveContains($0) } }
        let rowKeys = index.names.dropFirst().filter { $0.texts.contains(where: holdsTerm) }.map(\.key)
        guard rowKeys.isEmpty else { return rowKeys }
        let labelHit = index.names.first?.texts.contains(where: holdsTerm) == true || keywords.contains(where: holdsTerm)
        return labelHit ? [label] : []
    }

    private struct SearchIndex {
        let names: [(key: String, texts: [String])]
        let text: String

        init(_ target: SettingsNavigationSearchTarget) {
            names = ([target.label] + target.rows).map { ($0, $0.localizedInEveryLanguage) }
                + target.rowAliases.sorted { $0.key < $1.key }.map { ($0.value, $0.key.localizedInEveryLanguage) }
            text = (names.flatMap(\.texts) + target.keywords).joined(separator: " ")
        }
    }
}

extension String {
    func localized(in bundle: Bundle) -> String {
        String(localized: String.LocalizationValue(self), bundle: bundle)
    }

    /// Every shipped translation of this key, plus the key itself.
    ///
    /// Search indexes all of them rather than only the current language: a bilingual user
    /// running the app in English still searches in their own language, and Apple's own
    /// `.searchTerms` files mix the two for the same reason.
    var localizedInEveryLanguage: [String] {
        [self] + SettingsLocalizationBundles.all.map { localized(in: $0) }
    }
}

enum SettingsLocalizationBundles {
    static let all: [Bundle] = AppLanguagePreference.allCases
        .filter { $0 != .system }
        .map { $0.localizationBundle() }
}

private extension String {
    var localizedStandardTokens: [String] {
        trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    var formattedSearchHint: String {
        split(separator: " ")
            .map { token in
                token.lowercased() == "fps" ? "FPS" : token.capitalized
            }
            .joined(separator: " ")
    }
}
