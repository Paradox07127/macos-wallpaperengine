#if DEBUG
import Foundation
import LiveWallpaperCore

@MainActor
extension QAControlPlane {
    func overlayAddWidget(_ arguments: [String: Any]) throws -> Any {
        try QALibraryCatalog.validateKeys(arguments, allowed: ["screenID", "kind", "size", "x", "y", "options"])
        let screen = try resolveScreen(arguments)
        guard let manager = screenManager, !manager.isTerminating else { throw QAError.message("ScreenManager unavailable") }
        guard let kindName = try QALibraryCatalog.optionalString(arguments["kind"], key: "kind"),
              let kind = MonitorWidgetKind(rawValue: kindName), MonitorWidgetKind.addableCases.contains(kind) else {
            throw QAError.message("Rejected kind: use one of \(MonitorWidgetKind.addableCases.map(\.rawValue))")
        }
        let size = try QALibraryCatalog.optionalString(arguments["size"], key: "size").map {
            guard let size = MonitorWidgetSize(rawValue: $0), kind.allowedSizes.contains(size) else {
                throw QAError.message("Rejected size: use one of \(kind.allowedSizes.map(\.rawValue))")
            }
            return size
        } ?? InteractionModel.defaultSize(for: kind)
        let position = try ["x", "y"].map { key in
            guard let value = arguments[key] as? Double, (0 ... 1).contains(value) else {
                throw QAError.message("Rejected \(key): a number from 0 to 1")
            }
            return value
        }
        var options: [String: MonitorWidgetOptionValue] = [:]
        for (key, value) in arguments["options"] as? [String: String] ?? [:] {
            options[key] = .string(value)
        }
        var overlay = manager.monitorOverlay(for: screen)
        let placement = MonitorWidgetPlacement(kind: kind, size: size, x: position[0], y: position[1], options: options)
        overlay.enabled = true
        overlay.board.widgets.append(placement)
        manager.setMonitorOverlay(overlay, for: screen)
        return ["widgetID": placement.id.uuidString, "screenID": screen.id, "widgetCount": overlay.board.widgets.count]
    }

    func overlayRemoveWidgets(_ arguments: [String: Any]) throws -> Any {
        try QALibraryCatalog.validateKeys(arguments, allowed: ["screenID", "kind"])
        let screen = try resolveScreen(arguments)
        guard let manager = screenManager, !manager.isTerminating else { throw QAError.message("ScreenManager unavailable") }
        guard let kindName = try QALibraryCatalog.optionalString(arguments["kind"], key: "kind"),
              let kind = MonitorWidgetKind(rawValue: kindName) else {
            throw QAError.message("Rejected kind: use one of \(MonitorWidgetKind.allCases.map(\.rawValue))")
        }
        var overlay = manager.monitorOverlay(for: screen)
        let before = overlay.board.widgets.count
        overlay.board.widgets.removeAll { $0.kind == kind }
        manager.setMonitorOverlay(overlay, for: screen)
        return ["removed": before - overlay.board.widgets.count, "widgetCount": overlay.board.widgets.count]
    }

    static var overlayToolDescriptions: [[String: Any]] {
        [
            ["name": "overlay.addWidget", "description": "Turn on a display's Monitor overlay and append one widget through ScreenManager.setMonitorOverlay. Take screen.checkpoint first to put the overlay back.",
             "inputSchema": ["type": "object", "properties": [
                 "screenID": ["type": "integer", "minimum": 0, "maximum": UInt32.max],
                 "kind": ["type": "string"], "size": ["type": "string", "enum": ["s", "m", "l"]],
                 "x": ["type": "number", "minimum": 0, "maximum": 1], "y": ["type": "number", "minimum": 0, "maximum": 1],
                 "options": ["type": "object", "additionalProperties": ["type": "string"]],
             ], "required": ["screenID", "kind", "x", "y"], "additionalProperties": false]],
            ["name": "overlay.removeWidgets", "description": "Remove every widget of one kind from a display's Monitor overlay through ScreenManager.setMonitorOverlay.",
             "inputSchema": ["type": "object", "properties": [
                 "screenID": ["type": "integer", "minimum": 0, "maximum": UInt32.max], "kind": ["type": "string"],
             ], "required": ["screenID", "kind"], "additionalProperties": false]],
        ]
    }
}
#endif
