import AppKit
import WebKit

extension HTMLWallpaperView {
    /// Pure policy result; `.openExternally` keeps `decidePolicyFor` side-effect-free.
    enum NavigationDecision: Equatable {
        case allow
        case cancel
        case openExternally(URL)
    }

    /// WebKit reports a script's `a.click()` as `.linkActivated` too, so only `hasRecentUserPress` separates a real click.
    nonisolated static func navigationDecision(
        for url: URL?,
        navigationType: WKNavigationType,
        currentURL: URL?,
        allowMouseInteraction: Bool,
        hasRecentUserPress: Bool,
        localReadAccessRoot: URL?,
        remoteSourceOrigin: URL? = nil
    ) -> NavigationDecision {
        switch navigationType {
        case .other, .reload:
            guard let url else { return .cancel }
            // Allow exact about:blank (loadHTMLString / hibernation teardown); cancelling it would leave inline sources empty. Exact URL, not the about: scheme.
            if url == Self.aboutBlank {
                return .allow
            }
            if url.isFileURL {
                return fileURL(url, isContainedIn: localReadAccessRoot) ? .allow : .cancel
            }
            if url.scheme?.lowercased() == FolderURLSchemeHandler.scheme {
                return .allow
            }
            if isAllowedRemoteURL(url) {
                if let remoteSourceOrigin {
                    return isSameOrigin(
                        navigationURL: url,
                        current: remoteSourceOrigin
                    ) ? .allow : .cancel
                }
                return isSameOrigin(navigationURL: url, current: currentURL) ? .allow : .cancel
            }
            return .cancel

        case .linkActivated:
            guard allowMouseInteraction, let url else { return .cancel }
            if url.isFileURL {
                return fileURL(url, isContainedIn: localReadAccessRoot) ? .allow : .cancel
            }
            if isSameOrigin(navigationURL: url, current: currentURL) {
                return .allow
            }
            if isAllowedRemoteURL(url) {
                return hasRecentUserPress ? .openExternally(url) : .cancel
            }
            return .cancel

        case .formSubmitted, .backForward, .formResubmitted:
            return .cancel

        @unknown default:
            return .cancel
        }
    }

    /// One real press backs at most one external open, and only within `window` seconds of it.
    struct UserPressLatch {
        static let window: TimeInterval = 1
        /// Seconds since boot, the clock `NSEvent.timestamp` uses.
        private var pressedAt: TimeInterval?

        mutating func notePress(at uptime: TimeInterval) {
            pressedAt = uptime
        }

        func isRecent(at uptime: TimeInterval) -> Bool {
            guard let pressedAt else { return false }
            return uptime - pressedAt <= Self.window
        }

        mutating func spend(on decision: NavigationDecision) {
            if case .openExternally = decision {
                pressedAt = nil
            }
        }
    }
}

/// Sees every press AppKit delivers to the web view and fails at once, so the web view still gets the event.
final class UserPressRecorder: NSGestureRecognizer {
    private let onPress: @MainActor (TimeInterval) -> Void

    init(onPress: @escaping @MainActor (TimeInterval) -> Void) {
        self.onPress = onPress
        super.init(target: nil, action: nil)
        delaysPrimaryMouseButtonEvents = false
        delaysSecondaryMouseButtonEvents = false
        delaysOtherMouseButtonEvents = false
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func mouseDown(with event: NSEvent) {
        record(event)
    }

    override func rightMouseDown(with event: NSEvent) {
        record(event)
    }

    override func otherMouseDown(with event: NSEvent) {
        record(event)
    }

    private func record(_ event: NSEvent) {
        onPress(event.timestamp)
        state = .failed
    }
}
