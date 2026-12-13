import LiveWallpaperCore
import WebKit

extension HTMLWallpaperView {
    struct ParkedLoad {
        let source: HTMLSource
        let resetFailureCount: Bool
        let allowsPackageBackingWhileSuspended: Bool
    }

    /// WebKit starts preconnect and dns-prefetch without consulting the CSP, but it does check content rule lists.
    static func preparedNetworkIsolationRuleList() async -> WKContentRuleList? {
        await preparedContentRuleList(identifier: networkIsolationRuleListIdentifier, encoded: networkIsolationRuleListJSON)
    }

    private var needsIsolationRules: Bool {
        lastAppliedConfig?.requiresNetworkIsolation == true && networkIsolationRuleList == nil
    }

    private var needsTrackerRules: Bool {
        trackerBlockingRequested && !hasTrackerRulesAttached
    }

    /// true: the load is parked until every requested rule list attaches; a page loaded before then could reach the network or a tracker.
    func deferUntilRuleListsAttached(_ load: ParkedLoad) -> Bool {
        guard needsIsolationRules || needsTrackerRules else { return false }
        let preparationInFlight = parkedLoad != nil
        parkedLoad = load
        guard !preparationInFlight else { return true }
        Task { [weak self] in
            // Both are prepared: either request may change while the lookups are in flight.
            let isolation = await Self.preparedNetworkIsolationRuleList()
            let trackers = await Self.preparedTrackerRuleList()
            self?.attachRuleListsAndResume(isolation: isolation, trackers: trackers)
        }
        return true
    }

    private func attachRuleListsAndResume(isolation: WKContentRuleList?, trackers: WKContentRuleList?) {
        guard !isCleaningUp, let load = parkedLoad else { return }
        parkedLoad = nil
        if needsIsolationRules {
            // Fail closed: the CSP alone would leave preconnect and dns-prefetch open.
            guard let isolation else {
                reportError(.wallpaperPreparationFailed(type: .html, timedOut: false))
                return
            }
            webView.configuration.userContentController.add(isolation)
            networkIsolationRuleList = isolation
        }
        if needsTrackerRules {
            // Fail closed: the page asked for tracker blocking.
            guard let trackers else {
                reportError(.wallpaperPreparationFailed(type: .html, timedOut: false))
                return
            }
            attachTrackerList(trackers)
        }
        startPublishedLoad(
            load.source,
            resetFailureCount: load.resetFailureCount,
            allowsPackageBackingWhileSuspended: load.allowsPackageBackingWhileSuspended
        )
    }

    private static let networkIsolationRuleListIdentifier = "LiveWallpaper.HTMLWallpaper.NetworkIsolationRules.v1"

    /// No resource-type, so preconnect (a Ping load) is covered; url-filter has no disjunction, hence one rule per scheme pair.
    private static let networkIsolationRuleListJSON = """
    [
      { "trigger": { "url-filter": "^https?://" }, "action": { "type": "block" } },
      { "trigger": { "url-filter": "^wss?://" }, "action": { "type": "block" } }
    ]
    """
}
