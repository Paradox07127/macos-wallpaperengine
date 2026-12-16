import Foundation
import JavaScriptCore
@testable import LiveWallpaper
import Testing

@Suite("Wallpaper Engine web property bridge")
struct WallpaperEngineWebPropertyBridgeTests {
    @Test("A project.json over the size cap is refused")
    func oversizedManifestIsRefused() throws {
        let padding = String(repeating: "a", count: 5 * 1024 * 1024)
        let folder = try makeProjectFolder(manifest: """
        {
          "file": "index.html",
          "type": "Web",
          "description": "\(padding)",
          "general": { "properties": { "flag": { "type": "bool", "text": "Flag", "value": true } } }
        }
        """)
        defer { try? FileManager.default.removeItem(at: folder) }

        #expect(WallpaperEngineWebPropertyBridge.parseSchema(forFolder: folder) == nil)
    }

    @Test("Hot apply only sends Wallpaper Engine properties whose effective value changed")
    func hotApplyOnlySendsChangedProperties() throws {
        let schema = try WallpaperEngineProjectPropertySchema.parse(data: Data("""
        {
          "file": "index.html",
          "type": "Web",
          "general": {
            "properties": {
              "dialogx": { "type": "slider", "text": "Dialog X", "value": 33, "min": 0, "max": 100, "step": 0.1 },
              "dialogy": { "type": "slider", "text": "Dialog Y", "value": 53, "min": 0, "max": 100, "step": 0.1 },
              "modelresolution": { "type": "combo", "text": "Model Resolution", "value": "8k" }
            }
          }
        }
        """.utf8))

        let script = try #require(WallpaperEngineWebPropertyBridge.applyScript(
            schema: schema,
            previousOverrides: ["dialogx": .number(33)],
            overrides: ["dialogx": .number(34)]
        ))

        #expect(script.contains("\"dialogx\":{\"value\":34}"))
        #expect(!script.contains("dialogy"))
        #expect(!script.contains("modelresolution"))
    }

    @Test("Clearing a picked file sends an empty string, not a dropped key")
    func clearingAPickedFileSendsAnEmptyString() throws {
        let schema = try WallpaperEngineProjectPropertySchema.parse(data: Data("""
        {
          "file": "index.html",
          "type": "Web",
          "general": {
            "properties": {
              "image": { "type": "file", "text": "Custom Image", "fileType": "image" }
            }
          }
        }
        """.utf8))

        let script = try #require(WallpaperEngineWebPropertyBridge.applyScript(
            schema: schema,
            previousOverrides: ["image": .string("/Users/me/pic.jpg")],
            overrides: [:]
        ))

        #expect(script.contains("\"image\":{\"value\":\"\"}"))
    }

    @Test("Layout-only rows are never delivered to the page as properties")
    func layoutRowsAreNotDelivered() throws {
        let schema = try WallpaperEngineProjectPropertySchema.parse(data: Data("""
        {
          "general": {
            "properties": {
              "flag": { "type": "bool", "text": "Flag", "value": true },
              "heading": { "type": "title", "text": "Heading", "value": "" },
              "note": { "type": "text", "text": "Note", "value": "" },
              "logo": { "type": "image", "image": "assets/logo.png", "value": "" },
              "rule": { "type": "divider", "style": "fade", "value": "" },
              "block": { "type": "group", "text": "Block", "value": "" },
              "blockend": { "type": "groupend" }
            }
          }
        }
        """.utf8))

        let script = try #require(WallpaperEngineWebPropertyBridge.bootstrapScript(schema: schema))
        #expect(script.contains("{\"flag\":{\"value\":true}}"))
        for key in ["heading", "note", "logo", "rule", "block", "blockend"] {
            #expect(!script.contains("\"\(key)\""), "\(key) was delivered to the page as a property")
        }
    }

    /// A single hanging subresource keeps `load` from ever firing. Before delivery waited for
    /// load it always arrived at documentEnd, so the wait needs a bound or the wallpaper is
    /// permanently unconfigured.
    @Test("A document that never finishes loading is still delivered to, once")
    func hangingDocumentIsStillDeliveredToOnce() throws {
        let context = try makeBootstrapContext(readyState: "loading")

        context.evaluateScript(bootstrapScriptForOneBoolProperty())
        #expect(context.evaluateScript("deliveries.length")?.toInt32() == 0)

        context.evaluateScript("fireTimeouts();")
        #expect(context.evaluateScript("deliveries.length")?.toInt32() == 1)

        // A late `load` must not deliver a second time.
        context.evaluateScript("fireLoad();")
        #expect(context.evaluateScript("deliveries.length")?.toInt32() == 1)
        #expect(context.exception == nil)
    }

    /// A page may re-assign the listener from inside `applyUserProperties` (`window.wallpaperPropertyListener = this`).
    /// The setter delivers again; before `delivered` was set that recursed until the stack overflowed.
    @Test("Re-assigning the listener during delivery delivers once")
    func listenerReassignmentDuringDeliveryDoesNotRecurse() throws {
        let context = try makeBootstrapContext(readyState: "complete")
        context.evaluateScript("""
        var calls = 0;
        window.wallpaperPropertyListener = {
            applyUserProperties: function (p) {
                calls++;
                if (calls > 50) { throw new Error('recursion'); }
                window.wallpaperPropertyListener = this;
                deliveries.push(p);
            }
        };
        """)
        context.evaluateScript(bootstrapScriptForOneBoolProperty())
        #expect(context.exception == nil)
        #expect(context.evaluateScript("calls")?.toInt32() == 1)
        #expect(context.evaluateScript("deliveries.length")?.toInt32() == 1)
    }

    /// A hot update that lands before `load` must not be overwritten when the bootstrap's delayed
    /// delivery finally fires with the values it captured at documentEnd.
    @Test("A hot update before load is not overwritten by the cold-start snapshot")
    func hotUpdateBeforeLoadSurvivesTheSnapshot() throws {
        let context = try makeBootstrapContext(readyState: "loading")
        context.evaluateScript(bootstrapScriptForOneBoolProperty())
        #expect(context.evaluateScript("deliveries.length")?.toInt32() == 0)

        let schema = try WallpaperEngineProjectPropertySchema.parse(data: Data("""
        { "general": { "properties": { "introanimation": { "type": "bool", "value": true } } } }
        """.utf8))
        let update = try #require(WallpaperEngineWebPropertyBridge.applyScript(
            schema: schema, previousOverrides: [:], overrides: ["introanimation": .bool(false)]
        ))
        context.evaluateScript(update)
        #expect(context.evaluateScript("deliveries.length")?.toInt32() == 1)
        #expect(context.evaluateScript("deliveries[0].introanimation.value")?.toBool() == false)

        context.evaluateScript("fireLoad();")
        let last = context.evaluateScript("deliveries[deliveries.length - 1].introanimation.value")?.toBool()
        #expect(last == false, "the delayed cold-start delivery re-sent the documentEnd value over the user's newer one")
        #expect(context.exception == nil)
    }

    private func bootstrapScriptForOneBoolProperty() -> String {
        let schema = try? WallpaperEngineProjectPropertySchema.parse(data: Data("""
        {
          "general": { "properties": { "introanimation": { "type": "bool", "value": true } } }
        }
        """.utf8))
        return schema.flatMap { WallpaperEngineWebPropertyBridge.bootstrapScript(schema: $0) } ?? ""
    }

    private func makeBootstrapContext(readyState: String) throws -> JSContext {
        let context = try #require(JSContext())
        context.evaluateScript("""
        var window = this;
        var deliveries = [];
        var loadHandlers = [];
        var document = { readyState: '\(readyState)' };
        window.addEventListener = function (type, handler) {
            if (type === 'load') loadHandlers.push(handler);
        };
        window.requestAnimationFrame = function () { return 1; };
        var pendingTimeouts = [];
        window.setTimeout = function (callback) { pendingTimeouts.push(callback); return pendingTimeouts.length; };
        function fireTimeouts() {
            var due = pendingTimeouts.slice();
            pendingTimeouts = [];
            for (var i = 0; i < due.length; i++) due[i]();
        }
        function fireLoad() {
            document.readyState = 'complete';
            var handlers = loadHandlers.slice();
            for (var i = 0; i < handlers.length; i++) handlers[i]();
        }
        window.wallpaperPropertyListener = {
            applyUserProperties: function (p) { deliveries.push(p); }
        };
        """)
        return context
    }

    private func makeProjectFolder(manifest: String) throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("WPEWebPropertyBridgeTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try manifest.data(using: .utf8)?.write(to: folder.appendingPathComponent("project.json"))
        return folder
    }
}
