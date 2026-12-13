import LiveWallpaperCore
import SwiftUI

@MainActor @Observable
final class PageGuideSession {
    private(set) var context: PageGuideContext?
    private(set) var index = 0
    private(set) var tourPage: OnboardingProgress.Page?
    private(set) var tourPages: [OnboardingProgress.Page] = []
    @ObservationIgnored private var progress: OnboardingProgress?
    @ObservationIgnored private var router: EditDeskRouter?
    @ObservationIgnored private var displayID: CGDirectDisplayID = 0

    var isTour: Bool {
        tourPage != nil
    }

    var steps: [PageGuideStep] {
        let steps = context?.steps ?? []
        return isTour && tourPage == .settings ? steps + [.completion] : steps
    }

    var currentStep: PageGuideStep? {
        let steps = steps
        guard steps.indices.contains(index) else { return nil }
        return steps[index]
    }

    var stepNumber: Int {
        guard let tourPage, let position = tourPages.firstIndex(of: tourPage) else { return index + 1 }
        return tourPages.prefix(position).reduce(0) { $0 + PageGuideContext.onboarding($1).steps.count } + index + 1
    }

    var stepCount: Int {
        isTour ? tourPages.reduce(0) { $0 + PageGuideContext.onboarding($1).steps.count } + 1 : steps.count
    }

    var canGoBack: Bool {
        index > 0 || (tourPage != nil && tourPage != tourPages.first)
    }

    var isLastStep: Bool {
        index + 1 == steps.count && (!isTour || tourPage == tourPages.last)
    }

    func start(_ context: PageGuideContext, router: EditDeskRouter? = nil) {
        close()
        index = 0
        self.router = router
        self.context = context
        revealSettingsStep()
    }

    func startTour(progress: OnboardingProgress, router: EditDeskRouter, from page: OnboardingProgress.Page? = nil) {
        close()
        self.progress = progress
        progress.markTourPresented()
        self.router = router
        displayID = router.detailDisplayID ?? CGMainDisplayID()
        tourPages = progress.visiblePages
        guard let first = page ?? progress.currentPage, tourPages.contains(first) else { close(); return }
        show(first)
    }

    func close() {
        index = 0
        context = nil
        tourPage = nil
        tourPages = []
        progress = nil
        router = nil
    }

    /// Menu commands and external navigation can leave the guide's page while its scrim is up.
    func closeIfOutsideRoute(_ router: EditDeskRouter) {
        guard let tourPage else { close(); return }
        let expectedPage: EditDeskRouter.Page = switch tourPage {
        case .home, .configuration, .overlay: .home
        case .library: .library
        case .workshop: .workshop
        case .settings: .settings
        }
        let expectedDisplay: CGDirectDisplayID? = switch tourPage {
        case .configuration, .overlay: displayID
        default: nil
        }
        if router.page != expectedPage || router.detailDisplayID != expectedDisplay {
            close()
        }
    }

    private func show(_ page: OnboardingProgress.Page) {
        tourPage = page
        context = .onboarding(page)
        index = 0
        router?.showOnboardingStep(page, displayID: displayID)
    }

    func back() {
        if index > 0 {
            index -= 1
        } else if let tourPage, let position = tourPages.firstIndex(of: tourPage), position > 0 {
            show(tourPages[position - 1])
            index = steps.count - 1
        }
        revealSettingsStep()
    }

    func next() {
        guard context != nil else { return }
        if index + 1 < steps.count {
            index += 1
            revealSettingsStep()
        } else if let tourPage, let position = tourPages.firstIndex(of: tourPage) {
            progress?.record(tourPage)
            if position + 1 < tourPages.count {
                show(tourPages[position + 1])
            } else {
                close()
            }
        } else {
            close()
        }
    }

    private func revealSettingsStep() {
        if let step = currentStep, case let .settingsItem(destination) = step.target {
            router?.openSettings(destination)
        }
    }
}

enum PageGuideTarget: Hashable {
    case navigation, page, status, playback, optionsPanel, overlayCanvas, overlayTools, overlayAdd, settingsSearch, display, shelfHandle, libraryTools, libraryFilters, steamMenu, workshopDownloads, detailLayers, detailActions, detailShared, automationModes, automationRevert
    case settingsItem(SettingsNavigation)
}

enum PageGuideContext: CaseIterable {
    case overview, library, saved, workshop, settings, configuration, overlays, automation

    static func page(_ page: EditDeskRouter.Page) -> Self {
        switch page {
        case .home: .overview
        case .library: .library
        case .schemes: .saved
        case .workshop: .workshop
        case .settings: .settings
        }
    }

    static func onboarding(_ page: OnboardingProgress.Page) -> Self {
        switch page {
        case .home: .overview
        case .library: .library
        case .workshop: .workshop
        case .configuration: .configuration
        case .overlay: .overlays
        case .settings: .settings
        }
    }

    private static var importHint: LocalizedStringKey {
        #if MAS_BUILD
        "Drag a video or a web folder onto a display"
        #elseif LITE_BUILD
        "Drag a video or a web folder onto a display, or set up Apple Aerials"
        #else
        "Drag a video, a web folder or a Wallpaper Engine project onto a display, or set up Apple Aerials"
        #endif
    }

    private static var aerialsSteps: [PageGuideStep] {
        #if MAS_BUILD
        []
        #else
        [.init(.libraryFilters, "Apple Aerials", "Open Filters and turn on only Aerials to connect the local aerial folder. Download videos first in macOS System Settings › Wallpaper if the list is empty.")]
        #endif
    }

    private static var workshopSteps: [PageGuideStep] {
        #if LITE_BUILD
        []
        #else
        [
            .init(.page, "Browse before connecting", "Search the Workshop, open Filters to narrow by type, maturity, resolution or genre, and choose an order from the sort menu; Most Popular has its own time ranges. The heart button shows only wallpapers you liked. A Steam Web API key is optional; its settings explain the extra information it enables.", settingsAnchor: .workshopSetup),
            .init(.steamMenu, "Connect or import locally", "The Steam menu at the top right signs in under Steam Account, syncs subscribed wallpapers and adds items from a Workshop URL or ID. Downloads need SteamCMD and ownership of Wallpaper Engine. Import a Local Folder works without signing in."),
            .init(.steamMenu, "Install the download component", "Open Settings › Workshop › Steam connection and choose Set up SteamCMD. Loomscreen shows the download size and location before installing. If it's already installed, use Locate automatically or Choose SteamCMD.", settingsAnchor: .workshopConnection),
            .init(.steamMenu, "Authorize your Steam library", "In Steam connection, choose or authorize your Steam library folder. This grants Loomscreen access to local Workshop files; it does not sign you in. Follow the folder picker's instructions, then check the library status.", settingsAnchor: .workshopConnection),
            .init(.steamMenu, "Sign in and confirm Steam Guard", "Use the Steam account that owns Wallpaper Engine. Enter its account name and password, then approve Steam Guard on your phone or enter the requested email or authenticator code. Signing into the Steam app alone does not connect Loomscreen.", settingsAnchor: .workshopConnection),
            .init(.steamMenu, "API key is optional", "You can continue without a Steam Web API key. To add one, open Get a key in Workshop settings, sign in on Steam's official website, then paste your own key back here and wait for validation before saving. A key adds metadata and faster search; it does not replace SteamCMD sign-in.", settingsAnchor: .workshopSetup),
            .init(.steamMenu, "Prepare scene resources", "Before using scene wallpapers, set up shared Wallpaper Engine assets in Settings › Workshop › Scene resources. Download them with your connected Steam account or choose an existing assets folder. Missing assets can leave textures and effects absent even when a scene plays. Video wallpapers do not need these assets.", settingsAnchor: .workshopAssets),
            .init(.workshopDownloads, "Download and apply", "Click a result to open its details, then download it and choose a display; watch for setup or compatibility messages there. The arrow button beside the Steam menu lists downloads in progress and any that failed. Downloaded items appear in Wallpaper Library."),
        ]
        #endif
    }

    private static var performanceStep: PageGuideStep {
        #if LITE_BUILD
        .init(.settingsItem(.performancePower), "Performance", "Performance controls automatic pausing and memory use. Adjust these options to suit your Mac.")
        #else
        .init(.settingsItem(.performancePower), "Performance", "Performance controls automatic pausing, adaptive frame rate and memory use. Adjust these options to suit your Mac.")
        #endif
    }

    private static var playbackStep: PageGuideStep {
        #if LITE_BUILD
        .init(.playback, "Audio, scaling and frame rate", "The bar at the bottom of the preview sets scaling, audio and frame rate; its controls vary by wallpaper type. Frame Rate caps rendering, not playback speed. For web wallpapers, Interaction sends desktop clicks to the page; turn it off to use desktop icons.")
        #else
        .init(.playback, "Audio, scaling and frame rate", "The bar at the bottom of the preview sets scaling, audio and frame rate; its controls vary by wallpaper type. Frame Rate caps rendering, not playback speed. For web wallpapers, Interaction sends desktop clicks to the page; turn it off to use desktop icons. Scene buttons receive clicks only in their own areas.")
        #endif
    }

    private static var navigationStep: PageGuideStep {
        #if LITE_BUILD
        .init(.navigation, "Find your way around", "Overview shows your displays. Wallpaper Library holds your sources; turn on Bookmarks under Filters to see the ones you marked. Schemes holds saved display setups. The gear button at the top right opens Settings.")
        #else
        .init(.navigation, "Find your way around", "Overview shows your displays. Wallpaper Library holds your sources; turn on Bookmarks under Filters to see the ones you marked. Schemes holds saved display setups, and Workshop finds new wallpapers. The gear button at the top right opens Settings.")
        #endif
    }

    private static var systemWallpaperSteps: [PageGuideStep] {
        #if MAS_BUILD
        []
        #else
        guard #available(macOS 26.0, *) else { return [] }
        return [.init(.settingsItem(.systemWallpaper), "System Wallpaper", "System Wallpaper lets the macOS desktop and lock screen follow Loomscreen; its status card explains how to turn this on in System Settings › Wallpaper. Video playback chooses whether copies play always or only on the lock screen. App effects, overlays and playback controls do not apply there.")]
        #endif
    }

    private static var workshopSettingsSteps: [PageGuideStep] {
        #if LITE_BUILD
        []
        #else
        [.init(.settingsItem(.workshopSetup), "Workshop", "Workshop holds the Steam connection, scene resources, the optional Steam Web API key and browsing defaults. Diagnostics and Privacy & terms start folded; a search that lands there or a failed check opens them.")]
        #endif
    }

    private static var integrationsStep: PageGuideStep {
        #if LITE_BUILD
        .init(.settingsItem(.integrations), "Integrations", "Integrations controls weather location. Enable only the permissions needed by the features you use.")
        #else
        .init(.settingsItem(.integrations), "Integrations", "Integrations controls weather location and supported audio response. Enable only the permissions needed by the features you use.")
        #endif
    }

    private static var overlaysSettingsStep: PageGuideStep {
        #if MAS_BUILD
        .init(.settingsItem(.overlays), "Overlays", "Overlays changes shared widget appearance. Arrange individual widgets on each display's Overlays page.")
        #else
        .init(.settingsItem(.overlays), "Overlays", "Overlays changes shared widget appearance and units. Arrange individual widgets on each display's Overlays page.")
        #endif
    }

    private static var overlayLayerStep: PageGuideStep {
        #if MAS_BUILD
        .init(.detailLayers, "Your overlay layer", "Overlays adds independent clocks, weather and widgets above the wallpaper. Choose Wallpaper in the same control to switch back; the display menu at the top left chooses which screen you are editing.")
        #else
        .init(.detailLayers, "Your overlay layer", "Overlays adds independent clocks, weather, music and widgets above the wallpaper. Choose Wallpaper in the same control to switch back; the display menu at the top left chooses which screen you are editing.")
        #endif
    }

    private static var overlayPreviewStep: PageGuideStep {
        #if MAS_BUILD
        .init(.overlayTools, "Preview and desktop", "The preview menu at the top right can show sample data. Check the actual desktop for live values. Weather needs a location in Settings › Integrations.")
        #else
        .init(.overlayTools, "Preview and desktop", "The preview menu at the top right can show sample data. Check the actual desktop for live values. Weather needs a location in Settings › Integrations; music needs a supported player.")
        #endif
    }

    var steps: [PageGuideStep] {
        switch self {
        case .overview:
            [
                .init(.page, "Welcome to Loomscreen", "Thanks for downloading Loomscreen! Loomscreen is a menu bar app. Closing this window keeps wallpapers running. Click its menu bar icon and choose Manage to return. Show in Dock in General settings also makes the app available in the Dock and Command-Tab."),
                Self.navigationStep,
                .init(.display, "Choose a display", "Click a display to open its Wallpaper and Overlays pages. Drop a file onto a display to apply it only there. Point at a display to pause or resume it; while a playlist runs, Previous and Next skip buttons also appear there and in the menu bar. Its context menu reloads or renames the display, applies its wallpaper to other displays, or clears it.", footnote: Self.importHint),
                .init(.shelfHandle, "Open the wallpaper shelf", "Click Wallpaper Library at the bottom, or scroll upward, to reveal the shelf. Continue upward for the full library. The shelf shows covers only; search, Filters and sorting are in the full library."),
                .init(.status, "Understand playback", "The status capsule describes system load. If a wallpaper stops, check its display status and Settings › Performance for automatic pause rules. Closing this window keeps wallpapers running; the menu bar opens it again."),
            ]
        case .library:
            [
                .init(.libraryTools, "Import, filter and sort", "The plus button at the top right adds files to the library without changing a display. Use search, open Filters to narrow by source, bookmarks or recent use, and choose a sort order from the menu beside the plus button. Local files stay in their original location; keep them available."),
                .init(.page, "Apply a wallpaper", "Click a wallpaper for details and choose a display, or drag it onto one of the displays that appear in the middle of the window. Bookmark marks it for the Bookmarks filter; a scheme saves the display's settings and overlays too. Source files stay in their original location."),
            ] + Self.aerialsSteps
        case .saved:
            [
                .init(.page, "Display setups you saved", "A scheme recalls one display's wallpaper, playback settings and overlays. Click a scheme for details and choose a display at the bottom, or drag its card onto a display. Bookmarked wallpapers are in Wallpaper Library when you turn on Bookmarks under Filters."),
                .init(.navigation, "Return to your displays", "Return to Overview to adjust the result. Use the Scheme button (stacked squares) at the top right of the display's page to save its current configuration for later."),
            ]
        case .workshop:
            Self.workshopSteps
        case .settings:
            [
                .init(.settingsSearch, "Search for a setting", "Search Settings at the top finds both pages and individual settings and lists them in the sidebar. Without a search, the sidebar groups pages by task. The information buttons explain each setting's scope and effects."),
                .init(.settingsItem(.general), "Startup and transitions", "General controls language, login startup, the Dock, and the wallpaper transition and opening animation."),
                .init(.settingsItem(.displayDefaults), "Defaults for new wallpapers", "Display Defaults seed a display's first wallpaper. Adjust a wallpaper that is already set in Wallpaper Properties on that display's page."),
                Self.performanceStep,
                Self.integrationsStep,
                .init(.settingsItem(.shortcuts), "Shortcuts", "Shortcuts configures keyboard actions for playback, wallpapers and the app window."),
                Self.overlaysSettingsStep,
            ] + Self.systemWallpaperSteps + Self.workshopSettingsSteps + [
                .init(.settingsItem(.backupRestore), "Backup & Restore", "Backup & Restore saves settings without wallpaper files. Review the confirmation before importing a backup."),
                .init(.settingsItem(.advanced), "Advanced", "Advanced provides diagnostics and reset. Review each confirmation before resetting settings or deleting content."),
                .init(.settingsItem(.about), "About", "About shows the app version, support links and Welcome Tour. You can replay this tour here anytime."),
            ]
        case .configuration:
            [
                .init(.detailLayers, "Wallpaper and Overlays", "Wallpaper and Overlays at the top switch between this display's wallpaper and the widgets above it. The display menu beside the back arrow chooses another screen; the back arrow returns to Overview."),
                Self.playbackStep,
                .init(.playback, "Reload or clear", "Reload at the right end of the bar restarts this display's content. Clear removes its wallpaper configuration after you confirm; the source file stays where it is."),
                .init(.optionsPanel, "Wallpaper Properties", "Wallpaper Properties floats at the top right of the preview with this wallpaper's own options. The minus button folds it into a small button; the arrows widen it to half the preview. Reset Current Display, shown once you change something, restores the defaults and keeps the wallpaper."),
                .init(.detailActions, "Change the wallpaper", "Change Wallpaper, the swapping rectangles icon at the top right, opens a menu: Choose from Library opens Wallpaper Library with this display as the target, or import a file or enter a web address instead. Only this display changes."),
                .init(.detailShared, "Save, automate or share", "The four icons at the top right are, from left to right: Wallpaper Automation (calendar with clock), Bookmark, Scheme (stacked squares) and Apply to All Displays (overlapping squares). Wallpaper Automation switches this display by list, schedule or library shuffle. Bookmark marks the wallpaper; Scheme saves the display setup without copying source files. Apply to All Displays affects every connected display—check the target first."),
            ]
        case .overlays:
            [
                Self.overlayLayerStep,
                .init(.overlayAdd, "Add a widget", "Add Widget at the bottom opens the widget library; you can also pull the handle up. Choose a type on the left, then click a size to add it or drag it onto the canvas."),
                .init(.overlayCanvas, "Edit a widget", "Click a widget on the canvas to open its settings in a panel beside it; drag the panel by its title to move it, and click the red cross on the widget to remove it. Drag to move a widget, and hold Command while dragging to place it without snapping."),
                .init(.overlayTools, "Layers, visibility and effects", "Layers lists this display's overlays; select one to edit it, and Remove All at the bottom of the list clears the widgets, clock and music while the effect layer keeps its own switch. The eye button hides or shows every overlay on this display and keeps their layout. Effect Layer is the last row in Layers: its switch turns the particle effect on or off, and selecting the row opens its options."),
                Self.overlayPreviewStep,
                .init(.detailShared, "Copy or remove overlays", "Copy to Other Displays, the overlapping squares icon at the top right, asks for confirmation, then replaces overlays on every other connected display. The red cross on a selected widget removes that widget, and Remove All in Layers clears this display's widgets, clock and music while the effect layer keeps its own switch. Neither touches the wallpaper."),
            ]
        case .automation:
            [
                .init(.automationModes, "Choose an automation mode", "Single keeps the current wallpaper and never switches; the three modes to its right switch automatically. List plays the wallpapers you add in order or shuffled, by hand or on a timer. Schedule assigns wallpapers to hours of the day. Library Shuffle picks a random wallpaper from your whole library at each interval."),
                .init(.page, "Edit each mode", "In List, drag records to reorder them, click the + card to add more, and choose Preview on This Display from a record's menu to try one; the bar at the bottom sets the interval, Align to Clock, Auto-Advance, Loop and Shuffle. In Schedule, select a slot to choose its wallpaper and hours, drag the ends of its arc, or double-click an empty hour to add a slot; Unscheduled Hours covers the rest of the day. In Library Shuffle, click the deck to draw the next wallpaper; excluded wallpapers are never drawn."),
                .init(.page, "Skipped wallpapers", "A wallpaper that fails to load is retried once, then marked Skipped. In List, click its Skipped badge to include it again; in Library Shuffle, click Excluded and Skipped, the button with a count at the right of the bottom bar, then Enable Again. Automation pauses while the screen is locked or the display sleeps, and does not replay changes it missed."),
                .init(.automationRevert, "Valid changes apply right away", "Each valid change here applies to this display as you make it; there is no Save button. A schedule with overlapping slots or a slot without a wallpaper takes effect only once you fix it. The Revert button (curved arrow) at the top right puts back the automation you had when you opened this page. After you leave, Undo reverses the whole visit in one step."),
            ]
        }
    }
}

struct PageGuideStep {
    static var completion: Self {
        .init(.page, "Enjoy your wallpapers!", "You're all set. Thanks for using Loomscreen—enjoy your desktop! You can replay this tour anytime from Settings › About.")
    }

    let target: PageGuideTarget
    let title: LocalizedStringKey
    let message: LocalizedStringKey
    let footnote: LocalizedStringKey?
    let settingsAnchor: SettingsSearchAnchor?

    init(_ target: PageGuideTarget, _ title: LocalizedStringKey, _ message: LocalizedStringKey, footnote: LocalizedStringKey? = nil, settingsAnchor: SettingsSearchAnchor? = nil) {
        self.target = target
        self.title = title
        self.message = message
        self.footnote = footnote
        self.settingsAnchor = settingsAnchor
    }
}

struct PageGuideAnchorKey: PreferenceKey {
    static let defaultValue: [PageGuideTarget: Anchor<CGRect>] = [:]
    static func reduce(value: inout [PageGuideTarget: Anchor<CGRect>], nextValue: () -> [PageGuideTarget: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}

extension View {
    func pageGuideTarget(_ target: PageGuideTarget?) -> some View {
        transformAnchorPreference(key: PageGuideAnchorKey.self, value: .bounds) { anchors, anchor in
            if let target {
                anchors[target] = anchor
            }
        }
    }
}

struct PageGuideButton: View {
    let context: PageGuideContext
    var grouped = false
    @Environment(PageGuideSession.self) private var session: PageGuideSession?
    @Environment(EditDeskRouter.self) private var router: EditDeskRouter?

    var body: some View {
        Group {
            if grouped {
                GlassToolbarItem("questionmark") { session?.start(context, router: router) }
            } else {
                GlassIconButton("questionmark", size: .large) { session?.start(context, router: router) }
            }
        }
        .help(Text("Explain This Page"))
        .accessibilityLabel(Text("Explain This Page"))
        .accessibilityIdentifier("pageGuide.open")
    }
}

/// Panel geometry is independent of the underlying page layout and recomputed on every resize.
enum PageGuideLayout {
    static let margin: CGFloat = 24
    static let topClearance: CGFloat = 72
    static let preferredWidth: CGFloat = 380

    static func frame(in size: CGSize, panel: CGSize, target: CGRect?) -> CGRect {
        let bounds = CGRect(x: margin, y: topClearance,
                            width: max(0, size.width - margin * 2),
                            height: max(0, size.height - topClearance - margin))
        let width = min(panel.width, bounds.width)
        let height = min(panel.height, bounds.height)
        func clamped(_ origin: CGPoint) -> CGRect {
            CGRect(x: min(max(origin.x, bounds.minX), bounds.maxX - width),
                   y: min(max(origin.y, bounds.minY), bounds.maxY - height), width: width, height: height)
        }
        guard let target, !target.isEmpty else {
            return clamped(CGPoint(x: bounds.maxX - width, y: bounds.maxY - height))
        }
        let gap: CGFloat = 12
        let candidates = [
            CGPoint(x: target.midX - width / 2, y: target.maxY + gap),
            CGPoint(x: target.midX - width / 2, y: target.minY - height - gap),
            CGPoint(x: target.minX - width - gap, y: target.midY - height / 2),
            CGPoint(x: target.maxX + gap, y: target.midY - height / 2),
        ].map(clamped)
        func score(_ rect: CGRect) -> CGFloat {
            let overlap = rect.intersection(target)
            let area = overlap.isNull ? 0 : overlap.width * overlap.height
            return area * 10000 + pow(rect.midX - target.midX, 2) + pow(rect.midY - target.midY, 2)
        }
        return candidates.min { score($0) < score($1) } ?? bounds
    }
}

struct PageGuideHost: View {
    let session: PageGuideSession
    let anchors: [PageGuideTarget: Anchor<CGRect>]
    var onOpenWorkshopSettings: ((SettingsSearchAnchor) -> Void)?
    @FocusState private var guideFocused: Bool
    @State private var measuredPanel = CGSize(width: PageGuideLayout.preferredWidth, height: 280)

    var body: some View {
        if session.context != nil {
            GeometryReader { geometry in
                // GeometryReader can update after close() clears the session, before this host unmounts.
                if let step = session.currentStep {
                    let rect = step.target == .page ? nil : anchors[step.target].map {
                        geometry[$0].insetBy(dx: -DesignTokens.Spacing.sm, dy: -DesignTokens.Spacing.sm)
                    }
                    ZStack {
                        GuideScrim(hole: rect)
                            .fill(.black.opacity(0.22), style: FillStyle(eoFill: true))
                            .contentShape(Rectangle())
                            .onTapGesture { session.close() }
                            .accessibilityHidden(true)
                        if let rect {
                            RoundedRectangle(cornerRadius: DesignTokens.Corner.md)
                                .strokeBorder(DesignTokens.Colors.accent, lineWidth: 3)
                                .frame(width: max(0, rect.width), height: max(0, rect.height))
                                .position(x: rect.midX, y: rect.midY)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                        let panelFrame = PageGuideLayout.frame(in: geometry.size, panel: measuredPanel, target: rect)
                        ViewThatFits(in: .vertical) {
                            panel(step)
                            ScrollView { panel(step) }
                        }
                        .frame(width: min(PageGuideLayout.preferredWidth, max(0, geometry.size.width - PageGuideLayout.margin * 2)))
                        .frame(maxHeight: max(0, geometry.size.height - PageGuideLayout.topClearance - PageGuideLayout.margin))
                        .fixedSize(horizontal: false, vertical: true)
                        .onGeometryChange(for: CGSize.self, of: \.size) { measuredPanel = $0 }
                        .position(x: panelFrame.midX, y: panelFrame.midY)
                    }
                }
            }
            .focusable()
            .focusEffectDisabled()
            .focused($guideFocused)
            .onAppear { guideFocused = true }
            .onKeyPress(.escape) { session.close(); return .handled }
            .accessibilityIdentifier("pageGuide.overlay")
        }
    }

    private func panel(_ step: PageGuideStep) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.md) {
            HStack {
                Text(session.isTour ? "Welcome Tour" : "Explain This Page")
                    .font(DesignTokens.Typography.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                GlassIconButton("xmark", size: .regular) { session.close() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityLabel(Text("Close"))
                    .help(Text("Close"))
            }
            Text(step.title)
                .font(DesignTokens.Typography.sectionTitle)
                .accessibilityAddTraits(.isHeader)
            Text(step.message)
                .font(DesignTokens.Typography.body)
                .fixedSize(horizontal: false, vertical: true)
            if let footnote = step.footnote {
                Text(footnote)
                    .font(DesignTokens.Typography.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let anchor = step.settingsAnchor, let onOpenWorkshopSettings {
                Button(anchor == .workshopSetup ? "API Key Settings (Optional)" : "Open Workshop Settings") {
                    onOpenWorkshopSettings(anchor)
                }
                    .buttonStyle(.bordered)
            }
            HStack {
                Button("Back") { session.back() }
                    .disabled(!session.canGoBack)
                    .buttonStyle(.bordered)
                Spacer(minLength: DesignTokens.Spacing.sm)
                Text("Step \(session.stepNumber) of \(session.stepCount)")
                    .font(DesignTokens.Typography.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Spacer(minLength: DesignTokens.Spacing.sm)
                Button(session.isLastStep ? (session.isTour ? "Finish Tour" : "Done") : "Next Step") { session.next() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("pageGuide.next")
            }
        }
        .padding(DesignTokens.Spacing.lg)
        .background(DesignTokens.Colors.surfaceRaised, in: RoundedRectangle(cornerRadius: DesignTokens.Corner.sheet))
        .shadow(color: .black.opacity(0.25), radius: 16, y: 8)
        .accessibilityElement(children: .contain)
    }
}

private struct GuideScrim: Shape {
    var hole: CGRect?
    func path(in rect: CGRect) -> Path {
        var path = Path(rect)
        if let hole, !hole.isEmpty {
            path.addRoundedRect(in: hole, cornerSize: CGSize(width: DesignTokens.Corner.md, height: DesignTokens.Corner.md))
        }
        return path
    }
}
