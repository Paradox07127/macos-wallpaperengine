#if !LITE_BUILD
import Foundation
@testable import LiveWallpaper
import Testing

@Suite("WorkshopQueryService creator names")
struct WorkshopQueryServiceCreatorNameTests {
    private static let validKey = String(repeating: "a1b2c3d4", count: 4)
    private static let creatorID = "76561190000000001"

    @Test("Personas arrive after the page and are written into the cached copy")
    func personasArriveAfterThePageAndReachTheCache() async throws {
        let (service, _, serviceDirectory) = Self.makeService()
        defer { try? FileManager.default.removeItem(at: serviceDirectory) }
        let request = WorkshopQueryRequest(sort: .mostPopular)

        let (page, cacheKey) = try await service.fetchWithCacheKey(request)
        #expect(page.items.first?.creatorID == Self.creatorID)
        #expect(page.items.first?.creatorPersonaName == nil, "names are not on the first-paint path")

        let names = await service.resolveCreatorNames(for: page, request: request, cacheKey: cacheKey)
        #expect(names[Self.creatorID] == "Aurora")

        // Same request again: served from the cache the second phase rewrote.
        let cached = try await service.fetch(request)
        #expect(cached.items.first?.creatorPersonaName == "Aurora")
    }

    @Test("A key swapped while names resolve does not get the previous key's page in its cache")
    func keySwapDuringNameResolutionLeavesTheNewKeysCacheAlone() async throws {
        let (service, keychain, serviceDirectory) = Self.makeService()
        defer { try? FileManager.default.removeItem(at: serviceDirectory) }
        let request = WorkshopQueryRequest(sort: .mostPopular)

        let (page, cacheKey) = try await service.fetchWithCacheKey(request)
        try await keychain.setWebAPIKey(String(repeating: "e5f6a7b8", count: 4))
        _ = await service.resolveCreatorNames(for: page, request: request, cacheKey: cacheKey)

        let underNewKey = try await service.fetch(request)
        #expect(underNewKey.items.first?.creatorPersonaName == nil)
    }

    @Test("A key swapped after the page loaded spends no persona request on that page")
    func keySwapBeforeNameResolutionSkipsThePersonaRequest() async throws {
        let issued = IssuedRequestCounter()
        let (service, keychain, serviceDirectory) = Self.makeService(countIssuedRequest: { issued.increment() })
        defer { try? FileManager.default.removeItem(at: serviceDirectory) }
        let request = WorkshopQueryRequest(sort: .mostPopular)

        let (page, cacheKey) = try await service.fetchWithCacheKey(request)
        let afterPage = issued.count
        try await keychain.setWebAPIKey(String(repeating: "e5f6a7b8", count: 4))
        let names = await service.resolveCreatorNames(for: page, request: request, cacheKey: cacheKey)

        #expect(names.isEmpty, "names fetched under the new key were handed back for the old key's page")
        #expect(issued.count == afterPage, "the new key paid for a persona request on the old key's page")
    }

    private static func makeService(
        countIssuedRequest: @escaping @Sendable () -> Void = {}
    ) -> (service: WorkshopQueryService, keychain: WorkshopKeychainStore, directory: URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("workshop-query-personas-\(UUID().uuidString)", isDirectory: true)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [WorkshopPersonaDelayStub.self]
        let keychain = WorkshopKeychainStore(
            directory: directory,
            slot: WorkshopKeychainSlotSpy(stored: Self.validKey).slot()
        )
        let service = WorkshopQueryService(
            keychain: keychain,
            cache: WorkshopQueryCache(directoryURL: directory.appendingPathComponent("cache")),
            session: URLSession(configuration: config),
            countIssuedRequest: countIssuedRequest
        )
        return (service, keychain, directory)
    }
}

private final class IssuedRequestCounter: @unchecked Sendable { // `value` only read or written under `lock`
    private let lock = NSLock()
    private var value = 0

    var count: Int { lock.withLock { value } }

    func increment() {
        lock.withLock { value += 1 }
    }
}

/// Answers `QueryFiles` immediately and `GetPlayerSummaries` only after a
/// delay, so "did the page wait for the names" is a wall-clock question.
private class WorkshopPersonaDelayStub: URLProtocol, @unchecked Sendable {
    static let personaDelay: TimeInterval = 2.0

    private static let queryBody = Data("""
    {"response":{"total":1,"publishedfiledetails":[\
    {"publishedfileid":"777","result":1,"title":"Named","short_description":"summary",\
    "visibility":0,"banned":0,"creator":"76561190000000001"}]}}
    """.utf8)

    private static let personaBody = Data("""
    {"response":{"players":[{"steamid":"76561190000000001","personaname":"Aurora"}]}}
    """.utf8)

    override class func canInit(with _: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        let url = request.url!
        let isPersona = url.absoluteString.contains("GetPlayerSummaries")
        let body = isPersona ? Self.personaBody : Self.queryBody
        let delay = isPersona ? Self.personaDelay : 0
        DispatchQueue.global().asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, let client else { return }
            let response = HTTPURLResponse(
                url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [:]
            )!
            client.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client.urlProtocol(self, didLoad: body)
            client.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}
}
#endif
