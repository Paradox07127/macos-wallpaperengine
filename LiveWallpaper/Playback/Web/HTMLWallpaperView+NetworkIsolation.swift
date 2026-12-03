import LiveWallpaperCore
import WebKit

extension HTMLWallpaperView {
    struct IsolatedLoad {
        let source: HTMLSource
        let resetFailureCount: Bool
        let allowsPackageBackingWhileSuspended: Bool
    }

    /// WebKit starts preconnect and dns-prefetch without consulting the CSP, but it does check content rule lists.
    static func preparedNetworkIsolationRuleList() async -> WKContentRuleList? {
        await preparedContentRuleList(identifier: networkIsolationRuleListIdentifier, encoded: networkIsolationRuleListJSON)
    }

    /// true: the load is parked until the rule list attaches; a page loaded before then could reach the network.
    func deferUntilIsolationRulesAttached(_ load: IsolatedLoad) -> Bool {
        guard lastAppliedConfig?.requiresNetworkIsolation == true, networkIsolationRuleList == nil else { return false }
        let preparationInFlight = parkedIsolatedLoad != nil
        parkedIsolatedLoad = load
        guard !preparationInFlight else { return true }
        Task { [weak self] in
            let list = await Self.preparedNetworkIsolationRuleList()
            self?.attachIsolationRulesAndResume(list)
        }
        return true
    }

    private func attachIsolationRulesAndResume(_ list: WKContentRuleList?) {
        guard !isCleaningUp, let load = parkedIsolatedLoad else { return }
        parkedIsolatedLoad = nil
        guard let list else {
            // Fail closed: the CSP alone would leave preconnect and dns-prefetch open.
            reportError(.wallpaperPreparationFailed(type: .html, timedOut: false))
            return
        }
        webView.configuration.userContentController.add(list)
        networkIsolationRuleList = list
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
