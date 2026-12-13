#if !LITE_BUILD
import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import Testing

@Suite("Workshop browse filters → query tags")
struct BrowseFilterTests {
    @Test("Query request emits sort and time frame as API query items")
    func queryRequestAPIQueryItemsIncludeSortAndTimeFrame() {
        let request = WorkshopQueryRequest(
            sort: .mostPopular,
            page: 2,
            numPerPage: 25,
            timeFrame: .threeMonths,
            requiredTags: ["Scene"],
            excludedTags: ["Application"]
        )

        let values = Dictionary(
            uniqueKeysWithValues: request.apiQueryItems(apiKey: "FAKEKEY", appID: 431960).map { ($0.name, $0.value ?? "") }
        )

        #expect(values["appid"] == "431960")
        #expect(values["query_type"] == "3")
        #expect(values["days"] == "90")
        #expect(values["page"] == "2")
        #expect(values["numperpage"] == "25")
        #expect(values["requiredtags[0]"] == "Scene")
        #expect(values["match_all_tags"] == "true")
        #expect(values["excludedtags[0]"] == "Application")
    }

    /// Steam's Resolution tag group, verbatim.
    static let steamResolutionTags: [String] = [
        "Standard Definition", "1280 x 720", "1366 x 768", "1920 x 1080", "2560 x 1440", "3840 x 2160",
        "Ultrawide Standard Definition", "Ultrawide 2560 x 1080", "Ultrawide 3440 x 1440",
        "Dual Standard Definition", "Dual 3840 x 1080", "Dual 5120 x 1440", "Dual 7680 x 2160",
        "Triple Standard Definition", "Triple 4096 x 768", "Triple 5760 x 1080", "Triple 7680 x 1440", "Triple 11520 x 2160",
        "Portrait Standard Definition", "Portrait 720 x 1280", "Portrait 1080 x 1920", "Portrait 1440 x 2560", "Portrait 2160 x 3840",
        "Other resolution", "Dynamic resolution",
    ]

    @Test("Application and Asset are always excluded from every query")
    func applicationAndAssetAlwaysExcluded() {
        #expect(BrowseViewModel.alwaysExcludedTags == ["Application", "Asset"])
    }

    @Test("Page count is ceil(total/perPage) capped at Steam's page limit of 1000")
    func pageCountCappedAtSteamLimit() {
        #expect(BrowseViewModel.pageCount(totalAvailable: 600_000, perPage: 50) == 1000)
        #expect(BrowseViewModel.pageCount(totalAvailable: 120, perPage: 50) == 3)
        #expect(BrowseViewModel.pageCount(totalAvailable: 50_000, perPage: 50) == 1000)
        #expect(BrowseViewModel.pageCount(totalAvailable: 50_001, perPage: 50) == 1000)
        #expect(BrowseViewModel.pageCount(totalAvailable: 1, perPage: 50) == 1)
    }
}

@Suite("Workshop browse request shape")
@MainActor
struct BrowseRequestShapeTests {
    private static func makeModel(_ name: String) throws -> (BrowseViewModel, TestScratch.DefaultsSuite) {
        try makeModel(name, settings: GlobalSettings())
    }

    @Test("Striking out the last maturity chip returns to Everyone, not to every rating")
    func maturitySnapsBackToTheDefaultNotToEverything() throws {
        let (model, suite) = try Self.makeModel("maturitySnapBack")
        defer { suite.discard() }
        #expect(model.selectedAgeRatings == [.everyone])

        model.toggleAgeRating(.everyone)
        #expect(model.selectedAgeRatings == [.everyone])
        #expect(model.makeRequest(page: 1).excludedTags.contains("Mature"))

        suite.defaults.set([String](), forKey: "loomscreen.workshop.filter.ages.v2")
        let restored = BrowseViewModel(services: WorkshopServices(), defaults: suite.defaults)
        #expect(restored.selectedAgeRatings == [.everyone])
    }

    @Test("A tag-scoped browse still excludes the deselected maturity tag")
    func pinnedTagKeepsMaturityExclusion() throws {
        let (model, suite) = try Self.makeModel("pinnedTag")
        defer { suite.discard() }

        model.applyScopeForTesting(pinnedTag: "Anime")
        let request = model.makeRequest(page: 1)

        #expect(request.requiredTags == ["Anime"])
        #expect(request.matchAllTags)
        #expect(request.excludedTags.contains("Mature"))
        #expect(request.excludedTags.contains("Application"))
    }

    @Test("A creator-scoped browse still excludes the deselected maturity tag")
    func creatorScopeKeepsMaturityExclusion() throws {
        let (model, suite) = try Self.makeModel("creator")
        defer { suite.discard() }

        model.applyScopeForTesting(creator: .init(steamID: "76561198000000001", name: nil))
        let request = model.makeRequest(page: 1)

        #expect(request.creatorSteamID == "76561198000000001")
        #expect(request.excludedTags.contains("Mature"))
        #expect(request.excludedTags.contains("Application"))

        let url = try WorkshopQueryService.buildUserFilesURL(
            for: request,
            steamID: "76561198000000001",
            apiKey: "0123456789abcdef0123456789abcdef"
        )
        let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(items.contains { $0.name.hasPrefix("excludedtags[") && $0.value == "Mature" })
    }

    @Test("Two selected genres are both required, matched as any-of")
    func twoGenresAreRequiredAnyOf() throws {
        let (model, suite) = try Self.makeModel("twoGenres")
        defer { suite.discard() }

        model.toggleGenre("Anime")
        model.toggleGenre("Landscape")
        let request = model.makeRequest(page: 1)

        #expect(request.requiredTags == ["Anime", "Landscape"])
        #expect(!request.matchAllTags)
        #expect(!request.excludedTags.contains { WorkshopGenre.allTags.contains($0) })
    }

    @Test("A keyless genre narrowing excludes the unselected genres")
    func keylessGenreUsesExclusionForm() throws {
        let suite = try TestScratch.defaultsSuite("workshop.browse.request.keylessGenre")
        defer { suite.discard() }
        // No API key: `usesKeylessSearch` is what selects the public page.
        let model = BrowseViewModel(services: WorkshopServices(), defaults: suite.defaults)

        model.toggleGenre("Anime")
        let request = model.makeRequest(page: 1)

        #expect(model.usesKeylessSearch)
        #expect(request.requiredTags.isEmpty)
        #expect(request.excludedTags.contains("Landscape"))
        #expect(!request.excludedTags.contains("Anime"))
    }

    private static let typeGenreAndResolutionTags = Set(
        WorkshopContentTypeFilter.selectableCases.map(\.tag)
            + WorkshopGenre.allTags
            + WorkshopResolutionFilter.selectableCases.flatMap(\.tags)
    )

    @Test("By default no type, genre or resolution chip is lit and the request is not narrowed by them")
    func defaultRequestHasNoTypeGenreOrResolutionLimit() throws {
        let (model, suite) = try Self.makeModel(#function)
        defer { suite.discard() }

        #expect(model.selectedTypes.isEmpty)
        #expect(model.selectedGenres.isEmpty)
        #expect(model.selectedResolutions.isEmpty)
        #expect(model.activeFilterCount == 0)
        let request = model.makeRequest(page: 1)
        #expect(request.requiredTags.isEmpty)
        #expect(request.excludedTags.allSatisfy { !Self.typeGenreAndResolutionTags.contains($0) })
    }

    @Test("Lighting one chip shows only that option; lighting it off again removes the filter")
    func lightingAChipShowsOnlyThatOption() throws {
        let (model, suite) = try Self.makeModel(#function)
        defer { suite.discard() }

        model.toggleGenre("Anime")
        model.toggleType(.video)
        model.toggleResolution(.ultraHD4K)
        let request = model.makeRequest(page: 1)
        #expect(request.requiredTags == ["Anime"])
        #expect(!request.matchAllTags)
        #expect(request.excludedTags.contains("Scene"))
        #expect(request.excludedTags.contains("Web"))
        #expect(!request.excludedTags.contains("Video"))
        #expect(request.excludedTags.contains("1920 x 1080"))
        #expect(!request.excludedTags.contains("3840 x 2160"))
        #expect(model.activeFilterCount == 3)

        model.toggleGenre("Anime")
        model.toggleType(.video)
        model.toggleResolution(.ultraHD4K)
        #expect(model.selectedGenres.isEmpty)
        #expect(model.selectedTypes.isEmpty)
        #expect(model.selectedResolutions.isEmpty)
        #expect(model.activeFilterCount == 0)
        let cleared = model.makeRequest(page: 1)
        #expect(cleared.requiredTags.isEmpty)
        #expect(cleared.excludedTags.allSatisfy { !Self.typeGenreAndResolutionTags.contains($0) })
    }

    @Test("A saved every-option selection loads as nothing lit; a saved subset loads as lit")
    func savedFullSelectionLoadsAsNothingLit() throws {
        let suite = try TestScratch.defaultsSuite(prefix: "workshop.browse.request")
        defer { suite.discard() }
        suite.defaults.set(WorkshopContentTypeFilter.selectableCases.map(\.rawValue), forKey: "loomscreen.workshop.filter.types.v1")
        suite.defaults.set(WorkshopGenre.allTags, forKey: "loomscreen.workshop.filter.genres.v1")
        suite.defaults.set(WorkshopResolutionFilter.selectableCases.map(\.rawValue), forKey: "loomscreen.workshop.filter.resolutions.v2")

        let restored = BrowseViewModel(services: WorkshopServices(), defaults: suite.defaults)
        #expect(restored.selectedTypes.isEmpty)
        #expect(restored.selectedGenres.isEmpty)
        #expect(restored.selectedResolutions.isEmpty)

        suite.defaults.set(["Anime", "Landscape"], forKey: "loomscreen.workshop.filter.genres.v1")
        suite.defaults.set([WorkshopResolutionFilter.ultraHD4K.rawValue], forKey: "loomscreen.workshop.filter.resolutions.v2")
        let subset = BrowseViewModel(services: WorkshopServices(), defaults: suite.defaults)
        #expect(subset.selectedGenres == ["Anime", "Landscape"])
        #expect(subset.selectedResolutions == [.ultraHD4K])
    }

    // MARK: - W4-A: search target (D7)

    @Test("A title-only search states search_text_target on both paths; the default and an empty search omit it")
    func searchTextTargetOnBothPaths() throws {
        let (keyed, suite) = try Self.makeModel("searchTarget.keyed")
        defer { suite.discard() }

        keyed.searchInput = "cat"
        keyed.searchTextTarget = .titleOnly
        let titleOnly = Self.queryValues(keyed)
        #expect(titleOnly["search_text"] == "cat")
        #expect(titleOnly["search_text_target"] == "1")

        keyed.searchTextTarget = .descriptionOnly
        #expect(Self.queryValues(keyed)["search_text_target"] == "2")

        keyed.searchTextTarget = .all
        #expect(Self.queryValues(keyed)["search_text_target"] == nil)

        keyed.searchTextTarget = .titleOnly
        keyed.searchInput = ""
        #expect(Self.queryValues(keyed)["search_text_target"] == nil)

        let keylessSuite = try TestScratch.defaultsSuite("workshop.browse.request.searchTarget.keyless")
        defer { keylessSuite.discard() }
        let keyless = BrowseViewModel(services: WorkshopServices(), defaults: keylessSuite.defaults)
        #expect(keyless.usesKeylessSearch)
        keyless.searchInput = "cat"
        keyless.searchTextTarget = .titleOnly
        let items = try Self.keylessItems(keyless)
        #expect(items.contains("searchtext=cat"))
        #expect(items.contains("search_text_target=1"))

        keyless.searchTextTarget = .all
        let defaultItems = try Self.keylessItems(keyless)
        #expect(!defaultItems.contains { $0.hasPrefix("search_text_target=") })
    }

    /// `taggroups` is only honoured inside `input_json` — the query-string
    /// forms are ignored or 400.
    @Test("Miscellaneous with a genre narrowing sends key + input_json with taggroups")
    func miscellaneousWithGenreUsesTagGroups() throws {
        let (keyed, suite) = try Self.makeModel("misc.taggroups")
        defer { suite.discard() }

        keyed.toggleGenre("Anime")
        keyed.toggleGenre("Abstract")
        keyed.toggleMiscellaneous("Approved")
        let items = keyed.makeRequest(page: 1).apiQueryItems(apiKey: "FAKEKEY", appID: 431_960)

        #expect(items.map(\.name) == ["key", "input_json"])
        #expect(items[0].value == "FAKEKEY")
        let payload = try #require(items[1].value)
        let json = try #require(JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any])
        let groups = try #require(json["taggroups"] as? [[String: [String]]])
        #expect(groups == [["tags": ["Abstract", "Anime"]], ["tags": ["Approved"]]])
        try expectTagGroupQueryOptions(json)

        let keylessSuite = try TestScratch.defaultsSuite("workshop.browse.request.misc.taggroupsKeyless")
        defer { keylessSuite.discard() }
        let keyless = BrowseViewModel(services: WorkshopServices(), defaults: keylessSuite.defaults)
        keyless.toggleGenre("Anime")
        keyless.toggleGenre("Abstract")
        keyless.toggleMiscellaneous("Approved")
        let keylessItems = try Self.keylessItems(keyless)
        #expect(keylessItems.filter { $0.hasPrefix("requiredtags[]=") } == ["requiredtags[]=Approved"])
        let excludedGenres = keylessItems
            .filter { $0.hasPrefix("excludedtags[]=") }
            .map { String($0.dropFirst("excludedtags[]=".count)) }
            .filter { WorkshopGenre.allTags.contains($0) }
        #expect(excludedGenres.count == 23)
        #expect(!excludedGenres.contains("Anime"))
        #expect(!excludedGenres.contains("Abstract"))
    }

    private func expectTagGroupQueryOptions(_ json: [String: Any]) throws {
        #expect(json["appid"] as? Int == 431_960)
        #expect(json["query_type"] as? Int == 3)
        #expect(json["days"] as? Int == 7)
        #expect(json["page"] as? Int == 1)
        #expect(json["numperpage"] as? Int == 50)
        for flag in ["return_previews", "return_tags", "return_metadata", "return_short_description", "return_vote_data", "return_children"] {
            #expect(json[flag] as? Bool == true, Comment(rawValue: flag))
        }
        let excluded = try #require(json["excludedtags"] as? [String])
        #expect(Set(excluded) == ["Application", "Asset", "Mature", "Preset", "Questionable"])
        #expect(json["requiredtags"] == nil)
        #expect(json["match_all_tags"] == nil)
        #expect(json["search_text"] == nil)
    }

    /// `URLComponents.queryItems` leaves `+` bare, which Steam reads as a
    /// space inside the JSON — the taggroups URL needs stricter encoding.
    @Test("The taggroups URL has no bare + and its input_json decodes back")
    func tagGroupsURLEncoding() throws {
        let request = WorkshopQueryRequest(
            sort: .topRated,
            searchText: "a+b&c=d é",
            requiredTags: ["Anime", "Abstract"],
            matchAllTags: false,
            excludedTags: ["Application"],
            miscellaneousTags: ["Approved"]
        )
        let url = try WorkshopQueryService.buildQueryFilesURL(for: request, apiKey: "0123456789abcdef0123456789abcdef")

        let query = try #require(url.query(percentEncoded: true))
        #expect(!query.contains("+"))
        let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(items.map(\.name) == ["key", "input_json"])
        let payload = try #require(items[1].value)
        let json = try #require(JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any])
        #expect(json["search_text"] as? String == "a+b&c=d é")
        let groups = try #require(json["taggroups"] as? [[String: [String]]])
        #expect(groups == [["tags": ["Abstract", "Anime"]], ["tags": ["Approved"]]])

        // Control: the plain query string keeps its shape through the same builder.
        let plain = try WorkshopQueryService.buildQueryFilesURL(for: WorkshopQueryRequest(sort: .topRated, excludedTags: ["Application"]), apiKey: "0123456789abcdef0123456789abcdef")
        #expect(plain.absoluteString.hasSuffix("&return_children=true&excludedtags%5B0%5D=Application"))
    }

    private static func keylessItems(_ model: BrowseViewModel) throws -> [String] {
        let url = WorkshopPublicBrowseURL.url(for: model.makeRequest(page: 1), appID: 431_960)
        return try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
            .map { "\($0.name)=\($0.value ?? "")" }
    }

    // MARK: - Default sort (Settings → Workshop)

    private static func makeModel(_ name: String, settings: GlobalSettings) throws -> (BrowseViewModel, TestScratch.DefaultsSuite) {
        let suite = try TestScratch.defaultsSuite("workshop.browse.request.\(name)")
        let services = WorkshopServices()
        services.hasWebAPIKey = true
        return (BrowseViewModel(services: services, defaults: suite.defaults, loadGlobalSettings: { settings }), suite)
    }

    private static func queryValues(_ model: BrowseViewModel) -> [String: String] {
        Dictionary(
            uniqueKeysWithValues: model.makeRequest(page: 1).apiQueryItems(apiKey: "FAKEKEY", appID: 431_960).map { ($0.name, $0.value ?? "") }
        )
    }

    @Test("The last picked sort and window outrank the Settings default, which only seeds a first launch")
    func lastSortChoiceOutranksSettingsDefault() async throws {
        let suite = try TestScratch.defaultsSuite("workshop.browse.request.lastSortChoice")
        defer { suite.discard() }
        let (services, servicesDirectory) = Self.makeStubbedServices()
        defer { try? FileManager.default.removeItem(at: servicesDirectory) }
        services.hasWebAPIKey = true
        var settings = GlobalSettings()
        settings.workshopDefaultSort = WorkshopSortMode.newest.rawValue
        settings.workshopDefaultTimeFrame = WorkshopTimeFrame.oneWeek.rawValue
        func launch() -> BrowseViewModel {
            BrowseViewModel(
                services: services, defaults: suite.defaults, loadGlobalSettings: { settings },
                publicSource: Self.makeStubbedPublicSource(in: servicesDirectory)
            )
        }

        let first = launch()
        #expect(first.preferredSort == .newest)
        first.updateSort(.mostPopular)
        first.updateTimeFrame(.threeMonths)

        let relaunched = launch()
        relaunched.onAppear()
        await relaunched.appearRefresh?.value
        #expect(relaunched.preferredSort == .mostPopular)
        #expect(relaunched.preferredTimeFrame == .threeMonths)
    }

    @Test("Relevance is never saved: leaving it returns to the picked browse sort, across a relaunch and a tag scope")
    func relevanceLeavesTheSavedBrowseSortInCharge() throws {
        var settings = GlobalSettings()
        settings.workshopDefaultSort = WorkshopSortMode.newest.rawValue
        let (model, suite) = try Self.makeModel("relevanceKeepsSavedSort", settings: settings)
        defer { suite.discard() }

        model.updateSort(.topRated)
        model.searchInput = "rain"
        model.updateSort(.search)
        model.applyScopeForTesting(pinnedTag: "Anime")
        #expect(model.makeRequest(page: 1).sort == .topRated)
        model.applyScopeForTesting()
        model.searchInput = ""
        #expect(model.preferredSort == .topRated)

        let relaunched = BrowseViewModel(services: WorkshopServices(), defaults: suite.defaults, loadGlobalSettings: { settings })
        #expect(relaunched.preferredSort == .topRated)
    }

    @Test("Searching by Relevance before any browse pick keeps later Settings default changes in effect")
    func relevanceDoesNotFreezeTheSettingsDefault() async throws {
        var settings = GlobalSettings()
        settings.workshopDefaultSort = WorkshopSortMode.newest.rawValue
        let suite = try TestScratch.defaultsSuite("workshop.browse.request.relevanceKeepsSettingsDefault")
        defer { suite.discard() }
        let (services, servicesDirectory) = Self.makeStubbedServices()
        defer { try? FileManager.default.removeItem(at: servicesDirectory) }
        services.hasWebAPIKey = true
        let model = BrowseViewModel(
            services: services, defaults: suite.defaults, loadGlobalSettings: { settings },
            publicSource: Self.makeStubbedPublicSource(in: servicesDirectory)
        )

        model.searchInput = "rain"
        model.updateSort(.search)
        model.searchInput = ""
        settings.workshopDefaultSort = WorkshopSortMode.mostSubscribed.rawValue
        model.onAppear()
        await model.appearRefresh?.value

        #expect(model.preferredSort == .mostSubscribed)
    }

    @Test("Returning after the key was rejected off-page rebuilds Browse for the public page")
    func onAppearReconcilesKeyPathFlippedOffPage() async throws {
        let suite = try TestScratch.defaultsSuite("workshop.browse.request.onAppearKeyPath")
        defer { suite.discard() }
        let (services, servicesDirectory) = Self.makeStubbedServices()
        defer { try? FileManager.default.removeItem(at: servicesDirectory) }
        services.hasWebAPIKey = true
        let model = BrowseViewModel(
            services: services, defaults: suite.defaults, loadGlobalSettings: { GlobalSettings() },
            publicSource: Self.makeStubbedPublicSource(in: servicesDirectory)
        )
        await model.reload()
        try #require(model.hasLoadedPage && !model.usesKeylessSearch)

        await services.noteAuthVerdict(accepted: false, keyFingerprint: WorkshopQueryService.keyFingerprint(Self.stubbedKey))
        try #require(services.isKeyless)
        model.onAppear()
        await Task.yield()

        #expect(model.currentRequest.numPerPage == WorkshopPublicBrowseURL.itemsPerPage)
        await model.appearRefresh?.value
    }

    // MARK: - W4-B: a rejected key browses keyless (D11 / D23)

    private static let stubbedKey = String(repeating: "a1b2c3d4", count: 4)

    @Test("A stored key Valve rejected selects the keyless request shape and the public page")
    func rejectedKeyBrowsesKeyless() async throws {
        let suite = try TestScratch.defaultsSuite("workshop.browse.request.rejectedKey")
        defer { suite.discard() }
        let (services, servicesDirectory) = Self.makeStubbedServices()
        defer { try? FileManager.default.removeItem(at: servicesDirectory) }
        services.hasWebAPIKey = true
        await services.noteAuthVerdict(accepted: false, keyFingerprint: WorkshopQueryService.keyFingerprint(Self.stubbedKey))
        try #require(services.isKeyless)
        let model = BrowseViewModel(services: services, defaults: suite.defaults, publicSource: Self.makeStubbedPublicSource(in: servicesDirectory))

        #expect(model.usesKeylessSearch)
        #expect(model.makeRequest(page: 1).numPerPage == WorkshopPublicBrowseURL.itemsPerPage)

        model.toggleGenre("Anime")
        #expect(model.makeRequest(page: 1).requiredTags.isEmpty)
        #expect(model.makeRequest(page: 1).excludedTags.contains("Landscape"))

        let marker = "w4b-\(UUID().uuidString)"
        model.searchInput = marker
        await model.reload()

        #expect(BrowseReloadStub.hosts(containing: marker) == ["steamcommunity.com"])
    }

    @Test("A keyless creator-scoped fetch is refused")
    func keylessCreatorFetchIsRefused() async throws {
        let suite = try TestScratch.defaultsSuite("workshop.browse.request.keylessCreatorRefused")
        defer { suite.discard() }
        let (services, servicesDirectory) = Self.makeStubbedServices()
        defer { try? FileManager.default.removeItem(at: servicesDirectory) }
        services.hasWebAPIKey = true
        await services.noteAuthVerdict(accepted: false, keyFingerprint: WorkshopQueryService.keyFingerprint(Self.stubbedKey))
        let model = BrowseViewModel(services: services, defaults: suite.defaults, publicSource: Self.makeStubbedPublicSource(in: servicesDirectory))
        model.applyScopeForTesting(creator: .init(steamID: "76561198000000001", name: nil))

        let marker = "76561198000000001"
        await model.reload()

        #expect(model.lastError == .missingAPIKey)
        #expect(!model.isLoading)
        #expect(BrowseReloadStub.hosts(containing: marker).isEmpty, "nothing went to Steam")
    }

    private static func makeStubbedPublicSource(in directory: URL) -> WorkshopPublicSearchSource {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [BrowseReloadStub.self]
        let session = URLSession(configuration: config)
        return WorkshopPublicSearchSource(
            metadata: SteamWorkshopMetadataService(session: session),
            session: session,
            cache: WorkshopQueryCache(directoryURL: directory.appendingPathComponent("public-cache"))
        )
    }

    private static func makeStubbedServices() -> (services: WorkshopServices, directory: URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("workshop-browse-reload-\(UUID().uuidString)", isDirectory: true)
        let keychain = WorkshopKeychainStore(
            directory: directory,
            slot: WorkshopKeychainSlotSpy(stored: String(repeating: "a1b2c3d4", count: 4)).slot()
        )
        let cache = WorkshopQueryCache(directoryURL: directory.appendingPathComponent("cache"))
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [BrowseReloadStub.self]
        let service = WorkshopQueryService(
            keychain: keychain,
            cache: cache,
            session: URLSession(configuration: config),
            countIssuedRequest: {}
        )
        return (WorkshopServices(keychain: keychain, cache: cache, queryService: service), directory)
    }

    @Test("Next stays live when the client filter shrank a full page")
    func nextPageUsesRawPageCount() throws {
        let suite = try TestScratch.defaultsSuite("workshop.browse.request.rawCount")
        defer { suite.discard() }
        let services = WorkshopServices()
        services.hasWebAPIKey = true
        let model = BrowseViewModel(services: services, defaults: suite.defaults)

        // Steam returned a full page; one item was an Application/Preset and
        // never reached `items`.
        model.lastFetchedRawItemCount = 50
        #expect(model.items.isEmpty)
        #expect(model.hasNextPage)

        model.lastFetchedRawItemCount = 49
        #expect(!model.hasNextPage)
    }
}

/// The log is process-wide (URLProtocol registers by type), so callers
/// match on `query_type` to find their own request among parallel tests'.
private final class BrowseReloadStub: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var requests: [URL] = [] // guarded by `lock`

    static func hosts(containing marker: String) -> Set<String> {
        lock.withLock { Set(requests.filter { $0.absoluteString.contains(marker) }.compactMap(\.host)) }
    }

    static func requestCount(queryType: String) -> Int {
        lock.withLock {
            requests.filter { url in
                url.host == "api.steampowered.com"
                    && URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                    .contains { $0.name == "query_type" && $0.value == queryType } == true
            }.count
        }
    }

    override static func canInit(with _: URLRequest) -> Bool {
        true
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        if let url = request.url {
            Self.lock.withLock { Self.requests.append(url) }
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [:])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"response":{"total":0}}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite("Workshop presets-in-Browse setting persistence")
struct WorkshopPresetsSettingTests {
    @Test("A settings blob without the key decodes as hidden (off)")
    func legacyBlobDecodesAsHidden() throws {
        let legacy = Data(#"{"showInDock":true}"#.utf8)
        let decoded = try JSONDecoder().decode(GlobalSettings.self, from: legacy)
        #expect(!decoded.showsWorkshopPresetsInBrowse)
    }
}
#endif
