import LiveWallpaperCore
import WebKit

extension HTMLWallpaperView {
    // MARK: - Tracker Blocking

    static func precompileTrackerRules() {
        WKContentRuleListStore.default()?.compileContentRuleList(
            forIdentifier: trackerRuleListIdentifier,
            encodedContentRuleList: trackerRuleListJSON
        ) { _, error in
            if let error {
                Logger.warning(
                    "Tracker rule list precompile failed: \(error.localizedDescription)",
                    category: .screenManager
                )
            }
        }
    }

    /// Same compiled list as live sessions (thumbnails must not bypass policy).
    static func preparedTrackerRuleList() async -> WKContentRuleList? {
        await preparedContentRuleList(identifier: trackerRuleListIdentifier, encoded: trackerRuleListJSON)
    }

    /// A cached list is keyed by identifier alone, so changing a list's JSON needs a new identifier.
    static func preparedContentRuleList(identifier: String, encoded json: String) async -> WKContentRuleList? {
        guard let store = WKContentRuleListStore.default() else { return nil }
        if let cached = await withCheckedContinuation({ continuation in
            store.lookUpContentRuleList(
                forIdentifier: identifier
            ) { list, _ in
                continuation.resume(returning: list)
            }
        }) {
            return cached
        }

        return await withCheckedContinuation { continuation in
            store.compileContentRuleList(
                forIdentifier: identifier,
                encodedContentRuleList: json
            ) { list, error in
                if let error {
                    Logger.warning(
                        "Content rule list \(identifier) compile failed: \(error.localizedDescription)",
                        category: .screenManager
                    )
                }
                continuation.resume(returning: list)
            }
        }
    }

    func applyTrackerBlocking(enabled: Bool) {
        trackerBlockingRequested = enabled
        let controller = webView.configuration.userContentController
        if !enabled {
            if let existing = compiledTrackerRuleList, hasTrackerRulesAttached {
                controller.remove(existing)
                hasTrackerRulesAttached = false
            }
            return
        }
        if let cached = compiledTrackerRuleList {
            if !hasTrackerRulesAttached {
                controller.add(cached)
                hasTrackerRulesAttached = true
            }
            return
        }
        // Covers the page already showing; a load parks in `deferUntilRuleListsAttached` until the list is on.
        Task { @MainActor [weak self] in
            guard let list = await HTMLWallpaperView.preparedTrackerRuleList(),
                  let self, trackerBlockingRequested else { return }
            attachTrackerList(list)
        }
    }

    /// Overlapping preparations can return distinct objects; only the attached one is kept, so a later remove detaches it.
    func attachTrackerList(_ list: WKContentRuleList) {
        guard !hasTrackerRulesAttached else { return }
        compiledTrackerRuleList = list
        webView.configuration.userContentController.add(list)
        hasTrackerRulesAttached = true
    }

    // MARK: - Tracker Rule List

    private static let trackerRuleListIdentifier = "LiveWallpaper.HTMLWallpaper.TrackerRules.v1"

    private static let trackerRuleListJSON = """
    [
      {
        "trigger": {
          "url-filter": ".*",
          "if-domain": [
            "*google-analytics.com",
            "*googletagmanager.com",
            "*doubleclick.net",
            "*facebook.net",
            "*scorecardresearch.com",
            "*hotjar.com",
            "*mixpanel.com",
            "*segment.com",
            "*segment.io",
            "*amplitude.com",
            "*fullstory.com",
            "*adservice.google.com",
            "*adsystem.com"
          ]
        },
        "action": { "type": "block" }
      }
    ]
    """
}
