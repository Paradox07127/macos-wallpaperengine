import LiveWallpaperCore
import SwiftUI

struct ObjectInspector: View {
    let session: OverlayEditorSession
    let screen: Screen
    let screenManager: ScreenManager
    let placements: [MonitorWidgetPlacement]
    let width: CGFloat
    /// Copies one top-level layer's kind to the other displays, given its name; nil offers no copy.
    var copyLayer: ((OverlayKind, String) -> Void)?

    static func title(for selection: OverlaySelection?, placements: [MonitorWidgetPlacement]) -> String? {
        switch OverlayLayerList.inspectorContent(for: selection) {
        case .board: String(localized: "Widgets", bundle: .appLanguage)
        case let .widget(id): placements.first { $0.id == id }.map { WidgetFactory.displayName($0.kind) }
        // The App Store edition's inspector has no music panel to title.
        #if MAS_BUILD
        case .music: nil
        #else
        case .music: String(localized: "Music", bundle: .appLanguage)
        #endif
        case .clock: String(localized: "Clock", bundle: .appLanguage)
        case .effect: String(localized: "Effect Layer", bundle: .appLanguage)
        case .empty: nil
        }
    }

    /// The wallpaper inspector's inset, so both columns start their groups on the same edge.
    private var padding: CGFloat {
        DesignTokens.Inspector.horizontalPadding(for: width)
    }

    var body: some View {
        switch OverlayLayerList.inspectorContent(for: session.selection) {
        case .board:
            scrolling {
                MonitorOverlaySection(screen: screen, screenManager: screenManager, editBoard: session.editBoard)
            }
        case let .widget(id):
            if let placement = placements.first(where: { $0.id == id }) {
                scrolling {
                    VStack(spacing: DesignTokens.Spacing.md) {
                        #if !MAS_BUILD
                        if placement.kind == .fleet {
                            AgentFolderAccessSection()
                        }
                        #endif
                        WidgetSettingsPopover(
                            placement: placement,
                            onUpdate: { session.interaction.updateWidget($0) },
                            onRemove: { session.removeWidget(id: id) },
                            embedded: true
                        )
                    }
                }
            }
        case .clock:
            scrolling {
                ClockOverlaySection(screen: screen, screenManager: screenManager)
            }
        case .effect:
            EffectLayerSettings(session: session, screen: screen, screenManager: screenManager, width: width, copyLayer: copyLayer)
        #if MAS_BUILD
        case .music, .empty:
            EmptyView()
        #else
        case .music:
            scrolling {
                MusicOverlaySection(screen: screen, screenManager: screenManager)
            }
        case .empty:
            EmptyView()
        #endif
        }
    }

    /// Same insets as `OverlaysInspectorPanel`'s own scroll view.
    private func scrolling(@ViewBuilder _ builder: () -> some View) -> some View {
        ScrollView {
            builder()
                .padding(.horizontal, padding)
                .padding(.vertical, DesignTokens.Spacing.md)
        }
    }
}

private struct EffectLayerSettings: View {
    let session: OverlayEditorSession
    let screen: Screen
    let screenManager: ScreenManager
    let width: CGFloat
    let copyLayer: ((OverlayKind, String) -> Void)?

    /// `OverlaysInspectorPanel` edits a draft in place; the session's copy is read-only here, so
    /// the panel gets a local mirror that is reseeded whenever the applied configuration changes.
    @State private var draft = DraftState.default

    var body: some View {
        OverlaysInspectorPanel(
            screen: screen,
            draft: $draft,
            screenManager: screenManager,
            inspectorPanelWidth: width,
            onParticleEffectChange: { effect in write { screenManager.updateParticleEffect(effect, for: screen) } },
            onParticleDensityChange: { density in write { screenManager.updateParticleDensity(density, for: screen) } },
            onWeatherReactiveChange: { on in write { screenManager.setWeatherReactive(on, for: screen) } },
            onWeatherWindChange: { on in write { screenManager.setWeatherWind(on, for: screen) } },
            onWeatherIntensityChange: { on in write { screenManager.setWeatherIntensity(on, for: screen) } }
        )
        .contextMenu {
            if let copyLayer {
                Button("Copy to Other Displays") { copyLayer(.weather, String(localized: "Effect Layer", bundle: .appLanguage)) }
                    .disabled(screenManager.screens.count < 2)
            }
        }
        .onAppear { draft = session.draft }
        .onChange(of: session.draft) { draft = session.draft }
    }

    /// The title row's switch reads the session's own copy of the applied configuration, which only the
    /// session can refresh; without this the switch lags the settings by one edit.
    private func write(_ apply: () -> Void) {
        apply()
        session.refreshAppliedConfiguration()
    }
}
