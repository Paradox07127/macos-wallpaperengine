import CoreGraphics
import Foundation
import LiveWallpaperCore

/// What a layer row stands for. Board widgets carry their kind; the others are singletons.
enum OverlayLayerKind: Equatable {
    case board
    case widget(MonitorWidgetKind)
    case clock
    case music
    case effect
}

/// The trailing control of a layer row. A board widget's row removes it; its shown/hidden switch sits beside this.
enum OverlayLayerAction: Equatable {
    case remove
    case toggle(isOn: Bool)
}

struct OverlayLayerRow: Identifiable, Equatable {
    let selection: OverlaySelection
    let kind: OverlayLayerKind
    let action: OverlayLayerAction

    var id: OverlaySelection {
        selection
    }
}

enum OverlayAddItem: Identifiable, Equatable {
    case widget(MonitorWidgetKind)
    case music
    case clock

    var id: String {
        switch self {
        case let .widget(kind): "widget.\(kind.rawValue)"
        case .music: "music"
        case .clock: "clock"
        }
    }
}

/// Which editor the selected object gets. `empty` is the "no selection" placeholder.
enum OverlayInspectorContent: Equatable {
    case board
    case widget(UUID)
    case music
    case clock
    case effect
    case empty
}

enum OverlayLayerList {
    static func rows(
        placements: [MonitorWidgetPlacement], boardEnabled: Bool, clockEnabled: Bool, musicEnabled: Bool,
        effectEnabled: Bool, selection: OverlaySelection?
    ) -> [OverlayLayerRow] {
        let clock = OverlayLayerRow(selection: .clock, kind: .clock, action: .toggle(isOn: clockEnabled))
        #if MAS_BUILD
        let singletons = [clock]
        #else
        let singletons = [clock, OverlayLayerRow(selection: .music, kind: .music, action: .toggle(isOn: musicEnabled))]
        #endif
        return [OverlayLayerRow(selection: .board, kind: .board, action: .toggle(isOn: boardEnabled))]
            + placements.filter(\.kind.isAvailableInEdition).map {
                OverlayLayerRow(selection: .widget($0.id), kind: .widget($0.kind), action: .remove)
            }
            // Disabled singleton layers are available in the add strip, rather than empty rows.
            + singletons.filter { $0.action == .toggle(isOn: true) || $0.selection == selection }
            + [OverlayLayerRow(selection: .effect, kind: .effect, action: .toggle(isOn: effectEnabled))]
    }

    static func layerCount(_ rows: [OverlayLayerRow]) -> Int {
        rows.count { $0.kind != .board && ($0.kind != .effect || $0.action == .toggle(isOn: true)) }
    }

    #if MAS_BUILD
    static let addItems: [OverlayAddItem] = MonitorWidgetKind.addableCases.map(OverlayAddItem.widget) + [.clock]
    #else
    static let addItems: [OverlayAddItem] =
        MonitorWidgetKind.addableCases.map(OverlayAddItem.widget) + [.music, .clock]
    #endif

    /// Singletons that are already on get a mark on their tile; widgets can be added any number of times.
    static func isOnCanvas(_ item: OverlayAddItem, musicEnabled: Bool, clockEnabled: Bool) -> Bool {
        switch item {
        case .widget: false
        case .music: musicEnabled
        case .clock: clockEnabled
        }
    }

    static func inspectorContent(for selection: OverlaySelection?) -> OverlayInspectorContent {
        switch selection {
        case .board: .board
        case let .widget(id): .widget(id)
        case .music: .music
        case .clock: .clock
        case .effect: .effect
        case nil: .empty
        }
    }
}

enum OverlayWorkspaceLayout {
    static let rowHeight: CGFloat = 30
    static let drawerCollapsedHeight: CGFloat = 30
    /// A floating panel's title row, which is all of it while collapsed.
    static let panelTitleHeight: CGFloat = 38
    /// The strip above the canvas: a panel title row with the canvas inset above and below it.
    static let topBarHeight = panelTitleHeight + 2 * OverlayGeometry.canvasInset
}
