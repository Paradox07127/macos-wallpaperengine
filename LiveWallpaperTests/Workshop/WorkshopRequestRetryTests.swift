#if !LITE_BUILD
import Foundation
@testable import LiveWallpaper
import Testing

/// `now` moves only when a test (or, when `advancesOnSleep`, a recorded sleep) moves it,
/// so a backoff or `Retry-After` wait costs the suite nothing.
final class RetryVirtualClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date
    private var recorded: [TimeInterval] = []
    private let advancesOnSleep: Bool

    /// A whole second, so an HTTP-date `Retry-After` computed from it is exact.
    static let epoch = Date(timeIntervalSince1970: 1_800_000_000)

    init(advancesOnSleep: Bool = true) {
        current = Self.epoch
        self.advancesOnSleep = advancesOnSleep
    }

    var now: Date {
        lock.withLock { current }
    }

    var sleeps: [TimeInterval] {
        lock.withLock { recorded }
    }

    /// Time passing outside a sleep: a slow request, or another run's 429 landing.
    func advance(by seconds: TimeInterval) {
        lock.withLock { current = current.addingTimeInterval(seconds) }
    }

    func makePolicy() -> WorkshopRetryPolicy {
        WorkshopRetryPolicy(now: { self.now }, sleep: { self.recordSleep($0) })
    }

    private func recordSleep(_ seconds: TimeInterval) {
        lock.withLock {
            recorded.append(seconds)
            if advancesOnSleep {
                current = current.addingTimeInterval(seconds)
            }
        }
    }
}

private final class AttemptCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    func next() -> Int {
        lock.withLock {
            value += 1
            return value
        }
    }

    var count: Int {
        lock.withLock { value }
    }
}

private func response(status: Int, host: String = "api.steampowered.com", headers: [String: String] = [:]) -> WorkshopRetryPolicy.Response {
    let http = HTTPURLResponse(
        url: URL(string: "https://\(host)/probe")!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers
    )!
    return (Data(), http)
}

@Suite("Workshop retry policy")
struct WorkshopRetryPolicyTests {
    private static let apiHost = "api.steampowered.com"
    private static let communityHost = "steamcommunity.com"

    @Test("A 429's Retry-After cools down every later request to that host, and only that host")
    func cooldownIsSharedAcrossRequestsOfTheSameHost() async throws {
        // The clock stays put, so request B starts inside A's cooldown.
        let clock = RetryVirtualClock(advancesOnSleep: false)
        let policy = clock.makePolicy()
        let attemptsA = AttemptCounter()

        let a = try await policy.run(host: Self.apiHost) {
            attemptsA.next() == 1 ? response(status: 429, headers: ["Retry-After": "5"]) : response(status: 200)
        }
        #expect(a.http.statusCode == 200)
        #expect(attemptsA.count == 2)
        #expect(clock.sleeps == [5])

        let attemptsB = AttemptCounter()
        let b = try await policy.run(host: Self.apiHost) {
            _ = attemptsB.next()
            return response(status: 200)
        }
        #expect(b.http.statusCode == 200)
        #expect(attemptsB.count == 1)
        #expect(clock.sleeps == [5, 5], "B waits out A's cooldown before its first attempt")

        let c = try await policy.run(host: Self.communityHost) { response(status: 200, host: Self.communityHost) }
        #expect(c.http.statusCode == 200)
        #expect(clock.sleeps == [5, 5], "another host is not cooled down")
    }

    @Test("A 429 one default-built consumer got cools the host down for another consumer")
    @MainActor
    func cooldownIsSharedAcrossDefaultBuiltConsumers() async {
        let session = AlwaysRateLimitedStub.makeSession()
        let first = WorkshopItemDetailsLoader(metadata: SteamWorkshopMetadataService(session: session))
        let second = WorkshopItemDetailsLoader(metadata: SteamWorkshopMetadataService(session: session))

        #expect(await first.load(ids: [1]).transientFailure)
        #expect(await second.load(ids: [1]).transientFailure)

        let starts = AlwaysRateLimitedStub.requestStarts
        #expect(starts.count == 2 * WorkshopRetryPolicy.maxAttempts)
        let gap = starts[WorkshopRetryPolicy.maxAttempts].timeIntervalSince(starts[WorkshopRetryPolicy.maxAttempts - 1])
        #expect(gap >= AlwaysRateLimitedStub.retryAfter - 0.05, "the second consumer's first request waited out the first one's last 429")
    }

    @Test("Cancelling during the backoff stops after the one attempt made")
    func cancellationDuringBackoffStopsAfterOneAttempt() async throws {
        // Real sleep, so the cancellation has a suspension point to land on.
        let policy = WorkshopRetryPolicy(sleep: { _ in try await Task.sleep(for: .seconds(30)) })
        let attempts = AttemptCounter()
        let task = Task {
            try await policy.run(host: Self.apiHost) { () -> WorkshopRetryPolicy.Response in
                _ = attempts.next()
                throw URLError(.timedOut)
            }
        }
        for _ in 0 ..< 2000 where attempts.count < 1 {
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        task.cancel()

        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(attempts.count == 1)
    }

    /// Control for the budget: sleeps (the cooldown wait included) still count.
    @Test("The sleep budget stops a retry whose delay would overrun it")
    func budgetStopsRetriesBeforeTheDelayWouldOverrunIt() async throws {
        let clock = RetryVirtualClock()
        let policy = clock.makePolicy()
        let attempts = AttemptCounter()

        let last = try await policy.run(host: Self.apiHost) {
            switch attempts.next() {
            case 1: response(status: 429, headers: ["Retry-After": "9.5"])
            case 2: response(status: 503)
            default: response(status: 200)
            }
        }
        // 9.5 s waited + at least 0.75 s of backoff > 10 s: the 503 is final.
        #expect(last.http.statusCode == 503)
        #expect(attempts.count == 2)
        #expect(clock.sleeps == [9.5])
    }
}

@Suite("Workshop request retry", .serialized)
struct WorkshopRequestRetryTests {
    private static let validKey = String(repeating: "a1b2c3d4", count: 4)
    private static let keyedPage = Data("""
    {"response":{"total":1,"publishedfiledetails":[\
    {"publishedfileid":"777","result":1,"title":"Counted","visibility":0,"banned":0}]}}
    """.utf8)

    @Test("Control: a 403 is final on the first answer")
    func keyed403IsNotRetried() async throws {
        RetrySequenceStub.plan([.http(status: 403, headers: [:], body: Data("{}".utf8)), .http(status: 200, headers: [:], body: Self.keyedPage)])
        let clock = RetryVirtualClock()
        let (service, serviceDirectory) = try await Self.makeKeyedService(policy: clock.makePolicy())
        defer { try? FileManager.default.removeItem(at: serviceDirectory) }

        await #expect(throws: WorkshopQueryError.unauthorized) {
            try await service.fetch(WorkshopQueryRequest(sort: .mostPopular))
        }
        #expect(RetrySequenceStub.requestCount == 1)
        #expect(clock.sleeps.isEmpty)
    }

    @Test("An HTTP-date Retry-After two seconds out is waited for, then retried")
    func keyedHTTPDateRetryAfterIsHonoured() async throws {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        let retryAt = formatter.string(from: RetryVirtualClock.epoch.addingTimeInterval(2))
        RetrySequenceStub.plan([.http(status: 429, headers: ["Retry-After": retryAt], body: Data()), .http(status: 200, headers: [:], body: Self.keyedPage)])
        let clock = RetryVirtualClock()
        let (service, serviceDirectory) = try await Self.makeKeyedService(policy: clock.makePolicy())
        defer { try? FileManager.default.removeItem(at: serviceDirectory) }

        let page = try await service.fetch(WorkshopQueryRequest(sort: .mostPopular))

        #expect(page.items.map(\.id) == [777])
        #expect(RetrySequenceStub.requestCount == 2)
        #expect(clock.sleeps == [2])
    }

    @Test("Cancellation during the backoff surfaces as .cancelled after one request")
    func keyedCancellationDuringBackoffIsCancelled() async throws {
        RetrySequenceStub.plan([.http(status: 503, headers: [:], body: Data()), .http(status: 200, headers: [:], body: Self.keyedPage)])
        let policy = WorkshopRetryPolicy(sleep: { _ in throw CancellationError() })
        let (service, serviceDirectory) = try await Self.makeKeyedService(policy: policy)
        defer { try? FileManager.default.removeItem(at: serviceDirectory) }

        await #expect(throws: WorkshopQueryError.cancelled) {
            try await service.fetch(WorkshopQueryRequest(sort: .mostPopular))
        }
        #expect(RetrySequenceStub.requestCount == 1)
    }

    @Test("Control: a 404 on the details POST is final")
    @MainActor
    func keylessDetails404IsNotRetried() async throws {
        let harvestPage = try Data(WorkshopBrowseFixture.withoutSSRScript().utf8)
        RetrySequenceStub.plan([
            .http(status: 200, headers: [:], body: harvestPage),
            .http(status: 404, headers: [:], body: Data()),
            .http(status: 200, headers: [:], body: Self.detailsJSON()),
        ])
        let clock = RetryVirtualClock()
        let (source, directory) = Self.makeKeylessSource(policy: clock.makePolicy())
        defer { try? FileManager.default.removeItem(at: directory) }

        // The endpoint, not the items, was not found: an HTTP failure, never
        // "every item is gone" (which would now be cached as an empty page).
        await #expect(throws: WorkshopQueryError.http(status: 404)) {
            try await source.fetch(WorkshopPublicSearchSSRTests.fixtureRequest)
        }
        #expect(RetrySequenceStub.requestCount == 2)
        #expect(clock.sleeps.isEmpty)
    }

    // MARK: - Fixtures

    private static func makeKeyedService(policy: WorkshopRetryPolicy) async throws -> (service: WorkshopQueryService, directory: URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("workshop-request-retry-\(UUID().uuidString)", isDirectory: true)
        let keychain = WorkshopKeychainStore(
            directory: root.appendingPathComponent("keychain", isDirectory: true),
            slot: WorkshopKeychainSlotSpy().slot()
        )
        try await keychain.setWebAPIKey(validKey)
        let service = WorkshopQueryService(
            keychain: keychain,
            cache: WorkshopQueryCache(directoryURL: root.appendingPathComponent("cache", isDirectory: true)),
            session: RetrySequenceStub.makeSession(),
            retryPolicy: policy,
            countIssuedRequest: {}
        )
        return (service, root)
    }

    @MainActor
    private static func makeKeylessSource(policy: WorkshopRetryPolicy) -> (WorkshopPublicSearchSource, URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("workshop-request-retry-keyless-\(UUID().uuidString)", isDirectory: true)
        let session = RetrySequenceStub.makeSession()
        let source = WorkshopPublicSearchSource(
            metadata: SteamWorkshopMetadataService(session: session),
            session: session,
            appID: WorkshopQueryService.wallpaperEngineAppID,
            cache: WorkshopQueryCache(directoryURL: directory),
            retryPolicy: policy
        )
        return (source, directory)
    }

    private static func detailsJSON() -> Data {
        let entries = WorkshopPublicSearchSSRTests.expectedIDs.map { id in
            #"{"publishedfileid":"\#(id)","result":1,"consumer_app_id":431960,"title":"Item \#(id)","visibility":0,"banned":0,"tags":[{"tag":"Scene"}]}"#
        }
        return Data(#"{"response":{"result":1,"resultcount":\#(entries.count),"publishedfiledetails":[\#(entries.joined(separator: ","))]}}"#.utf8)
    }
}

/// A request past the plan fails with `.unknown`, so an unexpected extra attempt cannot pass.
private final class RetrySequenceStub: URLProtocol, @unchecked Sendable {
    enum Step: @unchecked Sendable {
        case http(status: Int, headers: [String: String], body: Data)
        case error(Error)
    }

    private static let lock = NSLock()
    private nonisolated(unsafe) static var steps: [Step] = []
    private nonisolated(unsafe) static var served = 0

    static func plan(_ steps: [Step]) {
        lock.withLock {
            Self.steps = steps
            served = 0
        }
    }

    static var requestCount: Int {
        lock.withLock { served }
    }

    static func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RetrySequenceStub.self]
        return URLSession(configuration: config)
    }

    override static func canInit(with _: URLRequest) -> Bool {
        true
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        let step: Step? = Self.lock.withLock {
            let index = Self.served
            Self.served += 1
            return index < Self.steps.count ? Self.steps[index] : nil
        }
        switch step {
        case let .http(status, headers, body):
            let response = HTTPURLResponse(
                url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers
            )!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        case let .error(error):
            client?.urlProtocol(self, didFailWithError: error)
        case nil:
            client?.urlProtocol(self, didFailWithError: URLError(.unknown))
        }
    }

    override func stopLoading() {}
}

private final class AlwaysRateLimitedStub: URLProtocol, @unchecked Sendable {
    static let retryAfter: TimeInterval = 0.3

    private static let lock = NSLock()
    private nonisolated(unsafe) static var starts: [Date] = []

    static var requestStarts: [Date] {
        lock.withLock { starts }
    }

    static func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [AlwaysRateLimitedStub.self]
        return URLSession(configuration: config)
    }

    override static func canInit(with _: URLRequest) -> Bool {
        true
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        Self.lock.withLock { Self.starts.append(Date()) }
        let response = HTTPURLResponse(
            url: request.url!, statusCode: 429, httpVersion: "HTTP/1.1", headerFields: ["Retry-After": String(Self.retryAfter)]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data())
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
#endif
