import Foundation
import Testing
@testable import LiveWallpaperCore

@Suite("MonitorBoardConfiguration")
struct MonitorBoardConfigurationTests {
    // MARK: - Encode/decode round-trip

    @Test("Round-trip preserves all fields including every option value case")
    func roundTripAllOptionCases() throws {
        var config = MonitorBoardConfiguration()
        config.schemaVersion = MonitorBoardConfiguration.currentSchemaVersion // avoid the v2→v3 migration path
        config.refreshHz = 0.75
        config.mouseInteractionEnabled = true
        config.reduceMotionOverride = true
        config.widgets = [
            MonitorWidgetPlacement(
                kind: .cpu,
                size: .small,
                x: 0.25,
                y: 0.5,
                options: [
                    "showGraph": .bool(true),
                    "smoothing": .number(0.42),
                    "label": .string("CPU"),
                    "cores": .stringList(["0", "1", "2", "3"]),
                ]
            ),
            MonitorWidgetPlacement(kind: .fleet, size: .medium, x: 0.1, y: 0.2),
        ]

        let data = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(MonitorBoardConfiguration.self, from: data)

        #expect(decoded == config)
    }

    // MARK: - Lossy placement decode

    @Test("Lossy decode keeps valid placements in order and drops bad ones")
    func lossyDecodeDropsInvalidPlacements() throws {
        let json = """
        {
          "schemaVersion": 2,
          "widgets": [
            { "id": "00000000-0000-0000-0000-000000000001", "kind": "cpu", "size": "m", "x": 0.1, "y": 0.1, "options": {} },
            { "id": "00000000-0000-0000-0000-000000000002", "kind": "notAKind", "size": "m", "x": 0.2, "y": 0.2, "options": {} },
            "this is not an object at all",
            { "id": "00000000-0000-0000-0000-000000000003", "kind": "memory", "size": "s", "x": 0.3, "y": 0.3, "options": {} }
          ],
          "refreshHz": 1.0,
          "mouseInteractionEnabled": false
        }
        """.data(using: .utf8)!

        let decoded = try JSONDecoder().decode(MonitorBoardConfiguration.self, from: json)

        #expect(decoded.widgets.map(\.kind) == [.cpu, .memory])
        #expect(decoded.widgets.map { $0.id.uuidString } == [
            "00000000-0000-0000-0000-000000000001".uppercased(),
            "00000000-0000-0000-0000-000000000003".uppercased(),
        ])
    }

    @Test("A placement with an unrecognized size string is dropped, like an unrecognized kind")
    func unknownSizeStringDropsThePlacement() throws {
        let json = """
        {
          "widgets": [
            { "kind": "cpu", "size": "m", "x": 0.1, "y": 0.1 },
            { "kind": "memory", "size": "xl", "x": 0.2, "y": 0.2 },
            { "kind": "gpu", "size": "l", "x": 0.3, "y": 0.3 }
          ]
        }
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(MonitorBoardConfiguration.self, from: json)
        #expect(decoded.widgets.map(\.kind) == [.cpu, .gpu])
    }

    @Test("An explicit empty widgets array stays empty and is not re-populated with defaults")
    func explicitEmptyWidgetsStaysEmpty() throws {
        let json = """
        { "widgets": [] }
        """.data(using: .utf8)!

        let decoded = try JSONDecoder().decode(MonitorBoardConfiguration.self, from: json)

        #expect(decoded.widgets.isEmpty)
    }

    @Test("Non-finite placement x/y clamp to 0")
    func placementNonFiniteClampsToZero() {
        let nanPlacement = MonitorWidgetPlacement(kind: .cpu, x: .nan, y: .nan)
        #expect(nanPlacement.x == 0)
        #expect(nanPlacement.y == 0)

        let infPlacement = MonitorWidgetPlacement(kind: .cpu, x: .infinity, y: -.infinity)
        #expect(infPlacement.x == 0)
        #expect(infPlacement.y == 0)
    }

    // MARK: - Schema migration (→ v4)

    @Test("A v2 board advances to schema v4 on decode")
    func v2BoardMigratesToV4() throws {
        let json = """
        { "schemaVersion": 2, "gridColumns": 12 }
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(MonitorBoardConfiguration.self, from: json)
        #expect(decoded.schemaVersion == 4)
    }

    @Test("A v3 board advances to schema v4 on decode")
    func v3BoardMigratesToV4() throws {
        let json = """
        { "schemaVersion": 3, "gridColumns": 8 }
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(MonitorBoardConfiguration.self, from: json)
        #expect(decoded.schemaVersion == 4)
    }

    // MARK: - packedPlacements geometry invariants

    private struct ReferenceAABB {
        let x: Double
        let y: Double
        let width: Double
        let height: Double

        var maxX: Double { x + width }
        var maxY: Double { y + height }

        func overlaps(_ other: ReferenceAABB) -> Bool {
            x < other.maxX && other.x < maxX && y < other.maxY && other.y < maxY
        }
    }

    /// Normalized cell extents. The cell is square in points, so the two axes
    /// differ by the reference board's aspect.
    private static let referenceCellW =
        MonitorBoardMetrics.cellPitch / MonitorBoardConfiguration.referenceBoard.width
    private static let referenceCellH =
        MonitorBoardMetrics.cellPitch / MonitorBoardConfiguration.referenceBoard.height

    private func referenceAABB(for placement: MonitorWidgetPlacement) -> ReferenceAABB {
        let cells = placement.kind.cellSize(for: placement.size)
        return ReferenceAABB(
            x: placement.x,
            y: placement.y,
            width: Double(cells.columns) * Self.referenceCellW,
            height: Double(cells.rows) * Self.referenceCellH
        )
    }

    @Test("No two packed placements' bounding boxes overlap")
    func packedPlacementsDoNotOverlap() {
        let placements = MonitorBoardConfiguration.defaultSystemPlacements()
        let aabbs = placements.map(referenceAABB(for:))
        for i in 0..<aabbs.count {
            for j in (i + 1)..<aabbs.count where j > i {
                #expect(!aabbs[i].overlaps(aabbs[j]), "placements \(i) and \(j) overlap")
            }
        }
    }

    // MARK: - decodeIfPresent: board decode boundary

    /// `decoded` is nil when the slot is absent; a present-but-corrupt slot throws out
    /// of the whole probe.
    private struct DecodeProbe: Decodable {
        let decoded: MonitorBoardConfiguration?
        enum Key: String, CodingKey { case config }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Key.self)
            decoded = try c.decodeIfPresent(MonitorBoardConfiguration.self, forKey: .config)
        }
    }

    private func decodeConfig(_ configJSON: String) throws -> MonitorBoardConfiguration? {
        let json = "{ \"config\": \(configJSON) }"
        return try JSONDecoder().decode(DecodeProbe.self, from: Data(json.utf8)).decoded
    }

    @Test("A corrupt board payload throws — never a fabricated default board")
    func corruptBoardThrows() throws {
        #expect(throws: (any Error).self) {
            try decodeConfig(#"{ "widgets": "not-an-array", "schemaVersion": 2 }"#)
        }
    }

    @Test("Clamping survives a bound of Int.max, where Double(Int.max) overflows")
    func clampingSurvivesIntMaxBound() {
        #expect(
            MonitorWidgetOptionValue.number(1e300)
                .intValue(clampedTo: 0 ... Int.max) == Int.max
        )
    }
}
