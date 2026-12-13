import AppKit
import LiveWallpaperCore
import SwiftUI

extension GeneralSettingsView {
    @ViewBuilder
    var advancedSection: some View {
        Section {
            SettingRow(
                icon: "doc.on.doc",
                iconColor: DesignTokens.Colors.accent,
                title: "Copy Diagnostic Summary",
                info: "Copy a sanitized system and runtime summary."
            ) {
                CopyDiagnosticSummaryButton(copy: copyDiagnosticsSummary)
            }

            SettingRow(
                icon: "square.and.arrow.up",
                iconColor: DesignTokens.Colors.accent,
                title: "Export Diagnostics",
                info: "Save a sanitized diagnostic report as a text file."
            ) {
                Button("Export") { beginDiagnosticsExport() }
                    .fixedSize()
                    .accessibilityLabel(Text("Export diagnostics"))
            }

            SettingRow(
                icon: "doc.text.magnifyingglass",
                iconColor: .orange,
                title: "Log Files"
            ) {
                ExternalLinkButton("Show in Finder") { revealLogFolder() }
                    .fixedSize()
                    .accessibilityLabel(Text("Show logs in Finder"))
            }

            #if !LITE_BUILD
            SettingRow(
                icon: "cpu",
                iconColor: .indigo,
                title: "Multithreaded rendering",
                info: "Scene wallpapers only. Disable for troubleshooting; changes reload wallpapers."
            ) {
                Toggle("", isOn: $offMainRenderEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .onChange(of: offMainRenderEnabled) { _, _ in screenManager.reloadAllScreens() }
                    .accessibilityLabel(Text("Multithreaded rendering"))
                    .accessibilityHint(Text("Scene wallpapers only. Disable for troubleshooting; changes reload wallpapers."))
            }
            #endif

            #if !MAS_BUILD
            SettingRow(
                icon: "chart.bar.xaxis",
                iconColor: .gray,
                title: "Share anonymous hardware info",
                info: "Up to once a week, update checks include your Mac model, processor, memory, macOS version, language, and display count and resolution range. No identifiers are sent. Used to tune resource use."
            ) {
                Toggle("", isOn: $sendsHardwareProfile)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .onChange(of: sendsHardwareProfile) { _, enabled in
                        SparkleUpdaterController.shared.sendsSystemProfile = enabled
                    }
                    .accessibilityLabel(Text("Share anonymous hardware info"))
                    .accessibilityHint(Text("Up to once a week, update checks include your Mac model, processor, memory, macOS version, language, and display count and resolution range. No identifiers are sent. Used to tune resource use."))
            }
            #endif

            SettingRow(
                icon: "arrow.counterclockwise",
                iconColor: DesignTokens.Colors.Status.danger,
                title: "Reset All Settings",
                subtitle: "Restore global preferences, per-display setup, bookmarks, and schemes to their defaults."
            ) {
                Button("Reset", role: .destructive) { confirmResetAllSettings() }
                    .destructiveControlTint()
                    .fixedSize()
                    .accessibilityLabel(Text("Reset all settings"))
            }
        } header: {
            Text("Advanced", comment: "Section header for diagnostics and developer settings.")
                .font(DesignTokens.Typography.sectionTitle)
        }
    }

    private func confirmResetAllSettings() {
        #if MAS_BUILD
        let action = DestructiveAction.resetAllSettings(
            sceneCapable: screenManager.featureCatalog.isEnabled(.scene), mentionsAerialsAndAI: false
        )
        #else
        let action = DestructiveAction.resetAllSettings(sceneCapable: screenManager.featureCatalog.isEnabled(.scene))
        #endif
        pendingDestructive = PendingDestructive(
            action,
            alternative: { beginExportFromAlert() },
            perform: { performResetAllSettings() }
        )
    }

    private func performResetAllSettings() {
        SettingsManager.shared.cleanAllSettings()

        adopt(reloadAfterSettingsReplacement())
    }

    func presentBugReport() {
        pendingBugReport = makeDiagnosticsReport()
    }

    private func copyDiagnosticsSummary() -> Bool {
        let report = makeDiagnosticsReport()
        NSPasteboard.general.clearContents()
        return NSPasteboard.general.setString(report.diagnosticMarkdown, forType: .string)
    }

    private func beginDiagnosticsExport() {
        diagnosticsDocument = DiagnosticDocument(text: makeDiagnosticsReport().diagnosticMarkdown)
        isPresentingDiagnosticsExporter = true
    }

    private func makeDiagnosticsReport() -> BugReport {
        BugReporter.makeReport(activeWallpapers: activeWallpapers)
    }

    private var activeWallpapers: [String] {
        screenManager.screens.compactMap { screen in
            guard let kind = screenManager.wallpaperSummary(for: screen).wallpaperType?.rawValue else { return nil }
            let identity = screenManager.wallpaperOriginTitle(for: screen) ?? screenManager.wallpaperDisplayName(for: screen) ?? ""
            return identity.isEmpty ? "screen \(screen.id): \(kind)" : "screen \(screen.id): \(kind) — \(identity)"
        }
    }

    private func revealLogFolder() {
        if let logURL = Logger.persistentLogFileURL {
            NSWorkspace.shared.activateFileViewerSelecting([logURL])
            return
        }
        let dir = URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Library/Logs/LiveWallpaper", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(dir)
    }
}

private struct CopyDiagnosticSummaryButton: View {
    let copy: () -> Bool
    @State private var didCopy = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button {
            didCopy = copy()
            guard didCopy else { return }
            AccessibilityNotification.Announcement(String(localized: "Copied", bundle: .appLanguage)).post()
        } label: {
            if didCopy {
                Text("Copied")
            } else {
                Text("Copy")
            }
        }
        .fixedSize()
        .accessibilityLabel(Text("Copy diagnostic summary"))
        .animation(DesignTokens.motion(reduceMotion, DesignTokens.Motion.stateChange), value: didCopy)
        .task(id: didCopy) {
            guard didCopy else { return }
            try? await Task.sleep(for: .seconds(2))
            didCopy = false
        }
    }
}
