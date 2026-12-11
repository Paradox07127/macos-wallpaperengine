import AppKit
import LiveWallpaperCore
import SwiftUI

enum HTMLPreviewKey {
    /// Process-local: `hashValue` changes every launch, so this key must never be persisted.
    static func key(for source: HTMLSource, config: HTMLConfig) -> String {
        let sourceKey = switch source {
        case .url(let url):
            "html.url::" + url.absoluteString
        case .file(let bookmark):
            "html.file::" + String(bookmark.hashValue)
        case .folder(let bookmark, let index):
            "html.folder::" + String(bookmark.hashValue) + "::" + index
        case .inline(let html):
            "html.inline::" + String(html.hashValue)
        }
        return sourceKey + "::config::" + configurationFingerprint(config)
    }

    @MainActor
    static func fetchSnapshot(
        for source: HTMLSource,
        config: HTMLConfig,
        cacheKey: String
    ) async -> NSImage? {
        let trustedOrigins = TrustedHostStore.shared.originSet
        guard let effectiveConfig = await PreviewWorkGate.shared.runDetached({
            HTMLWallpaperCompatibilityPolicy.runtimeConfig(
                source: source, config: config, trustedOrigins: trustedOrigins
            ).config
        }), !Task.isCancelled else { return nil }
        switch source {
        case .url(let url):
            return await WallpaperThumbnailService.shared.htmlSnapshotImage(
                request: HTMLSnapshotRequest(
                    source: source,
                    loadURL: url,
                    cacheKey: cacheKey,
                    effectiveConfig: effectiveConfig,
                    localReadAccessRoot: nil
                )
            )
        case .file(let bookmarkData):
            return await snapshotFromBookmark(
                source: source,
                bookmarkData: bookmarkData,
                appendingIndex: nil,
                cacheKey: cacheKey,
                effectiveConfig: effectiveConfig
            )
        case .folder(let bookmarkData, let indexFileName):
            return await snapshotFromBookmark(
                source: source,
                bookmarkData: bookmarkData,
                appendingIndex: indexFileName,
                cacheKey: cacheKey,
                effectiveConfig: effectiveConfig
            )
        case .inline:
            return nil
        }
    }

    @MainActor
    private static func snapshotFromBookmark(
        source: HTMLSource,
        bookmarkData: Data,
        appendingIndex: String?,
        cacheKey: String,
        effectiveConfig: HTMLConfig
    ) async -> NSImage? {
        guard let resolved = await LibraryContentLocator.resolvePreviewBookmark(bookmarkData),
              !Task.isCancelled else { return nil }
        let url = resolved.url
        let didStart = url.startAccessingSecurityScopedResource()
        defer { if didStart { url.stopAccessingSecurityScopedResource() } }

        let target: URL
        if let index = appendingIndex {
            target = url.appendingPathComponent(index)
            guard await PreviewWorkGate.shared.runDetached({
                FileManager.default.fileExists(atPath: target.path)
            }) == true, !Task.isCancelled else { return nil }
        } else {
            target = url
        }
        return await WallpaperThumbnailService.shared.htmlSnapshotImage(
            request: HTMLSnapshotRequest(
                source: source,
                loadURL: target,
                cacheKey: cacheKey,
                effectiveConfig: effectiveConfig,
                localReadAccessRoot: HTMLSnapshotRequest.localReadAccessRoot(for: source, resolvedURL: url)
            )
        )
    }

    private static func configurationFingerprint(_ config: HTMLConfig) -> String {
        let encoder = JSONEncoder()
        // Without `.sortedKeys` the key order varies between encodes of one value, so the key would flap.
        encoder.outputFormatting = .sortedKeys
        guard let data = try? encoder.encode(config) else {
            return String(describing: config)
        }
        // Process-local cache, so Swift's per-process randomized hash is fine and
        // avoids retaining large WPE properties in every key.
        return String(data.hashValue)
    }
}

struct HTMLRenderingDiagnosticsGrid: View {
    let diagnostics: HTMLRenderingDiagnostics

    private let columns = [
        GridItem(.adaptive(minimum: 172), spacing: DesignTokens.Spacing.md, alignment: .leading)
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
            HStack(spacing: DesignTokens.Spacing.xs) {
                Image(systemName: "ruler")
                    .imageScale(.small)
                Text("Web Rendering")
                    .font(DesignTokens.Typography.captionEmphasized)
            }

            LazyVGrid(columns: columns, alignment: .leading, spacing: 3) {
                diagnosticCell("Measurement", diagnostics.measurementText)
                diagnosticCell("Points", diagnostics.pointSizeText)
                diagnosticCell("Backing", diagnostics.backingPixelSizeText)
                diagnosticCell("Scale", diagnostics.scaleText)
                diagnosticCell("Viewport", diagnostics.viewportText)
                // "DPR" stays verbatim: it is the web platform's own acronym for
                // `window.devicePixelRatio`, not prose.
                diagnosticCell(verbatimLabel: "DPR", diagnostics.devicePixelRatioText)
                diagnosticCell("Mode", diagnostics.modeText)
            }
        }
        .frame(maxWidth: 360, alignment: .leading)
    }

    private func diagnosticCell(_ label: LocalizedStringKey, _ value: String) -> some View {
        cell(label: Text(label), value: value)
    }

    private func diagnosticCell(verbatimLabel: String, _ value: String) -> some View {
        cell(label: Text(verbatim: verbatimLabel), value: value)
    }

    private func cell(label: Text, value: String) -> some View {
        HStack(spacing: DesignTokens.Spacing.xs) {
            label
                .font(DesignTokens.Typography.badge)
                .opacity(0.65)
            Text(verbatim: value)
                .font(DesignTokens.Typography.metric)
            Spacer(minLength: 0)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.8)
    }
}

@MainActor
struct HTMLRenderingDiagnostics {
    let measurementText: String
    let pointSizeText: String
    let backingPixelSizeText: String
    let scaleText: String
    let viewportText: String
    let devicePixelRatioText: String
    let modeText: String

    init(screen: Screen, source: HTMLSource?, config: HTMLConfig) {
        let geometry = Self.currentGeometry(for: screen)
        let scaleX = geometry.pointSize.width > 0
            ? geometry.backingPixelSize.width / geometry.pointSize.width
            : screen.nsScreen.backingScaleFactor
        let scaleY = geometry.pointSize.height > 0
            ? geometry.backingPixelSize.height / geometry.pointSize.height
            : screen.nsScreen.backingScaleFactor
        let usesPhysicalPixels = Self.effectivePhysicalPixelLayout(source: source, config: config)
        let viewportSize = usesPhysicalPixels ? geometry.backingPixelSize : geometry.pointSize

        // Localized here rather than at the label: the overlay renders these
        // verbatim because its other cells are raw measurements.
        measurementText = geometry.usesLiveView
            ? String(localized: "Live view", bundle: .appLanguage, comment: "Web rendering diagnostics: what was measured.")
            : String(localized: "Screen frame", bundle: .appLanguage, comment: "Web rendering diagnostics: what was measured.")
        pointSizeText = Self.pointSizeText(geometry.pointSize)
        backingPixelSizeText = Self.pixelSizeText(geometry.backingPixelSize)
        scaleText = Self.scalePairText(x: scaleX, y: scaleY, suffix: true)
        viewportText = Self.cssViewportText(viewportSize)
        devicePixelRatioText = String(
            format: String(localized: "%@ (native)", bundle: .appLanguage, comment: "Web rendering diagnostics: a device pixel ratio that matches the display's own."),
            Self.scalePairText(x: scaleX, y: scaleY, suffix: false)
        )
        modeText = if usesPhysicalPixels {
            if config.physicalPixelLayout {
                String(localized: "Physical pixels", bundle: .appLanguage, comment: "Web rendering diagnostics: canvas sizing mode.")
            } else {
                String(localized: "Physical pixels (auto)", bundle: .appLanguage, comment: "Web rendering diagnostics: canvas sizing mode chosen automatically.")
            }
        } else {
            String(localized: "CSS points", bundle: .appLanguage, comment: "Web rendering diagnostics: canvas sizing mode.")
        }
    }

    private static func currentGeometry(for screen: Screen) -> (
        pointSize: CGSize,
        backingPixelSize: CGSize,
        usesLiveView: Bool
    ) {
        if let contentView = screen.activeWallpaperWindow?.contentView {
            let bounds = contentView.bounds
            if bounds.width > 0, bounds.height > 0 {
                return (bounds.size, contentView.convertToBacking(bounds).size, true)
            }
        }

        let pointSize = screen.frame.size
        let scale = screen.nsScreen.backingScaleFactor
        return (
            pointSize,
            CGSize(width: pointSize.width * scale, height: pointSize.height * scale),
            false
        )
    }

    private static func effectivePhysicalPixelLayout(source: HTMLSource?, config: HTMLConfig) -> Bool {
        guard !config.physicalPixelLayout, let source else {
            return config.physicalPixelLayout
        }
        return HTMLWallpaperCompatibilityPolicy.shouldAutoEnablePhysicalPixelLayout(source)
    }

    private static func pointSizeText(_ size: CGSize) -> String {
        "\(pointLengthText(size.width))×\(pointLengthText(size.height)) pt"
    }

    private static func pixelSizeText(_ size: CGSize) -> String {
        "\(Int(size.width.rounded()))×\(Int(size.height.rounded())) px"
    }

    private static func cssViewportText(_ size: CGSize) -> String {
        "\(Int(size.width.rounded()))×\(Int(size.height.rounded())) CSS px"
    }

    private static func scalePairText(x: CGFloat, y: CGFloat, suffix: Bool) -> String {
        let xText = scaleValueText(x)
        let text: String = if abs(x - y) < 0.005 {
            xText
        } else {
            "\(xText) / \(scaleValueText(y))"
        }
        return suffix ? "\(text)×" : text
    }

    private static func pointLengthText(_ value: CGFloat) -> String {
        if abs(value.rounded() - value) < 0.05 {
            return "\(Int(value.rounded()))"
        }
        return String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), Double(value))
    }

    private static func scaleValueText(_ value: CGFloat) -> String {
        if abs(value.rounded() - value) < 0.005 {
            return "\(Int(value.rounded()))"
        }
        return String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), Double(value))
    }
}
