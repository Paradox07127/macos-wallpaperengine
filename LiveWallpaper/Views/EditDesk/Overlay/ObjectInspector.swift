import LiveWallpaperCore
import SwiftUI

struct ObjectInspector: View {
    let session: OverlayEditorSession
    let screen: Screen
    let screenManager: ScreenManager
    let placements: [MonitorWidgetPlacement]
    let width: CGFloat

    static func title(for selection: OverlaySelection?, placements: [MonitorWidgetPlacement]) -> String? {
        switch OverlayLayerList.inspectorContent(for: selection) {
        case .board: String(localized: "Widgets", bundle: .appLanguage)
        case let .widget(id): placements.first { $0.id == id }.map { WidgetFactory.displayName($0.kind) }
        case .music: String(localized: "Music", bundle: .appLanguage)
        case .clock: String(localized: "Clock", bundle: .appLanguage)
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
                        Button(role: .destructive) {
                            session.removeWidget(id: id)
                        } label: {
                            Label("Remove", systemImage: "trash")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .tint(DesignTokens.Colors.Status.danger)
                        .help(Text("Remove"))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        case .clock:
            scrolling {
                ClockOverlaySection(screen: screen, screenManager: screenManager)
            }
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
