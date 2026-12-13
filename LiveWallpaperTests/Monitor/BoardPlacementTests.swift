import CoreGraphics
import Foundation
@testable import LiveWallpaper
@testable import LiveWallpaperCore
import Testing

@Suite("Monitor board placement and accessibility characterization")
struct MonitorBoardPlacementAccessibilityCharacterizationTests {
    private let boardSize = CGSize(width: 1600, height: 1000)

    @Test("drag updates one placement in place without changing identity or order")
    @MainActor
    func dragPreservesIdentityAndArrayOrder() throws {
        let movedID = try #require(UUID(uuidString: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA"))
        let siblingID = try #require(UUID(uuidString: "BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB"))
        let moved = MonitorWidgetPlacement(
            id: movedID,
            kind: .cpu,
            size: .medium,
            x: 0.10,
            y: 0.10,
            options: ["fixture": .string("preserved")]
        )
        let sibling = MonitorWidgetPlacement(
            id: siblingID,
            kind: .memory,
            size: .small,
            x: 0.75,
            y: 0.10
        )
        let model = makeModel(placements: [moved, sibling])
        var emissions: [MonitorBoardConfiguration] = []
        model.onConfigurationEdited = { emissions.append($0) }

        model.beginDrag(movedID, grabOffset: .zero)
        model.updateDrag(pointInBoard: CGPoint(x: 720, y: 600), bypassSnap: true)
        model.endDrag(bypassSnap: true)

        #expect(model.placements.map(\.id) == [movedID, siblingID])
        let landed = try #require(model.placements.first)
        #expect(landed.id == moved.id)
        #expect(landed.kind == moved.kind)
        #expect(landed.size == moved.size)
        #expect(landed.options == moved.options)
        #expect(isApproximatelyEqual(landed.x, 0.45))
        #expect(isApproximatelyEqual(landed.y, 0.60))
        #expect(model.placements[1] == sibling)
        #expect(emissions.count == 1)
        #expect(emissions.first?.widgets == model.placements)
    }

    @Test("targeted accessibility move is edit-gated and does not change selection")
    @MainActor
    func targetedAccessibilityMoveUsesItsPlacementID() throws {
        let selectedID = try #require(UUID(uuidString: "A1111111-1111-1111-1111-111111111111"))
        let targetID = try #require(UUID(uuidString: "B2222222-2222-2222-2222-222222222222"))
        let selected = MonitorWidgetPlacement(
            id: selectedID, kind: .cpu, size: .small, x: 0.10, y: 0.20
        )
        let target = MonitorWidgetPlacement(
            id: targetID, kind: .memory, size: .small, x: 0.50, y: 0.20
        )
        let model = makeModel(placements: [selected, target])
        model.selectedID = selectedID
        var emissions = 0
        model.onConfigurationEdited = { _ in emissions += 1 }

        #expect(model.moveWidget(id: targetID, direction: .right, distance: 25))
        #expect(model.selectedID == selectedID)
        #expect(model.placements[0] == selected)
        #expect(isApproximatelyEqual(model.placements[1].x, target.x + 25 / boardSize.width))
        #expect(emissions == 1)

        model.setEditing(false)
        #expect(!model.moveWidget(id: targetID, direction: .right, distance: 25))
        #expect(model.selectedID == nil)
        #expect(isApproximatelyEqual(model.placements[1].x, target.x + 25 / boardSize.width))
        #expect(emissions == 1)
    }

    @Test("a widget added while a Dock is on screen lands clear of it")
    @MainActor
    func addedWidgetAvoidsTheDock() throws {
        let model = makeModel(placements: [])
        // A tall Dock strip: first fit aims below the middle of the usable area,
        // so anything less would land clear of it by luck rather than by rule.
        model.safeArea = MonitorSafeAreaInsets(top: 0.04, leading: 0.06, bottom: 0.5)
        #expect(model.addWidget(kind: .cpu))

        let placement = try #require(model.placements.first)
        let footprint = model.geometry.pixelSize(for: placement.kind, size: placement.size)
        let origin = model.pixelOrigin(for: placement)
        let safe = model.geometry.safeRect
        #expect(origin.x >= safe.minX - 0.5)
        #expect(origin.y >= safe.minY - 0.5)
        #expect(origin.x + footprint.width <= safe.maxX + 0.5)
        #expect(origin.y + footprint.height <= safe.maxY + 0.5)
    }

    @Test("a widget can't be added at a size its kind doesn't offer")
    @MainActor
    func addingRejectsDisallowedSizes() {
        let model = makeModel(placements: [])
        #expect(!model.addWidget(kind: .power, size: .large))
        #expect(!model.addWidget(kind: .processes, size: .small, at: CGPoint(x: 400, y: 300)))
        #expect(model.placements.isEmpty)
    }

    @Test("laying out a board stored under the Dock emits no configuration edit")
    @MainActor
    func drawingDoesNotWriteBackTheClamp() throws {
        let id = try #require(UUID(uuidString: "EEEEEEEE-EEEE-EEEE-EEEE-EEEEEEEEEEEE"))
        let stored = MonitorWidgetPlacement(id: id, kind: .cpu, size: .small, x: 0.1, y: 0.95)
        let model = makeModel(placements: [stored])
        model.safeArea = MonitorSafeAreaInsets(bottom: 0.2)
        var emissions = 0
        model.onConfigurationEdited = { _ in emissions += 1 }

        let geometry = model.geometry
        let footprint = geometry.pixelSize(for: stored.kind, size: stored.size)
        let drawn = geometry.clampOrigin(model.pixelOrigin(for: stored), footprint: footprint)

        #expect(drawn.y + footprint.height <= geometry.safeRect.maxY + 0.5)
        #expect(emissions == 0)
        #expect(model.placements.first?.y == stored.y)
    }

    @MainActor
    private func makeModel(
        placements: [MonitorWidgetPlacement]
    ) -> InteractionModel {
        let model = InteractionModel(
            configuration: MonitorBoardConfiguration(
                widgets: placements,
                refreshHz: 1.5,
                mouseInteractionEnabled: true,
                reduceMotionOverride: false
            )
        )
        model.boardSize = boardSize
        model.setEditing(true)
        return model
    }

    private func isApproximatelyEqual(
        _ lhs: Double,
        _ rhs: Double,
        tolerance: Double = 1e-9
    ) -> Bool {
        abs(lhs - rhs) <= tolerance
    }

}
