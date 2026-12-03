import Foundation
import LiveWallpaperCore

enum WallpaperEngineWebPropertyBridge {
    static func bootstrapScript(
        schema: WallpaperEngineProjectPropertySchema,
        overrides: [String: WallpaperEngineProjectPropertyValue] = [:]
    ) -> String? {
        guard let json = propertiesJSON(schema: schema, overrides: overrides) else {
            return nil
        }

        // The hook is installed at once, but delivery waits for `load`: Wallpaper Engine delivers
        // once the wallpaper is ready, and a page that builds its GL state in a load handler throws
        // if the listener runs at documentEnd — the throw then eats every property after it.
        return """
        (function () {
            // Shared with hot updates (`applyScript`): a change that lands before `load` replaces the
            // documentEnd value here, so the delayed cold-start delivery cannot resurrect it.
            var properties = window.__loomscreenPendingProperties = \(json);
            var delivered = false;
            var attempted = false;
            var delivering = false;
            var ready = false;
            function deliver(listener) {
                if (!ready || delivered || delivering) return;
                if (!listener || typeof listener.applyUserProperties !== 'function') return;
                attempted = true;
                delivering = true;
                try {
                    listener.applyUserProperties(properties);
                    delivered = true;
                } catch (error) {
                    // A throw before `load` is the timeout beating a page that builds its GL state in
                    // its load handler; `load` delivers again. After `load` the page had its chance.
                    delivered = document.readyState === 'complete';
                    console.error('Loomscreen failed to apply Wallpaper Engine properties', error);
                } finally {
                    delivering = false;
                }
            }
            // Installed before `load` on purpose: a page that assigns its listener later must still
            // be captured, including when `load` has already been missed. A page-defined accessor
            // keeps running: its getter/setter are wrapped, not replaced.
            try {
                var existing = Object.getOwnPropertyDescriptor(window, 'wallpaperPropertyListener');
                var current = window.wallpaperPropertyListener;
                var pageGet = existing && typeof existing.get === 'function' ? existing.get : null;
                var pageSet = existing && typeof existing.set === 'function' ? existing.set : null;
                Object.defineProperty(window, 'wallpaperPropertyListener', {
                    configurable: true,
                    get: function () { return pageGet ? pageGet.call(window) : current; },
                    set: function (value) {
                        current = value;
                        if (pageSet) pageSet.call(window, value);
                        deliver(pageGet ? pageGet.call(window) : value);
                    }
                });
            } catch (e) {}
            function becomeReady() {
                var firstCall = !ready;
                ready = true;
                deliver(window.wallpaperPropertyListener);
                if (!firstCall) return;
                // Short polling fallback for pages that mutate an already-defined property
                // instead of assigning to the window.
                var attempts = 0;
                function pollFallback() {
                    if (delivered || attempted) return;
                    deliver(window.wallpaperPropertyListener);
                    if (delivered || attempted) return;
                    if (attempts++ < 60) {
                        window.requestAnimationFrame(pollFallback);
                    }
                }
                pollFallback();
            }
            if (document.readyState === 'complete') {
                becomeReady();
            } else {
                window.addEventListener('load', becomeReady);
                // One hanging subresource can hold `load` forever. Before this bridge waited,
                // properties always arrived at documentEnd, so the wait has to be bounded.
                window.setTimeout(becomeReady, \(Self.readinessFallbackMilliseconds));
            }
        })();
        """
    }

    /// Long enough that a normally-loading page always wins the race.
    static let readinessFallbackMilliseconds = 10000

    static func applyScript(
        schema: WallpaperEngineProjectPropertySchema,
        previousOverrides: [String: WallpaperEngineProjectPropertyValue],
        overrides: [String: WallpaperEngineProjectPropertyValue]
    ) -> String? {
        let previousValues = schema.effectiveValues(overrides: previousOverrides)
        let currentValues = schema.effectiveValues(overrides: overrides)
        let changedKeys = Set(schema.properties.compactMap { property -> String? in
            previousValues[property.key] == currentValues[property.key] ? nil : property.key
        })
        guard !changedKeys.isEmpty,
              let json = propertiesJSON(
                  schema: schema,
                  overrides: overrides,
                  includingKeys: changedKeys
              ) else {
            return nil
        }

        return """
        (function () {
            var update = \(json);
            // Keep the bootstrap's pending table current so a delivery still waiting for `load` sends these values, not the documentEnd ones.
            var pending = window.__loomscreenPendingProperties;
            if (pending && typeof pending === 'object') {
                for (var key in update) { if (Object.prototype.hasOwnProperty.call(update, key)) pending[key] = update[key]; }
            }
            var listener = window.wallpaperPropertyListener;
            if (listener && typeof listener.applyUserProperties === 'function') {
                listener.applyUserProperties(update);
            }
        })();
        """
    }

    /// nil when `project.json` is missing, not a regular file inside `folderURL`, unreadable, over 4 MiB, or not NUL-free UTF-8.
    static func boundedProjectManifestData(inFolder folderURL: URL) -> Data? {
        let maxBytes = 4 * 1024 * 1024
        guard let manifestURL = ResourceUtilities.containedRegularFileURL(
                  folderURL.appendingPathComponent("project.json"), inside: folderURL
              ),
              let handle = try? FileHandle(forReadingFrom: manifestURL) else { return nil }
        defer { try? handle.close() }
        // read(upToCount:) returns nil at EOF, so an empty file reads as empty data.
        guard let data = try? handle.read(upToCount: maxBytes + 1) ?? Data(), data.count <= maxBytes,
              String(data: data, encoding: .utf8) != nil, !data.contains(0) else { return nil }
        return data
    }

    static func parseSchema(forFolder folderURL: URL) -> WallpaperEngineProjectPropertySchema? {
        guard let data = boundedProjectManifestData(inFolder: folderURL),
              let schema = try? WallpaperEngineProjectPropertySchema.parse(data: data),
              !schema.properties.isEmpty else {
            return nil
        }
        return schema
    }

    private static func propertiesJSON(
        schema: WallpaperEngineProjectPropertySchema,
        overrides: [String: WallpaperEngineProjectPropertyValue],
        includingKeys allowedKeys: Set<String>? = nil
    ) -> String? {
        guard !schema.properties.isEmpty else { return nil }

        let values = schema.effectiveValues(overrides: overrides)
        var payload: [String: Any] = [:]
        for property in schema.properties {
            if let allowedKeys, !allowedKeys.contains(property.key) {
                continue
            }
            let value: Any
            if let resolved = values[property.key]?.jsonObject {
                value = resolved
            } else if property.type.deliversEmptyStringWhenUnset {
                value = ""
            } else {
                continue
            }
            let wrapped: [String: Any] = ["value": value]
            guard JSONSerialization.isValidJSONObject(wrapped) else { continue }
            payload[property.key] = wrapped
        }

        guard !payload.isEmpty,
              JSONSerialization.isValidJSONObject(payload),
              let jsonData = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
              let json = String(data: jsonData, encoding: .utf8) else {
            return nil
        }

        return json
    }
}

private extension WallpaperEngineProjectPropertyValue {
    var jsonObject: Any? {
        switch self {
        case .bool(let value):
            return value
        case .number(let value):
            return value
        case .string(let value):
            return value
        }
    }
}
