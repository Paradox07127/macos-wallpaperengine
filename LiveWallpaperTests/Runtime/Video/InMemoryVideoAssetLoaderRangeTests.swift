import Foundation
@testable import LiveWallpaper
import os
import Testing

@Suite("lwmem:// data-request byte ranges")
struct InMemoryVideoAssetLoaderRangeTests {
    private static let windowLength = 60 * 1024 * 1024

    @Test("A to-EOF request resumed mid-window runs from the current offset to the end")
    func toEndOfResourceResumesFromCurrentOffset() {
        let range = InMemoryVideoAssetLoader.logicalRange(
            currentOffset: 8 * 1024 * 1024,
            requestedLength: 65536,
            requestsAllDataToEndOfResource: true,
            windowLength: Self.windowLength
        )
        #expect(range == (8 * 1024 * 1024)..<Self.windowLength)
    }

    @Test("A bounded range past the window clamps instead of over-reading")
    func boundedRangeClampsToWindow() {
        let range = InMemoryVideoAssetLoader.logicalRange(
            currentOffset: Int64(Self.windowLength - 1024),
            requestedLength: 1024 * 1024,
            requestsAllDataToEndOfResource: false,
            windowLength: Self.windowLength
        )
        #expect(range == (Self.windowLength - 1024)..<Self.windowLength)
    }

    /// `offset &+ requestedLength` 在这里会回绕成负数,使 chunk 循环服务
    /// 零字节后直接 finish。
    @Test("A length that overflows the offset falls back to the end of the window")
    func overflowingLengthDoesNotServeNothing() {
        let range = InMemoryVideoAssetLoader.logicalRange(
            currentOffset: 4096,
            requestedLength: Int.max - 8,
            requestsAllDataToEndOfResource: false,
            windowLength: Self.windowLength
        )
        #expect(range == 4096..<Self.windowLength)
    }
}

@Suite("lwmem:// teardown and served-chunk lifetime", .timeLimit(.minutes(1)))
struct InMemoryVideoAssetLoaderTeardownTests {
    private static let chunkSize = 2 * 1024 * 1024

    private final class Probe: Sendable {}

    private func makeLoader(byteCount: Int) -> InMemoryVideoAssetLoader {
        let bytes = Data(repeating: 0x5A, count: byteCount)
        return InMemoryVideoAssetLoader(data: bytes, mimeType: "video/mp4", windowStart: 0, windowLength: byteCount)
    }

    private func waitUntil(seconds: Double, _ condition: () -> Bool) async throws -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() {
            guard Date() < deadline else { return false }
            try await Task.sleep(for: .milliseconds(10))
        }
        return true
    }

    @Test("Closing between chunks stops the rest of the range and reports the close")
    func closeMidRangeStopsServing() {
        let loader = makeLoader(byteCount: 3 * Self.chunkSize)
        var responded = 0
        let outcome = loader.serve(range: 0 ..< (3 * Self.chunkSize), isCancelled: { false }, respond: { _ in
            responded += 1
            loader.close()
        })
        #expect(responded == 1)
        #expect(outcome == .closed)
    }

    @Test("Retired objects outlive the call until the held chunk is released")
    func retireKeepsObjectsUntilDrained() async throws {
        let loader = makeLoader(byteCount: 4096)
        var held: Data?
        weak var probe: Probe?
        do {
            let object = Probe()
            probe = object
            _ = loader.serve(range: 0 ..< 4096, isCancelled: { false }, respond: { held = $0 })
            loader.retire([object], timeout: 30)
        }
        try await Task.sleep(for: .milliseconds(100))
        #expect(probe != nil)
        #expect(held?.count == 4096)
        held = nil
        #expect(try await waitUntil(seconds: 5) { probe == nil })
    }

    @Test("Chunks served from a mapped file are copies outside the mapping")
    func chunksDoNotAliasTheMapping() throws {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("lwmem-chunk-copy-\(UUID().uuidString).bin")
        try Data(repeating: 0x33, count: Self.chunkSize + 65536).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let mapped = try Data(contentsOf: url, options: .alwaysMapped)
        let loader = InMemoryVideoAssetLoader(
            data: mapped, mimeType: "video/mp4", windowStart: 0, windowLength: mapped.count
        )
        var chunks: [Data] = []
        _ = loader.serve(range: 0 ..< mapped.count, isCancelled: { false }, respond: { chunks.append($0) })
        #expect(chunks.count == 2)
        mapped.withUnsafeBytes { mapping in
            let low = UInt(bitPattern: mapping.baseAddress)
            let high = low + UInt(mapping.count)
            for chunk in chunks {
                chunk.withUnsafeBytes { bytes in
                    let address = UInt(bitPattern: bytes.baseAddress)
                    #expect(address < low || address >= high)
                }
            }
        }
        #expect(chunks.reduce(0) { $0 + $1.count } == mapped.count)
    }
}
