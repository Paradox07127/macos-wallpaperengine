import CoreGraphics
import XCTest
@testable import LiveWallpaper
import LiveWallpaperCore

final class BoardLayoutEngineTests: XCTestCase {
    private let boardSize = CGSize(width: 1600, height: 1000)

    private func makeGeometry() -> MonitorBoardGeometry {
        MonitorBoardGeometry(boardSize: boardSize)
    }

    private func item(_ id: UUID, _ rect: CGRect) -> MonitorBoardItem {
        MonitorBoardItem(id: id, rect: rect)
    }

    private func fillBoard(
        _ geometry: MonitorBoardGeometry, kind: MonitorWidgetKind, size: MonitorWidgetSize
    ) -> [MonitorBoardItem] {
        let fp = geometry.pixelSize(for: kind, size: size)
        var items: [MonitorBoardItem] = []
        var y: CGFloat = 0
        while y + fp.height <= geometry.boardSize.height + 0.5 {
            var x: CGFloat = 0
            while x + fp.width <= geometry.boardSize.width + 0.5 {
                items.append(item(UUID(), CGRect(x: x, y: y, width: fp.width, height: fp.height)))
                x += fp.width
            }
            y += fp.height
        }
        return items
    }

    func testClampPinsFootprintOnBoardAtEdges() {
        let g = makeGeometry()
        let footprint = g.pixelSize(for: .cpu, size: .medium)

        let clamped = g.clampOrigin(CGPoint(x: 99999, y: 99999), footprint: footprint)
        XCTAssertEqual(clamped.x, boardSize.width - footprint.width, accuracy: 0.01)
        XCTAssertEqual(clamped.y, boardSize.height - footprint.height, accuracy: 0.01)

        let clampedLow = g.clampOrigin(CGPoint(x: -500, y: -500), footprint: footprint)
        XCTAssertEqual(clampedLow.x, 0, accuracy: 0.01)
        XCTAssertEqual(clampedLow.y, 0, accuracy: 0.01)

        XCTAssertTrue(LayoutEngine.isLegal(
            rect: CGRect(origin: clamped, size: footprint),
            geometry: g, items: [], ignoring: nil
        ))
    }

    func testBottomDockIsExcludedFromThePlaceableArea() {
        let g = MonitorBoardGeometry(
            boardSize: boardSize, safeArea: MonitorSafeAreaInsets(top: 0.05, bottom: 0.1)
        )
        let footprint = g.pixelSize(for: .memory, size: .small)
        XCTAssertEqual(g.safeRect.maxY, 900, accuracy: 0.001)

        let clamped = g.clampOrigin(CGPoint(x: 200, y: 99999), footprint: footprint)
        XCTAssertEqual(clamped.y, 900 - footprint.height, accuracy: 0.001)

        let intruding = CGRect(
            origin: CGPoint(x: 200, y: 900 - footprint.height + 20), size: footprint
        )
        XCTAssertFalse(LayoutEngine.isLegal(rect: intruding, geometry: g, items: [], ignoring: nil))
    }

    func testSnapOffersTheDockEdgeRatherThanTheScreenEdge() {
        let g = MonitorBoardGeometry(
            boardSize: boardSize, safeArea: MonitorSafeAreaInsets(leading: 0.05, bottom: 0.1)
        )
        let footprint = g.pixelSize(for: .memory, size: .small)

        let nearLeft = LayoutEngine.snap(
            freeOrigin: CGPoint(x: 86, y: 400), footprint: footprint,
            geometry: g, items: [], ignoring: nil
        )
        XCTAssertTrue(nearLeft.snappedX)
        XCTAssertEqual(nearLeft.origin.x, 80, accuracy: 0.001)

        let nearBottom = LayoutEngine.snap(
            freeOrigin: CGPoint(x: 400, y: 900 - footprint.height - 6), footprint: footprint,
            geometry: g, items: [], ignoring: nil
        )
        XCTAssertTrue(nearBottom.snappedY)
        XCTAssertEqual(nearBottom.origin.y, 900 - footprint.height, accuracy: 0.001)
    }

    func testSafeAreaScalesWithTheBoardSoPreviewAndDesktopCorrespond() {
        let insets = MonitorSafeAreaInsets(top: 0.05, leading: 0.04, bottom: 0.1, trailing: 0.02)
        let desktop = MonitorBoardGeometry(boardSize: CGSize(width: 1512, height: 982), safeArea: insets)
        let scaled = MonitorBoardGeometry(boardSize: CGSize(width: 756, height: 491), safeArea: insets)
        XCTAssertEqual(scaled.safeRect.minX, desktop.safeRect.minX / 2, accuracy: 0.001)
        XCTAssertEqual(scaled.safeRect.minY, desktop.safeRect.minY / 2, accuracy: 0.001)
        XCTAssertEqual(scaled.safeRect.width, desktop.safeRect.width / 2, accuracy: 0.001)
        XCTAssertEqual(scaled.safeRect.height, desktop.safeRect.height / 2, accuracy: 0.001)

        // Portrait: the fractions are per-axis, so rotating the display must not
        // leak the width inset into the height.
        let portrait = MonitorBoardGeometry(boardSize: CGSize(width: 982, height: 1512), safeArea: insets)
        XCTAssertEqual(portrait.safeRect.minY, 1512 * 0.05, accuracy: 0.001)
        XCTAssertEqual(portrait.safeRect.minX, 982 * 0.04, accuracy: 0.001)
    }

    func testInsetsThatSwallowTheDisplayFallBackToTheWholeBoard() {
        let g = MonitorBoardGeometry(
            boardSize: boardSize, safeArea: MonitorSafeAreaInsets(top: 0.6, bottom: 0.6)
        )
        XCTAssertEqual(g.safeRect, CGRect(origin: .zero, size: boardSize))

        // Non-finite is "unknown", which means no inset; a finite overshoot is
        // still a real edge and clamps to the whole axis.
        let garbage = MonitorSafeAreaInsets(top: .nan, leading: -3, bottom: .infinity, trailing: 9)
        XCTAssertEqual(garbage, MonitorSafeAreaInsets(top: 0, leading: 0, bottom: 0, trailing: 1))
    }

    func testSnapPicksNearestBoardEdgeWithinThreshold() {
        let g = makeGeometry()
        let footprint = g.pixelSize(for: .memory, size: .small)
        let free = CGPoint(x: 6, y: 400)
        let result = LayoutEngine.snap(
            freeOrigin: free, footprint: footprint, geometry: g, items: [], ignoring: nil
        )
        XCTAssertTrue(result.snappedX)
        XCTAssertEqual(result.origin.x, 0, accuracy: 0.001)
        XCTAssertEqual(result.guideX?.position, 0)
        XCTAssertNil(result.guideX?.partner)
    }

    func testResolveFindsAdjacentFreeSlotInCrowdedBoard() throws {
        let g = makeGeometry()
        let footprint = g.pixelSize(for: .memory, size: .small)
        let occupantID = UUID()
        let occupant = CGRect(origin: g.clampOrigin(CGPoint(x: 400, y: 400), footprint: footprint), size: footprint)
        let items = [item(occupantID, occupant)]

        let resolved = LayoutEngine.resolve(
            origin: occupant.origin, footprint: footprint, geometry: g,
            items: items, ignoring: nil, maxDisplacement: 1e9
        )
        let resolvedPoint = try XCTUnwrap(resolved)
        let rect = CGRect(origin: resolvedPoint, size: footprint)
        XCTAssertTrue(LayoutEngine.isLegal(rect: rect, geometry: g, items: items, ignoring: nil))
        XCTAssertFalse(LayoutEngine.conflicts(rect, occupant))
        let dx = abs(resolvedPoint.x - occupant.origin.x)
        let dy = abs(resolvedPoint.y - occupant.origin.y)
        XCTAssertTrue(
            abs(dx - footprint.width) < 1.0 || abs(dy - footprint.height) < 1.0,
            "expected a flush one-footprint shift on x or y, got dx=\(dx) dy=\(dy)"
        )
    }

    func testLandSpringsBackWhenNoLegalSpotNearby() {
        let probe = MonitorBoardGeometry(boardSize: CGSize(width: 1600, height: 1000))
        let sfp = probe.pixelSize(for: .memory, size: .small)
        let exactBoard = CGSize(width: sfp.width * 6, height: sfp.height * 2)
        let g = MonitorBoardGeometry(boardSize: exactBoard)
        let items = fillBoard(g, kind: .memory, size: .small)
        let fp = g.pixelSize(for: .memory, size: .small)
        let target = CGPoint(x: exactBoard.width / 2 - fp.width / 2, y: exactBoard.height / 2 - fp.height / 2)
        let landed = LayoutEngine.land(
            freeOrigin: target, snappedOrigin: target,
            footprint: fp, geometry: g, items: items, ignoring: nil
        )
        XCTAssertNil(landed)
    }

    func testSizeToggleRejectsWhenNoRoomForLargerFootprint() {
        let g0 = MonitorBoardGeometry(boardSize: CGSize(width: 480, height: 900))
        let small0 = g0.pixelSize(for: .cpu, size: .small)
        let cols = 2, rowsCount = 4
        let tightBoard = CGSize(width: small0.width * CGFloat(cols), height: small0.height * CGFloat(rowsCount))
        let g = MonitorBoardGeometry(boardSize: tightBoard)
        let medium = g.pixelSize(for: .cpu, size: .medium)
        let items = fillBoard(g, kind: .cpu, size: .small)
        let anchor = items.first!.rect.origin
        let refit = LayoutEngine.refitForSizeChange(
            anchor: anchor, newFootprint: medium, geometry: g,
            items: items, ignoring: items.first!.id
        )
        XCTAssertNil(refit)
    }

    func testDefaultSystemPlacementsLegalizeWithoutOverlap() throws {
        let g = makeGeometry()
        let placements = MonitorBoardConfiguration.defaultSystemPlacements()
        var items: [MonitorBoardItem] = []
        for placement in placements {
            let footprint = g.pixelSize(for: placement.kind, size: placement.size)
            let origin = LayoutEngine.pixelOrigin(
                normalized: CGPoint(x: placement.x, y: placement.y), boardSize: boardSize
            )
            let resolved = try XCTUnwrap(
                LayoutEngine.resolve(
                    origin: origin, footprint: footprint, geometry: g,
                    items: items, ignoring: nil, maxDisplacement: .greatestFiniteMagnitude
                ),
                "default placement \(placement.kind) should legalize onto the board"
            )
            items.append(item(placement.id, CGRect(origin: resolved, size: footprint)))
        }
        for i in 0..<items.count {
            for j in (i + 1)..<items.count {
                XCTAssertFalse(
                    LayoutEngine.conflicts(items[i].rect, items[j].rect),
                    "legalized default placements \(i) and \(j) overlap"
                )
            }
        }
    }
}
