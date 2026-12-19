import CoreGraphics
import LiveWallpaperCore
import SwiftUI

enum DetailPreviewSpace {
    static let name = "display-detail-window"
    static let hero = "display-detail-hero"
    static let workspace = "display-detail-workspace"
}

struct DetailPreviewFrameKey: PreferenceKey {
    static let defaultValue: [CGDirectDisplayID: CGRect] = [:]
    static func reduce(value: inout [CGDirectDisplayID: CGRect], nextValue: () -> [CGDirectDisplayID: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}

enum DetailSection: Hashable {
    case wallpaper
    case overlay
}

/// Everything the detail shell hands back out; the host owns the side effects.
struct DetailActions {
    var back: () -> Void
    var selectDisplay: (CGDirectDisplayID) -> Void
    var saveAsScheme: () -> Void
    var applyToAll: () -> Void
    /// The transport drives the desktop session, not the still hero.
    var playback: (StagePlaybackAction) -> Void
    var recapture: () -> Void
    var copyOverlays: () -> Void
    var openAutomation: (() -> Void)?
    /// The Save as Scheme popover `saveAsScheme` opens, and its name draft, both kept by the host across displays.
    var schemeCapturePresented: Binding<Bool> = .constant(false)
    var schemeNameDraft: Binding<String> = .constant("")
    var applyScheme: (ScreenScheme) -> Void = { _ in }
    var manageSchemes: () -> Void = {}
    var bookmark: DetailBookmarkTarget?
    /// nil while the wallpaper library is empty.
    var chooseFromLibrary: (() -> Void)?
    var browseWorkshop: (() -> Void)?
    var importFile: () -> Void = {}
    var enterWebAddress: () -> Void = {}
    /// Present only while this display keeps a saved video (web page) it is not showing.
    var switchBackToVideo: (() -> Void)?
    var switchBackToWebPage: (() -> Void)?
    var applyWebSource: (HTMLSource) -> Void = { _ in }
    var swipe: (DetailSwipeStep) -> Void = { _ in }
    /// Takes the localized text of a failed display-control call.
    var reportDisplayFailure: (String) -> Void = { _ in }
    var backLabel: LocalizedStringKey = "Overview"
}

/// What the detail hands the automation page it shows in place of its own workspace.
struct DetailAutomationPresentation {
    /// False while the page slides in or out.
    let entered: Bool
    /// Shared by the detail's section control and the page's mode control, so one morphs into the other.
    let segments: Namespace.ID
    /// Plays the exit, then dismisses the page.
    let close: () -> Void
}

struct DetailAutomation {
    let page: (DetailAutomationPresentation) -> AnyView
    /// Unmounts the page once its exit has played.
    let dismiss: () -> Void
}

/// One toolbar and one background shared by the wallpaper and overlay workspaces.
@MainActor
struct DisplayDetail<HUD: View, Inspector: View, Overlay: View, Status: View>: View {
    let displayName: String
    let tags: [DetailDisplayTag]
    let hero: DetailHeroStatus
    let heroImage: CGImage?
    @Binding var section: DetailSection
    let heroVisible: Bool
    var returning = false
    let actions: DetailActions
    @ViewBuilder let hud: () -> HUD
    @ViewBuilder let inspector: (CGFloat) -> Inspector
    @ViewBuilder let overlayCanvas: (CGSize) -> Overlay
    var isEmpty = false
    var preview: DetailPreviewState = .hero
    /// The attempt's page while `preview` shows one, otherwise the notices above the setup or hero.
    @ViewBuilder let wallpaperStatus: () -> Status
    /// The shown display; nil leaves the empty setup and Save as Scheme without a target.
    var screen: Screen?
    var webTransform: DetailWebTransform?
    /// The side the shown display's preview slides in from when another display is switched to.
    var switchEdge: HorizontalEdge = .trailing
    @Binding var optionsPanel: WallpaperOptionsPanelMode
    /// The page shown over the workspace, top bar included; nil while none is.
    var automation: DetailAutomation?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var chromeVisible = false
    @State private var automationEntered = false
    @State private var heroHUDTop: CGFloat?
    @State private var attemptOptionsPanel = WallpaperOptionsPanelMode.collapsed
    @Namespace private var segments

    var body: some View {
        ZStack(alignment: .top) {
            VStack(spacing: 0) {
                DetailTopBar(tags: tags, section: $section, actions: actions,
                             hasWallpaper: !isEmpty, screen: screen,
                             attemptShown: section == .wallpaper && preview.showsAttempt,
                             segments: segments, segmentsAreSource: !automationEntered)
                    .opacity(chromeVisible && !automationEntered ? 1 : 0)
                    .offset(y: chromeVisible || reduceMotion ? 0 : -8)
                    .allowsHitTesting(heroVisible && chromeVisible && automation == nil)
                    .disabled(automation != nil)
                    .accessibilityHidden(automation != nil)
                    .coveredByInfoOverlay()
                    // Above the workspace, whose content can reach up into this strip and take its clicks.
                    .zIndex(1)
                workspace
                    // Scroll views draw up into the top bar's strip, which has no fill to hide them.
                    .clipped()
                    .opacity(automationEntered ? 0 : 1)
                    .allowsHitTesting(heroVisible && automation == nil)
                    .disabled(automation != nil)
                    .accessibilityHidden(automation != nil)
            }
            if let automation {
                automation.page(DetailAutomationPresentation(entered: automationEntered, segments: segments, close: closeAutomation))
                    .preference(key: InfoOverlayPresentedKey.self, value: true)
                    .onAppear {
                        withAnimation(DesignTokens.Motion.modalPresentation(reduceMotion: reduceMotion)) { automationEntered = true }
                    }
                    .onDisappear { automationEntered = false }
                    .zIndex(2)
            }
        }
        // No fill, so the window's canvas shows; the clear shape still takes the clicks that would
        // otherwise fall through to the hidden overview under the page.
        .background { Color.clear.contentShape(Rectangle()).allowsHitTesting(heroVisible) }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(reduceMotion ? DesignTokens.Motion.reducedMotionFade : DesignTokens.Motion.disclosure, value: section)
        .onAppear { setChromeVisible(!returning) }
        .onChange(of: returning) { _, returning in setChromeVisible(!returning) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: displayName))
    }

    @ViewBuilder
    private var workspace: some View {
        if section == .overlay {
            // Measured, not taken from the stage's size: the stage is sized by this page, so it would hold a shrinking window at its old height.
            GeometryReader { proxy in
                overlayCanvas(proxy.size)
            }
            .opacity(heroVisible ? 1 : 0)
        } else {
            wallpaperPreview
        }
    }

    @ViewBuilder
    private func optionsOverlay(mode: Binding<WallpaperOptionsPanelMode>, bottomLimit: CGFloat?, workspace: CGSize) -> some View {
        if !isEmpty {
            WallpaperOptionsPanel(mode: mode, bottomLimit: bottomLimit,
                                  largeRegion: (DetailPreviewSpace.workspace, CGRect(origin: .zero, size: workspace))) { width in
                inspector(width)
            }
            .opacity(chromeVisible ? 1 : 0)
        }
    }

    private var wallpaperPreview: some View {
        GeometryReader { workspace in
            ZStack(alignment: .topLeading) {
                Group {
                    if preview.showsAttempt {
                        VStack(spacing: 0) {
                            if let screen {
                                displayBar(screen)
                                    .padding([.horizontal, .top], 24)
                            }
                            wallpaperStatus()
                                .background(previewMeasurement)
                                .overlay { optionsOverlay(mode: $attemptOptionsPanel, bottomLimit: nil, workspace: workspace.size) }
                        }
                    } else {
                        VStack(spacing: 0) {
                            wallpaperStatus()
                            if isEmpty {
                                if let screen {
                                    EmptyDisplaySetup(screen: screen, chooseFile: actions.importFile,
                                                      applyWebSource: actions.applyWebSource,
                                                      chooseFromLibrary: actions.chooseFromLibrary,
                                                      browseWorkshop: actions.browseWorkshop) {
                                        displayBar(screen)
                                    }
                                    .background(previewMeasurement)
                                }
                            } else {
                                // Measured below the notices, so a banner shrinks the hero instead of covering it.
                                GeometryReader { proxy in
                                    let box = OverlayGeometry.aspectFit(
                                        logicalSize: screen.map { CGSize(width: max($0.frame.width, 1), height: max($0.frame.height, 1)) }
                                            ?? CGSize(width: 16, height: 9),
                                        in: CGRect(origin: .zero, size: CGSize(width: proxy.size.width,
                                                                               height: max(0, proxy.size.height - displayBarSpace)))
                                            .insetBy(dx: 24, dy: 24)
                                    )
                                    VStack(spacing: DesignTokens.EditDesk.Spacing.s12) {
                                        if let screen {
                                            displayBar(screen)
                                                .frame(width: box.width)
                                        }
                                        DetailHero(status: hero, image: heroImage, size: box.size, hud: {
                                            hud().onGeometryChange(for: CGFloat.self,
                                                                   of: { $0.frame(in: .named(DetailPreviewSpace.hero)).minY },
                                                                   action: { heroHUDTop = $0 })
                                        }, playback: actions.playback, webTransform: webTransform)
                                            .background(previewMeasurement)
                                            .overlay(alignment: .bottomTrailing) {
                                                GlassIconButton("camera.viewfinder", action: actions.recapture)
                                                    .help(Text("Recapture preview"))
                                                    .accessibilityLabel(Text("Recapture preview"))
                                                    .padding(12)
                                            }
                                            .coordinateSpace(name: DetailPreviewSpace.hero)
                                            .overlay { optionsOverlay(mode: $optionsPanel, bottomLimit: heroHUDTop, workspace: workspace.size) }
                                    }
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                                }
                            }
                        }
                    }
                }
                .opacity(heroVisible ? 1 : 0)
                .id(currentDisplayID)
                .transition(.detailSwitch(from: switchEdge, reduceMotion: reduceMotion))
            }
            .animation(.detailSwitch(reduceMotion: reduceMotion), value: currentDisplayID)
        }
        .coordinateSpace(name: DetailPreviewSpace.workspace)
        // Outside the per-display identity: rebuilt mid-swipe, it would count the rest of the gesture as a second step.
        .backgroundPreferenceValue(PageGuideAnchorKey.self) { anchors in
            GeometryReader { proxy in
                DetailSwipeNavigator(enabled: heroVisible && automation == nil,
                                     excluding: anchors[.optionsPanel].map { [proxy[$0]] } ?? [],
                                     navigate: actions.swipe)
            }
        }
    }

    private func displayBar(_ screen: Screen) -> some View {
        DisplayControlBar(screen: screen, reportFailure: actions.reportDisplayFailure)
    }

    private var displayBarSpace: CGFloat {
        screen == nil ? 0 : 40
    }

    private var currentDisplayID: CGDirectDisplayID? {
        tags.first(where: \.isCurrent)?.id
    }

    private var previewMeasurement: some View {
        GeometryReader { proxy in
            if let id = tags.first(where: \.isCurrent)?.id {
                Color.clear.preference(key: DetailPreviewFrameKey.self,
                                       value: [id: proxy.frame(in: .named(DetailPreviewSpace.name))])
            }
        }
    }

    private func setChromeVisible(_ visible: Bool) {
        withAnimation(DesignTokens.Motion.detailChrome(reduceMotion: reduceMotion)) { chromeVisible = visible }
    }

    private func closeAutomation() {
        withAnimation(DesignTokens.Motion.modalDismissal(reduceMotion: reduceMotion), completionCriteria: .logicallyComplete) {
            automationEntered = false
        } completion: {
            automation?.dismiss()
        }
    }
}

extension AnyTransition {
    /// The arriving display slides in from `edge` over the leaving one.
    static func detailSwitch(from edge: HorizontalEdge, reduceMotion: Bool) -> AnyTransition {
        guard !reduceMotion else { return .opacity }
        let offset = edge == .trailing ? DesignTokens.Spacing.xl : -DesignTokens.Spacing.xl
        // The leaving view keeps the transition it was built with, the previous edge, so it only fades.
        return .asymmetric(insertion: .opacity.combined(with: .offset(x: offset)), removal: .opacity)
    }
}

extension Animation {
    static func detailSwitch(reduceMotion: Bool) -> Animation {
        DesignTokens.Motion.navigationStep(reduceMotion: reduceMotion)
    }
}
