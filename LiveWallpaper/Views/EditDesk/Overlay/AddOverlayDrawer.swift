import LiveWallpaperCore
import SwiftUI

/// A tile drag as the workspace sees it. Points are in `OverlayWorkspace.dragSpace`.
enum OverlayAddDragPhase: Equatable {
    case began(OverlayAddItem, MonitorWidgetSize?, CGPoint)
    case moved(CGPoint)
    case ended(CGPoint)
}

struct AddOverlayDrawer: View {
    let session: OverlayEditorSession
    @Binding var boardFull: Bool
    let open: () -> Void

    @ObservedObject private var interaction: InteractionModel
    @State private var hovered = false

    static let gripHeight: CGFloat = 14
    static let rim = DesignTokens.Spacing.xs
    static let height = gripHeight + OverlayWorkspaceLayout.drawerCollapsedHeight + rim

    init(session: OverlayEditorSession, boardFull: Binding<Bool>, open: @escaping () -> Void) {
        self.session = session
        _boardFull = boardFull
        self.open = open
        interaction = session.interaction
    }

    var body: some View {
        VStack(spacing: 0) {
            OverlayLibraryGrip(height: Self.gripHeight) { pulled in
                if pulled < -OverlayLibraryGrip.pullDistance {
                    open()
                }
            }
            HStack(spacing: DesignTokens.EditDesk.Spacing.s12) {
                Button(action: open) {
                    Label("Add Overlay", systemImage: "plus")
                        .font(DesignTokens.EditDesk.Typography.body)
                        .foregroundStyle(DesignTokens.EditDesk.Colors.textPrimary)
                        .lineLimit(1)
                        .padding(.horizontal, DesignTokens.EditDesk.Spacing.s12)
                        .frame(height: OverlayWorkspaceLayout.drawerCollapsedHeight)
                        .background(Capsule().fill(hovered ? DesignTokens.EditDesk.Colors.fillSelectedChip : Color.clear))
                        .adaptiveGlassSurface(.capsule, interactive: true)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .onHover { hovered = $0 }
                .accessibilityLabel(Text("Add Overlay"))
                if let warning {
                    Text(warning)
                        .font(DesignTokens.EditDesk.Typography.footnote)
                        .foregroundStyle(DesignTokens.EditDesk.Colors.warning)
                        .lineLimit(2)
                }
            }
        }
        .padding(.bottom, Self.rim)
        .frame(maxWidth: .infinity)
        .frame(height: Self.height)
        .onChange(of: interaction.placements) { boardFull = false }
        .pageGuideTarget(.overlayAdd)
        .onChange(of: session.identity) { boardFull = false }
    }

    private var warning: LocalizedStringKey? {
        let noRoomHere = if case .noRoom? = session.addDrop { true } else { session.addDropRejected }
        if noRoomHere {
            return "Not enough space. Drop it in an empty area."
        }
        return boardFull ? "No room for another widget. Remove a widget or make one smaller, then try again." : nil
    }
}

struct OverlayLibraryGrip: View {
    let height: CGFloat
    let pulled: (CGFloat) -> Void

    static let pullDistance: CGFloat = 12

    var body: some View {
        Capsule()
            .fill(DesignTokens.EditDesk.Colors.textSecondary)
            .frame(width: 36, height: 5)
            .frame(width: 120, height: height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 4).onEnded { pulled($0.translation.height) })
            .accessibilityHidden(true)
    }
}

struct AddOverlayTileFace: View {
    let item: OverlayAddItem
    let onCanvas: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: DesignTokens.EditDesk.Corner.gridCard, style: .continuous)
        VStack(spacing: DesignTokens.Spacing.xs) {
            Image(systemName: Self.icon(item))
                .font(DesignTokens.EditDesk.Typography.stageTitle)
                .foregroundStyle(DesignTokens.EditDesk.Colors.textPrimary)
            Text(verbatim: Self.name(item))
                .font(DesignTokens.EditDesk.Typography.footnote)
                .foregroundStyle(DesignTokens.EditDesk.Colors.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(shape.fill(DesignTokens.EditDesk.Colors.fillShell))
        .overlay(shape.strokeBorder(DesignTokens.EditDesk.Colors.strokeRegular, lineWidth: 1))
        .overlay(alignment: .topTrailing) {
            if onCanvas {
                Image(systemName: "checkmark.circle.fill")
                    .font(DesignTokens.EditDesk.Typography.footnote)
                    .foregroundStyle(DesignTokens.EditDesk.Colors.success)
                    .padding(DesignTokens.Spacing.xs)
                    .accessibilityHidden(true)
            }
        }
        .contentShape(Rectangle())
    }

    static func name(_ item: OverlayAddItem) -> String {
        switch item {
        case let .widget(kind): WidgetFactory.displayName(kind)
        case .music: String(localized: "Music", bundle: .appLanguage)
        case .clock: String(localized: "Clock", bundle: .appLanguage)
        }
    }

    static func icon(_ item: OverlayAddItem) -> String {
        switch item {
        case let .widget(kind): WidgetFactory.icon(kind)
        case .music: "music.note"
        case .clock: "clock"
        }
    }
}
