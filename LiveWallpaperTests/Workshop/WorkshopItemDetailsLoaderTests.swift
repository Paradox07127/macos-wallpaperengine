#if !LITE_BUILD
import Foundation
@testable import LiveWallpaper
import Testing

@Suite("Workshop item details loader", .serialized)
struct WorkshopItemDetailsLoaderTests {
    @Test("Two OK payloads become items in request order; a result 9 id is reported as failed")
    @MainActor
    func loadsOKItemsAndListsFailures() async {
        let (loader, stub) = Self.makeLoader(body: Self.batch([
            .ok(id: "222", title: "Second", tags: ["Scene", "Preset"]),
            .ok(id: "111", title: "First", tags: ["Video"]),
            .code(id: "333", 9),
        ]))
        defer { stub.reset() }

        let outcome = await loader.load(ids: [111, 222, 333])
        #expect(outcome.items.map(\.id) == [111, 222])
        #expect(outcome.items.map(\.title) == ["First", "Second"])
        #expect(outcome.items.first?.tags == ["Video"])
        #expect(outcome.items.first?.creatorID == "76561198000000001")
        #expect(outcome.items.first?.timeCreated == Date(timeIntervalSince1970: 1_710_000_000))
        #expect(outcome.failedIDs == [333])
        #expect(stub.bodies == ["itemcount=3&publishedfileids%5B0%5D=111&publishedfileids%5B1%5D=222&publishedfileids%5B2%5D=333"])
    }

    @Test("Control: a 200 with a result 9 is a per-item failure and no retry")
    @MainActor
    func notFoundIsPerItem() async {
        let (loader, stub) = Self.makeLoader(body: Self.batch([.code(id: "333", 9)]))
        defer { stub.reset() }

        let outcome = await loader.load(ids: [333])
        #expect(!outcome.transientFailure)
        #expect(outcome.failedIDs == [333])
        #expect(stub.bodies.count == 1)
    }

    @Test("An endpoint error or an unparseable batch says nothing about the ids", arguments: [
        (404, Data("not found".utf8)),
        (403, Data()),
        (200, Data("{ not json".utf8)),
    ])
    @MainActor
    func batchLevelFailureIsTransient(status: Int, body: Data) async {
        let (loader, stub) = Self.makeLoader(body: body, status: status)
        defer { stub.reset() }

        let outcome = await loader.load(ids: [111, 222])
        #expect(outcome.transientFailure, "a whole-request failure was reported as two unavailable items")
        #expect(outcome.failedIDs.isEmpty)
    }

    // MARK: - Fixtures

    private enum Payload {
        case ok(id: String, title: String, tags: [String])
        case code(id: String, Int)
        case foreignApp(id: String)
    }

    private static func batch(_ payloads: [Payload]) -> Data {
        let details = payloads.map { payload -> String in
            switch payload {
            case let .ok(id, title, tags):
                let tagJSON = tags.map { "{\"tag\":\"\($0)\"}" }.joined(separator: ",")
                return """
                {"publishedfileid":"\(id)","result":1,"consumer_app_id":431960,"title":"\(title)",\
                "creator":"76561198000000001","short_description":"d","time_created":1710000000,\
                "time_updated":1720000000,"visibility":0,"banned":0,"tags":[\(tagJSON)]}
                """
            case let .code(id, code):
                return "{\"publishedfileid\":\"\(id)\",\"result\":\(code)}"
            case let .foreignApp(id):
                return "{\"publishedfileid\":\"\(id)\",\"result\":1,\"consumer_app_id\":1,\"title\":\"x\",\"visibility\":0,\"banned\":0}"
            }
        }.joined(separator: ",")
        return Data("{\"response\":{\"result\":1,\"resultcount\":\(payloads.count),\"publishedfiledetails\":[\(details)]}}".utf8)
    }

    @MainActor
    private static func makeLoader(body: Data, status: Int = 200) -> (WorkshopItemDetailsLoader, ItemDetailsStub.Type) {
        ItemDetailsStub.reset()
        ItemDetailsStub.configure(body: body, status: status)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ItemDetailsStub.self]
        let metadata = SteamWorkshopMetadataService(session: URLSession(configuration: configuration))
        let loader = WorkshopItemDetailsLoader(metadata: metadata, retryPolicy: WorkshopRetryPolicy(sleep: { _ in }))
        return (loader, ItemDetailsStub.self)
    }
}

private final class ItemDetailsStub: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var recorded: [String] = [] // guarded by `lock`
    private nonisolated(unsafe) static var body = Data() // guarded by `lock`
    private nonisolated(unsafe) static var status = 200 // guarded by `lock`

    static var bodies: [String] {
        lock.withLock { recorded }
    }

    static func configure(body: Data, status: Int) {
        lock.withLock {
            Self.body = body
            Self.status = status
        }
    }

    static func reset() {
        lock.withLock { recorded = [] }
    }

    override static func canInit(with _: URLRequest) -> Bool {
        true
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        let body = request.httpBody.flatMap { String(data: $0, encoding: .utf8) }
            ?? Self.readStream(request.httpBodyStream) ?? ""
        let (payload, status): (Data, Int) = Self.lock.withLock {
            Self.recorded.append(body)
            return (Self.body, Self.status)
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: [:])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: payload)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    private static func readStream(_ stream: InputStream?) -> String? {
        guard let stream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 512)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(buffer, count: count)
        }
        return String(data: data, encoding: .utf8)
    }
}
#endif
