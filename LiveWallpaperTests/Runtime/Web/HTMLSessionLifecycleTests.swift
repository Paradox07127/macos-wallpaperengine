import Testing
import Foundation
import JavaScriptCore
import WebKit
import LiveWallpaperCore
@testable import LiveWallpaper

@Suite("FolderURLSchemeHandler session lifecycle")
@MainActor
struct FolderURLSchemeHandlerLifecycleTests {
    @Test("A loose file truncated after its response fails instead of finishing short")
    func truncatedLooseFileFails() async throws {
        let folder = makeTemporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let asset = folder.appendingPathComponent("changing.bin")
        try Data(repeating: 0xAB, count: 32).write(to: asset)

        let handler = FolderURLSchemeHandler()
        handler.folderURL = folder
        let request = subresourceRequest(
            url: "livewallpaper://wallpaper/changing.bin",
            mainDocument: "livewallpaper://wallpaper/index.html?n=\(handler.currentSessionNonce ?? "")"
        )
        let task = FakeURLSchemeTask(request: request, onReceiveResponse: {
            try? Data(repeating: 0xAB, count: 5).write(to: asset)
        })
        handler.webView(WKWebView(), start: task)
        try await waitUntil(timeout: .seconds(2)) {
            task.didFinishCalled || task.failedError != nil
        }

        let response = try #require(task.receivedResponse as? HTTPURLResponse)
        #expect(response.value(forHTTPHeaderField: "Content-Length") == "32")
        #expect(task.totalReceivedBytes == 5)
        #expect(!task.didFinishCalled)
        #expect((task.failedError as? NSError)?.code == URLError.cannotParseResponse.rawValue)
    }

    @Test("Range request returns 206 with Content-Range header and trimmed payload")
    func rangeRequestReturns206() async throws {
        let folder = makeTemporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }

        let payload = Data((0..<2048).map { UInt8($0 % 256) })
        let asset = folder.appendingPathComponent("blob.bin")
        try payload.write(to: asset)

        let handler = FolderURLSchemeHandler()
        handler.folderURL = folder

        let request = subresourceRequest(
            url: "livewallpaper://wallpaper/blob.bin",
            mainDocument: "livewallpaper://wallpaper/index.html?n=\(handler.currentSessionNonce ?? "")",
            range: "bytes=0-99"
        )
        let task = FakeURLSchemeTask(request: request)

        handler.webView(WKWebView(), start: task)
        try await waitUntilTaskCompletes(task)

        let response = try #require(task.receivedResponse as? HTTPURLResponse)
        #expect(response.statusCode == 206)
        #expect(response.value(forHTTPHeaderField: "Content-Range") == "bytes 0-99/2048")
        #expect(response.value(forHTTPHeaderField: "Accept-Ranges") == "bytes")
        #expect(task.totalReceivedBytes == 100)
    }

    @Test("Network isolation attaches an enforced CSP without the opt-in toggle")
    func networkIsolationAttachesHeaderWithoutOptIn() async throws {
        let folder = makeTemporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("body {}".utf8).write(to: folder.appendingPathComponent("style.css"))

        let handler = FolderURLSchemeHandler()
        handler.networkIsolationEnabled = true
        #expect(handler.cspEnforcementEnabled == false)
        handler.folderURL = folder

        let request = subresourceRequest(
            url: "livewallpaper://wallpaper/style.css",
            mainDocument: "livewallpaper://wallpaper/index.html?n=\(handler.currentSessionNonce ?? "")"
        )
        let task = FakeURLSchemeTask(request: request)

        handler.webView(WKWebView(), start: task)
        try await waitUntilTaskCompletes(task)

        let response = try #require(task.receivedResponse as? HTTPURLResponse)
        #expect(
            response.value(forHTTPHeaderField: "Content-Security-Policy")
                == FolderURLSchemeHandler.networkIsolatedContentSecurityPolicy
        )
    }

    @Test("Workshop provenance demands network isolation; local content does not")
    func workshopProvenanceDemandsNetworkIsolation() {
        var workshop = HTMLConfig()
        workshop.originKind = .workshopImport
        var local = HTMLConfig()
        local.originKind = .userLocal

        #expect(workshop.requiresNetworkIsolation)
        #expect(!local.requiresNetworkIsolation)
    }

    @Test("Reassigning folderURL cancels in-flight workers from the previous folder")
    func reassigningFolderCancelsInFlightWorkers() async throws {
        let firstFolder = makeTemporaryFolder()
        let secondFolder = makeTemporaryFolder()
        defer {
            try? FileManager.default.removeItem(at: firstFolder)
            try? FileManager.default.removeItem(at: secondFolder)
        }

        let payload = Data(repeating: 0x55, count: 512 * 1024)
        try payload.write(to: firstFolder.appendingPathComponent("big.bin"))

        let handler = FolderURLSchemeHandler()
        handler.folderURL = firstFolder
        let firstNonce = handler.currentSessionNonce ?? ""

        let request = subresourceRequest(
            url: "livewallpaper://wallpaper/big.bin",
            mainDocument: "livewallpaper://wallpaper/index.html?n=\(firstNonce)"
        )
        let task = FakeURLSchemeTask(request: request)

        handler.webView(WKWebView(), start: task)
        handler.folderURL = secondFolder

        try await Task.sleep(for: .milliseconds(50))
        #expect(!task.didFinishCalled)
        #expect(handler.currentSessionNonce != firstNonce)
    }

    @Test("Path traversal escapes the folder root and fails")
    func pathTraversalIsRejected() async throws {
        let folder = makeTemporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("ok".utf8).write(to: folder.appendingPathComponent("ok.txt"))

        let handler = FolderURLSchemeHandler()
        handler.folderURL = folder

        let request = subresourceRequest(
            url: "livewallpaper://wallpaper/../../../etc/passwd",
            mainDocument: "livewallpaper://wallpaper/index.html?n=\(handler.currentSessionNonce ?? "")"
        )
        let task = FakeURLSchemeTask(request: request)

        handler.webView(WKWebView(), start: task)
        try await waitUntilTaskFails(task)

        #expect(task.failedError != nil)
        #expect(task.didFinishCalled == false)
    }

    private func makeTemporaryFolder() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("LWLifecycle-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func subresourceRequest(
        url: String,
        mainDocument: String,
        range: String? = nil
    ) -> URLRequest {
        var request = URLRequest(url: URL(string: url)!)
        request.mainDocumentURL = URL(string: mainDocument)
        if let range {
            request.setValue(range, forHTTPHeaderField: "Range")
        }
        return request
    }

    private func waitUntilTaskCompletes(
        _ task: FakeURLSchemeTask,
        timeout: Duration = .seconds(2)
    ) async throws {
        try await waitUntil(timeout: timeout) {
            task.didFinishCalled || task.failedError != nil
        }
        if let error = task.failedError {
            Issue.record("Expected success but task failed: \(error)")
        }
    }

    private func waitUntilTaskFails(
        _ task: FakeURLSchemeTask,
        timeout: Duration = .seconds(2)
    ) async throws {
        try await waitUntil(timeout: timeout) {
            task.failedError != nil
        }
    }

    private func waitUntil(
        timeout: Duration,
        _ condition: @MainActor () -> Bool
    ) async throws {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while ContinuousClock.now < deadline {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}

@Suite("HTML wallpaper runtime scripts")
struct HTMLWallpaperRuntimeScriptTests {
    @Test("Lifecycle timer and worker state machine executes in JavaScriptCore")
    func lifecycleTimerAndWorkerStateMachineExecutes() throws {
        let context = try #require(JSContext())
        context.evaluateScript(
            """
            var window = this;
            var nativeSetCalls = 0;
            var nativeClearCalls = 0;
            var nextNativeTimerId = 1;
            var nativeTimers = {};
            window.performance = { now: function () { return 100; } };
            window.setTimeout = function (callback, delay) {
                nativeSetCalls += 1;
                var id = nextNativeTimerId++;
                nativeTimers[id] = callback;
                return id;
            };
            window.clearTimeout = function (id) {
                nativeClearCalls += 1;
                delete nativeTimers[id];
            };
            window.setInterval = window.setTimeout;
            window.clearInterval = window.clearTimeout;
            window.requestAnimationFrame = function () { return 1; };
            window.cancelAnimationFrame = function () {};

            function Event(type) { this.type = type; }
            function Document() {}
            var document = Object.create(Document.prototype);
            var installedStyle = null;
            document.dispatchEvent = function () {};
            document.getElementById = function () { return installedStyle; };
            document.createElement = function () { return { id: '', textContent: '' }; };
            document.querySelectorAll = function () { return []; };
            document.documentElement = {
                classList: { toggle: function () {} },
                appendChild: function (element) { installedStyle = element; }
            };
            document.head = {
                appendChild: function (element) { installedStyle = element; }
            };

            var workerMessages = [];
            function NativeWorker() {
                this.postMessage = function (message) { workerMessages.push(message.type); };
                this.terminate = function () {};
            }
            window.Worker = NativeWorker;
            """
        )
        context.evaluateScript(
            HTMLWallpaperRuntimeScript.lifecycleController(aggressiveSuspend: false)
        )
        #expect(context.exception?.toString() == nil)

        context.evaluateScript(
            """
            var intervalErrorWasRethrown = false;
            var intervalId = window.setInterval(function () {
                throw new Error('interval failed');
            }, 16);
            try {
                nativeTimers[1]();
            } catch (error) {
                intervalErrorWasRethrown = error.message === 'interval failed';
            }
            var managedWorker = new window.Worker('worker.js');
            window.__lwRegisterWorkerForLifecycle__(managedWorker);
            window.__lwSuspend__();
            var timeoutWhileSuspended = window.setTimeout(function () {}, 25);
            """
        )

        // The repeating callback reschedules exactly once before surfacing its
        // error. No unmanaged error-reporting timer is created.
        #expect(context.objectForKeyedSubscript("intervalErrorWasRethrown")?.toBool() == true)
        #expect(context.objectForKeyedSubscript("nativeSetCalls")?.toInt32() == 2)
        #expect(context.objectForKeyedSubscript("nativeClearCalls")?.toInt32() == 1)
        #expect(context.evaluateScript("workerMessages.join(',')")?.toString() == "livewallpaper:suspend")

        context.evaluateScript("window.__lwResume__();")

        #expect(context.exception?.toString() == nil)
        #expect(context.objectForKeyedSubscript("nativeSetCalls")?.toInt32() == 4)
        #expect(
            context.evaluateScript("workerMessages.join(',')")?.toString()
                == "livewallpaper:suspend,livewallpaper:resume"
        )
    }

    @Test("Native media and JavaScript lifecycle transitions serialize rapid flips")
    func nativeAndJavaScriptLifecycleTransitionsAreGenerationOrdered() {
        var state = HTMLMediaLifecycleState()

        let suspend = state.request(true)
        #expect(suspend.changed)
        #expect(suspend.start?.suspended == true)

        let resume = state.request(false)
        let suspendAgain = state.request(true)
        #expect(resume.changed)
        #expect(suspendAgain.changed)
        #expect(resume.start == nil)
        #expect(suspendAgain.start == nil)

        let firstCompletion = state.finish(suspend.start!)
        #expect(!firstCompletion.wasCurrent)
        #expect(firstCompletion.next?.suspended == true)
        #expect(firstCompletion.next?.generation == state.generation)

        let finalCompletion = state.finish(firstCompletion.next!)
        #expect(finalCompletion.wasCurrent)
        #expect(finalCompletion.next == nil)
        #expect(state.inFlight == nil)
        #expect(state.desiredSuspended)
    }

    @Test("Resume restores a context whose suspend has not settled yet")
    func resumeRestoresContextBeforeSuspendSettles() throws {
        let context = try makeAudioControllerContext()
        context.evaluateScript("""
        var pending = [];
        var ctx = new AudioContext();
        ctx.destination;
        ctx.suspend = function () { var self = this; pending.push(function () { self.state = 'suspended'; }); };
        ctx.resume = function () { var self = this; pending.push(function () { self.state = 'running'; }); };
        window.__lwSuspendAudioContexts__();
        window.__lwResumeAudioContexts__();
        pending.forEach(function (settle) { settle(); });
        """)

        #expect(context.exception == nil)
        #expect(context.evaluateScript("ctx.state")?.toString() == "running")
    }

    @MainActor
    @Test("Actual wallpaper web view seeds and updates late nested iframe audio without trusting sibling messages")
    func actualIframeAudioLifecycle() async throws {
        let view = HTMLWallpaperView(frame: CGRect(x: 0, y: 0, width: 300, height: 200), initialEphemeral: true)
        defer { view.cleanup() }
        var config = HTMLConfig()
        config.audioVolume = 0.35
        config.muteAudio = true
        view.apply(config)
        let fixtureScript = WKUserScript(
            source: """
            window.sample = new Audio(); sample.volume = 0.8;
            window.fixtureInitialMuted = sample.muted;
            window.fixtureInitialVolume = typeof __lwAudioDebugSnapshot__ === 'function' ? __lwAudioDebugSnapshot__().media[0].nativeVolume : sample.volume;
            """,
            injectionTime: .atDocumentStart, forMainFrameOnly: false
        )
        view.webView.configuration.userContentController.addUserScript(fixtureScript)
        view.loadSource(.inline("<body></body>"))
        let deadline = ContinuousClock.now + .seconds(5)
        var ready = false
        while !ready, ContinuousClock.now < deadline {
            ready = await (try? view.webView.evaluateJavaScript("document.readyState === 'complete' && window.__lwAudioInstalled__ === true")) as? Bool == true
            if !ready {
                try await Task.sleep(for: .milliseconds(10))
            }
        }
        #expect(ready)
        let initial = try await view.webView.callAsyncJavaScript(#"""
        window.frameFixture = {
            markup: '<script>window.initialMuted = fixtureInitialMuted; window.initialVolume = fixtureInitialVolume;<\/script>',
            level: function (frame) {
                var w = frame.contentWindow;
                if (typeof w.__lwAudioDebugSnapshot__ === 'function') return w.__lwAudioDebugSnapshot__().media[0].nativeVolume;
                return w.sample.volume;
            },
            muted: function (frame) {
                var w = frame.contentWindow;
                if (typeof w.__lwAudioDebugSnapshot__ === 'function') return w.__lwAudioDebugSnapshot__().media[0].nativeMuted;
                return w.sample.muted;
            },
            add: async function (parent) {
                var f = parent.document.createElement('iframe');
                var loaded = new Promise(function (resolve) { f.onload = resolve; });
                f.srcdoc = this.markup;
                parent.document.body.appendChild(f);
                await loaded;
                return f;
            },
            wait: async function (frames, level, muted) {
                var deadline = Date.now() + 800;
                while (Date.now() < deadline) {
                    if (frames.every(f => Math.abs(this.level(f) - level) < 0.00001 && this.muted(f) === muted)) return true;
                    await new Promise(resolve => setTimeout(resolve, 5));
                }
                return false;
            }
        };
        window.child = await frameFixture.add(window);
        window.nested = await frameFixture.add(child.contentWindow);
        const synchronized = await frameFixture.wait([child, nested], 0.28, true);
        return { synchronized: synchronized, childInitialMuted: child.contentWindow.initialMuted,
                 childInitialVolume: child.contentWindow.initialVolume, nestedInitialMuted: nested.contentWindow.initialMuted };
        """#, arguments: [:], in: nil, contentWorld: .page)
        let initialState = try #require(initial as? [String: Any])
        #expect(initialState["synchronized"] as? Bool == true)
        #expect(initialState["childInitialMuted"] as? Bool == true)
        #expect(initialState["nestedInitialMuted"] as? Bool == true)
        #expect(initialState["childInitialVolume"] as? Double == 0)

        config.audioVolume = 0.5
        config.muteAudio = false
        view.apply(config)
        // An audio change reinstalls the baseline user scripts, dropping the fixture for the late iframe.
        view.webView.configuration.userContentController.addUserScript(fixtureScript)
        let updated = try await view.webView.callAsyncJavaScript(#"""
        const hot = await frameFixture.wait([child, nested], 0.4, false);
        window.late = await frameFixture.add(window);
        const lateSynchronized = await frameFixture.wait([child, nested, late], 0.4, false);
        // These are actual cross-window messages, not a synthetic MessageEvent with a forged source.
        late.contentWindow.eval("parent.frames[0].postMessage({__lwMasterAudio__: 'state', volume: 0.9, muted: false}, '*')");
        nested.contentWindow.postMessage({__lwMasterAudio__: 'state', volume: 0.9, muted: false}, '*');
        await new Promise(resolve => setTimeout(resolve, 30));
        return { hot: hot, late: lateSynchronized, lateInitialMuted: late.contentWindow.initialMuted,
                 childLevel: frameFixture.level(child), nestedLevel: frameFixture.level(nested) };
        """#, arguments: [:], in: nil, contentWorld: .page)
        let updatedState = try #require(updated as? [String: Any])
        #expect(updatedState["hot"] as? Bool == true)
        #expect(updatedState["late"] as? Bool == true)
        #expect(updatedState["lateInitialMuted"] as? Bool == true)
        let childLevel = try #require(updatedState["childLevel"] as? Double)
        let nestedLevel = try #require(updatedState["nestedLevel"] as? Double)
        #expect(abs(childLevel - 0.4) < 0.00001)
        #expect(abs(nestedLevel - 0.4) < 0.00001)
    }

    private func makeAudioControllerContext() throws -> JSContext {
        let context = try #require(JSContext())
        context.evaluateScript("""
        var window = this;
        var document = { body: null, querySelectorAll: function () { return []; } };
        function AudioNode(context) { this.context = context; }
        AudioNode.prototype.connect = function (node) { return node; };
        function AudioDestinationNode(context) { AudioNode.call(this, context); }
        AudioDestinationNode.prototype = Object.create(AudioNode.prototype);
        function AudioContext() {
            this.state = 'running';
            this.listeners = [];
            this.realDestination = new AudioDestinationNode(this);
        }
        Object.defineProperty(AudioContext.prototype, 'destination', {
            configurable: true,
            get: function () { return this.realDestination; }
        });
        AudioContext.prototype.createGain = function () {
            var node = new AudioNode(this);
            node.gain = { value: 1 };
            return node;
        };
        AudioContext.prototype.addEventListener = function (_, listener) { this.listeners.push(listener); };
        AudioContext.prototype.removeEventListener = function (_, listener) {
            this.listeners = this.listeners.filter(function (value) { return value !== listener; });
        };
        AudioContext.prototype.close = function () {
            this.state = 'closed';
            this.listeners.slice().forEach(function (listener) { listener(); });
        };
        AudioContext.prototype.suspend = function () { this.state = 'suspended'; };
        AudioContext.prototype.resume = function () { this.state = 'running'; };
        """)
        context.evaluateScript(HTMLWallpaperRuntimeScript.masterAudioController(
            initialVolume: 0.5, initialMuted: false
        ))
        #expect(context.exception == nil)
        return context
    }
}

@Suite("HTML navigation generation ownership")
struct HTMLNavigationGenerationStateTests {
    @Test("A retired navigation cannot complete its replacement generation")
    func retiredNavigationCannotPublish() {
        var state = HTMLNavigationGenerationState()
        let original = NSObject()
        let replacement = NSObject()

        state.registerHostNavigation(original, generation: 1)
        state.registerHostNavigation(replacement, generation: 2)

        let staleHostConsumed = state.consumeIfCurrent(original, currentGeneration: 2)
        let currentHostConsumed = state.consumeIfCurrent(replacement, currentGeneration: 2)
        #expect(!staleHostConsumed)
        #expect(currentHostConsumed)
    }
}

@Suite("HTML preparation retry generation")
@MainActor
struct HTMLPreparationRetryGenerationTests {
    @Test("A blank document cannot publish a requested remote wallpaper")
    func blankRemoteDocumentIsNotReady() async throws {
        let view = HTMLWallpaperView(frame: CGRect(x: 0, y: 0, width: 64, height: 64))
        defer { view.cleanup() }
        let url = try #require(URL(string: "https://example.com/wallpaper"))
        view.lastSource = .url(url)
        let navigation = try #require(view.webView.loadHTMLString("", baseURL: nil))
        view.navigationGenerationState.registerHostNavigation(navigation, generation: view.preparationGeneration)
        view.webView(view.webView, didFinish: navigation)
        #expect(view.completedNavigationGeneration == nil)
        #expect(view.failedPreparationGeneration == view.preparationGeneration)
        #expect(await view.prepareForDisplay(timeout: .milliseconds(100)) == .failed)
    }
}

@Suite("Ambient HTML user retry")
@MainActor
struct AmbientHTMLUserRetryTests {
    @Test("A page that crashes after every successful load reports rendererCrashed once the budget is spent")
    func crashAfterEachFinishExhaustsRetryBudget() throws {
        let view = HTMLWallpaperView(frame: CGRect(x: 0, y: 0, width: 32, height: 32))
        defer { view.cleanup() }
        var config = HTMLConfig.default
        config.maxRetries = 3
        view.lastAppliedConfig = config
        var errorCount = 0
        var causeCodes: [String] = []
        view.onError = { _ in errorCount += 1 }
        view.onFailureCause = { cause in
            if let cause {
                causeCodes.append(cause.code)
            }
        }

        // A bare `WKNavigation()` has no backing navigation and crashes the host when released.
        let navigationSource = WKWebView()
        for round in 1 ... 4 {
            let navigation = try #require(navigationSource.loadHTMLString("", baseURL: nil))
            view.navigationGenerationState.registerHostNavigation(
                navigation,
                generation: view.preparationGeneration
            )
            view.webView(view.webView, didFinish: navigation)
            view.webViewWebContentProcessDidTerminate(view.webView)
            if round < 4 {
                #expect(errorCount == 0, "round \(round) reported before the retry budget was spent")
                #expect(view.reloadScheduler.hasScheduledRetry, "round \(round) did not schedule a reload")
            }
        }

        #expect(errorCount == 1)
        #expect(causeCodes == [WebFailureCause.rendererCrashed().code])
    }

    @Test("Readiness from an older generation leaves a newer generation's error in place", .timeLimit(.minutes(1)))
    func olderReadinessKeepsNewerError() async throws {
        let (view, session) = Self.wiredHTMLSession()
        defer { session.cleanup() }
        view.loadSource(.inline("<body>ready</body>"))
        try await Self.waitForFinish(of: view)
        let older = view.preparationGeneration

        view.reloadCurrentSource()
        view.handleNavigationResponse(Self.serverError, isForMainFrame: true, currentURL: nil)
        view.onReady?(older)

        #expect(session.runtimeError != nil, "an older generation's readiness cleared a newer failure")
        #expect(session.summary.activity == .error)
    }

    private static let serverError = HTTPURLResponse(
        url: URL(string: "https://wallpaper.invalid/")!, statusCode: 500, httpVersion: nil, headerFields: nil
    )!

    /// Wired the way the session builder wires a real HTML wallpaper.
    private static func wiredHTMLSession() -> (HTMLWallpaperView, AmbientWallpaperSession) {
        let view = HTMLWallpaperView(frame: CGRect(x: 0, y: 0, width: 32, height: 32), initialEphemeral: true)
        let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: true)
        window.contentView = view
        let session = AmbientWallpaperSession(window: window, wallpaperType: .html, performanceTarget: view)
        view.onError = { [weak session] in session?.recordRuntimeError($0) }
        view.onFailureCause = { [weak session] in session?.recordLoadFailureCause($0) }
        return (view, session)
    }

    private static func waitForFinish(of view: HTMLWallpaperView) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while view.completedNavigationGeneration != view.preparationGeneration, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(view.completedNavigationGeneration == view.preparationGeneration, "the inline page never finished loading")
    }
}

@Suite("HTML wallpaper compatibility policy")
struct HTMLWallpaperCompatibilityPolicyTests {
    @Test("DPR-aware Wallpaper Engine folders stay in CSS-point layout")
    func dprAwareWallpaperEngineFolderStaysInCSSPointLayout() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("LWCompatibility-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        try Data("""
        <html>
        <script>
        const renderer = new THREE.WebGLRenderer();
        renderer.setSize(window.innerWidth, window.innerHeight);
        renderer.setPixelRatio(window.devicePixelRatio);
        </script>
        </html>
        """.utf8).write(to: folder.appendingPathComponent("index.html"))
        try Data("{}".utf8).write(to: folder.appendingPathComponent("project.json"))
        let bookmark = try folder.bookmarkData(
            options: [],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )

        let result = HTMLWallpaperCompatibilityPolicy.runtimeConfig(
            source: .folder(bookmarkData: bookmark, indexFileName: "index.html"),
            config: .default,
            trustedOrigins: Set<TrustedHTMLOrigin>()
        )

        #expect(!result.config.physicalPixelLayout)
        #expect(!result.enabledPhysicalPixelLayout)
    }
}

private final class FakeURLSchemeTask: NSObject, WKURLSchemeTask, @unchecked Sendable {
    let request: URLRequest
    private let onReceiveResponse: (@Sendable () -> Void)?
    private let lock = NSLock()
    private var _receivedResponse: URLResponse?
    private var _receivedData: [Data] = []
    private var _didFinishCalled = false
    private var _failedError: Error?

    init(request: URLRequest, onReceiveResponse: (@Sendable () -> Void)? = nil) {
        self.request = request
        self.onReceiveResponse = onReceiveResponse
    }

    var receivedResponse: URLResponse? {
        lock.lock(); defer { lock.unlock() }
        return _receivedResponse
    }

    var totalReceivedBytes: Int {
        lock.lock(); defer { lock.unlock() }
        return _receivedData.reduce(0) { $0 + $1.count }
    }

    var didFinishCalled: Bool {
        lock.lock(); defer { lock.unlock() }
        return _didFinishCalled
    }

    var failedError: Error? {
        lock.lock(); defer { lock.unlock() }
        return _failedError
    }

    func didReceive(_ response: URLResponse) {
        lock.lock()
        _receivedResponse = response
        lock.unlock()
        onReceiveResponse?()
    }

    func didReceive(_ data: Data) {
        lock.lock(); defer { lock.unlock() }
        _receivedData.append(data)
    }

    func didFinish() {
        lock.lock(); defer { lock.unlock() }
        _didFinishCalled = true
    }

    func didFailWithError(_ error: Error) {
        lock.lock(); defer { lock.unlock() }
        _failedError = error
    }
}
