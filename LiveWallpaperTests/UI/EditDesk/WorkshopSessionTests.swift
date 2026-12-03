#if !LITE_BUILD
import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import Testing

@MainActor
@Suite("Edit Desk workshop session", .serialized)
struct WorkshopSessionTests {
    /// Which preparation steps ran, in the order the session drove them.
    @MainActor
    private final class Steps {
        var order: [String] = []
    }

    /// Keyed browsing against an empty keychain slot: every request fails as `missingAPIKey`
    /// before it reaches the network, so a deep-link search cannot escape the test.
    private func offlineServices(in directory: URL) -> WorkshopServices {
        let keychain = WorkshopKeychainStore(directory: directory, slot: WorkshopKeychainSlotSpy().slot())
        let cache = WorkshopQueryCache(directoryURL: directory.appendingPathComponent("cache"))
        let services = WorkshopServices(
            keychain: keychain, cache: cache,
            queryService: WorkshopQueryService(keychain: keychain, cache: cache, countIssuedRequest: {})
        )
        services.hasWebAPIKey = true
        return services
    }

    private func makeSession(defaults: UserDefaults, in directory: URL, steps: Steps) -> WorkshopSession {
        let manager = DeferredWallpaperApplying()
        return WorkshopSession(
            browse: BrowseViewModel(services: offlineServices(in: directory), defaults: defaults),
            deferredApply: DeferredApplyCoordinator(
                manager: manager,
                router: ApplyRouter(
                    manager: manager,
                    bookmarks: BookmarkStore(persistence: DeferredBookmarkPersistence()),
                    sceneCapable: true
                )
            ),
            confirmReadiness: { steps.order.append("readiness") },
            ingestDownloads: { steps.order.append("ingest") }
        )
    }

    private func withSession(
        _ name: String, _ body: @MainActor (WorkshopSession, Steps) async throws -> Void
    ) async throws {
        let suite = try TestScratch.defaultsSuite(name)
        defer { suite.discard() }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("workshop-session-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let steps = Steps()
        try await body(makeSession(defaults: suite.defaults, in: directory, steps: steps), steps)
    }

    @Test("The Likes listing is the session's, so it outlives a page switch; a deep-linked search brings the results back")
    func listingOutlivesAPageSwitch() async throws {
        try await withSession("workshop.session.listing") { session, _ in
            #expect(session.listing == .results)
            session.listing = .likes
            #expect(session.listing == .likes)
            WorkshopDeepLink.requestSearch("aurora")
            #expect(session.consumePendingDeepLink() == "aurora")
            #expect(session.listing == .results, "the deep-linked search would load behind the Likes list")
        }
    }

    @Test("A pending deep link is consumed exactly once")
    func deepLinkIsOneShot() async throws {
        try await withSession("workshop.session.deeplink") { session, _ in
            #expect(session.consumePendingDeepLink() == nil, "nothing is waiting yet")
            WorkshopDeepLink.requestSearch("nebula")
            #expect(session.consumePendingDeepLink() == "nebula")
            #expect(session.consumePendingDeepLink() == nil, "a second consumer must not re-run the search")
        }
    }
}
#endif
