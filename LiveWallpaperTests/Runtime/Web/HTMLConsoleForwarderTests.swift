import Foundation
import JavaScriptCore
@testable import LiveWallpaper
import Testing

/// JavaScriptCore has no `window.webkit`, no DOM events and no page `console`, so all three
/// are stubbed and recorded here.
private func makeConsoleContext(budget: Int = 200) throws -> JSContext {
    let context = try #require(JSContext())
    context.evaluateScript(
        """
        var window = this;
        var hostMessages = [];
        var originalCalls = [];
        window.webkit = {
            messageHandlers: {
                lwConsole: {
                    postMessage: function (payload) { hostMessages.push(payload); }
                }
            }
        };
        var console = {
            log: function () { originalCalls.push('log'); },
            info: function () { originalCalls.push('info'); },
            warn: function () { originalCalls.push('warn'); },
            error: function () { originalCalls.push('error'); },
            debug: function () { originalCalls.push('debug'); }
        };
        var domListeners = {};
        window.addEventListener = function (type, handler) { domListeners[type] = handler; };
        function fire(type, event) { if (domListeners[type]) domListeners[type](event); }
        """
    )
    context.evaluateScript(
        HTMLWallpaperRuntimeScript.consoleForwarder(
            messageName: HTMLWallpaperView.consoleMessageName,
            budget: budget
        )
    )
    return context
}

@Suite("HTML page console forwarder")
struct HTMLConsoleForwarderTests {
    @Test("A console.error reaches the host and still reaches the page's own console")
    func consoleErrorIsForwardedAndPassedThrough() throws {
        let context = try makeConsoleContext()

        context.evaluateScript("console.error('boom', 42);")

        #expect(context.evaluateScript("hostMessages.length")?.toInt32() == 1)
        #expect(context.evaluateScript("hostMessages[0].level")?.toString() == "error")
        #expect(context.evaluateScript("hostMessages[0].text")?.toString() == "boom 42")
        #expect(context.evaluateScript("originalCalls[0]")?.toString() == "error")
        #expect(context.exception == nil)
    }

    @Test("A circular argument is stringified instead of throwing")
    func circularArgumentDoesNotThrow() throws {
        let context = try makeConsoleContext()

        context.evaluateScript("var a = {}; a.self = a; console.log(a);")

        #expect(context.evaluateScript("hostMessages.length")?.toInt32() == 1)
        #expect(context.exception == nil)
    }
}
