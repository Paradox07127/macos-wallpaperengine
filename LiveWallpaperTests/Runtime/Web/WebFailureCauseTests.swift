import Foundation
@testable import LiveWallpaper
import Testing

@Suite("Web failure cause")
struct WebFailureCauseTests {
    @Test("A remote resource that is unavailable is not a missing local entry page")
    func remoteResourceUnavailableIsNotAMissingEntry() {
        let remote = WebFailureCause.navigation(
            domain: NSURLErrorDomain, code: NSURLErrorResourceUnavailable, description: "gone", isLocalProject: false
        )
        #expect(remote.code != "web.entry_missing")
        #expect(remote.canRetry)
        let local = WebFailureCause.navigation(
            domain: NSURLErrorDomain, code: NSURLErrorResourceUnavailable, description: "gone", isLocalProject: true
        )
        #expect(local.code == "web.entry_missing")
    }

    @Test("A blocked port is fatal, so no recovery action is offered")
    func blockedPortIsFatal() {
        let cause = WebFailureCause.navigation(domain: "WebKitErrorDomain", code: 103, description: "port")

        #expect(cause.code == "web.blocked_port")
        #expect(cause.failureClass == .fatal)
        #expect(cause.recovery(workshopID: nil, canChooseSource: true).isEmpty)
    }

    @Test("Offline and unreachable host stay apart")
    func offlineAndUnreachableHostStayApart() {
        let offline = WebFailureCause.navigation(
            domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet, description: "offline"
        )
        let unreachable = WebFailureCause.navigation(
            domain: NSURLErrorDomain, code: NSURLErrorCannotFindHost, description: "no host"
        )

        #expect(offline.code == "web.offline")
        #expect(unreachable.code == "web.host_unreachable")
        #expect(offline.reason != unreachable.reason)
    }

    /// `code` is an open namespace, so an unmapped error must still arrive with its domain and
    /// number rather than collapsing into a neighbouring bucket.
    @Test("An unmapped error keeps its own code and the system description")
    func unmappedErrorKeepsItsOwnCode() {
        let url = WebFailureCause.navigation(domain: NSURLErrorDomain, code: -4242, description: "odd")
        let webKit = WebFailureCause.navigation(domain: "WebKitErrorDomain", code: 999, description: "odd")
        let other = WebFailureCause.navigation(domain: "OtherDomain", code: 7, description: "odd")

        #expect(url.code == "web.url_error.-4242")
        #expect(webKit.code == "web.webkit_error.999")
        #expect(other.code == "web.OtherDomain.7")
        #expect(url.failureClass == .blocked)
        #expect(url.reason == "odd")
    }
}
