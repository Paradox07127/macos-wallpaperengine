import AppKit
import LiveWallpaperCore
import SwiftUI
import UniformTypeIdentifiers

struct AppExceptionsSheet: View {
    @Binding var rules: [ApplicationPerformanceRule]
    let onChange: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            header
            content
            footer
        }
        .frame(minWidth: 480, idealWidth: 540, maxWidth: 720, minHeight: 340, idealHeight: 440, maxHeight: 640)
    }

    private var header: some View {
        SheetHeader(
            title: "Application Pause Rules"
        )
        .padding(DesignTokens.Spacing.lg)
    }

    @ViewBuilder
    private var content: some View {
        if rules.isEmpty {
            IllustratedEmptyState(
                symbol: "app.badge.checkmark",
                title: "No apps added",
                primary: EmptyStateButtonAction("Add Application") { addApp() }
            )
        } else {
            List {
                ForEach($rules) { $rule in
                    ruleRow($rule)
                }
            }
            .listStyle(.inset)
        }
    }

    private func ruleRow(_ rule: Binding<ApplicationPerformanceRule>) -> some View {
        HStack(spacing: 10) {
            Image(nsImage: Self.icon(forBundleID: rule.wrappedValue.bundleID))
                .resizable()
                .frame(width: 24, height: 24)
            Text(verbatim: rule.wrappedValue.displayName)
                .marqueeOnHover(truncationMode: .tail)
            Spacer(minLength: 8)
            Picker("", selection: Binding(
                get: { rule.wrappedValue.trigger },
                set: { rule.wrappedValue.trigger = $0; onChange() }
            )) {
                Text("When frontmost").tag(ApplicationPerformanceRule.Trigger.frontmost)
                Text("While running").tag(ApplicationPerformanceRule.Trigger.running)
                Text("Mute when frontmost").tag(ApplicationPerformanceRule.Trigger.muteWhileFrontmost)
            }
            .labelsHidden()
            .fixedSize()
            .accessibilityLabel(Text("Pause trigger for \(rule.wrappedValue.displayName)"))
            Button {
                removeRule(rule.wrappedValue)
            } label: {
                Image(systemName: "minus.circle")
            }
            .buttonStyle(.borderless)
            .help(Text("Remove \(rule.wrappedValue.displayName)"))
            .accessibilityLabel(Text("Remove \(rule.wrappedValue.displayName)"))
        }
        .padding(.vertical, 2)
        .contextMenu {
            Button("Remove") { removeRule(rule.wrappedValue) }
        }
    }

    private func removeRule(_ rule: ApplicationPerformanceRule) {
        rules.removeAll { $0.bundleID == rule.bundleID }
        onChange()
    }

    private var footer: some View {
        SheetFooterBar(
            primaryTitle: "Done",
            primaryAction: onDismiss
        ) {
            if !rules.isEmpty {
                GlassIconButton("plus", size: .regular) {
                    addApp()
                }
                .help(Text("Add an application"))
                .accessibilityLabel(Text("Add an application"))
            }
        }
    }

    private func addApp() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "Add", bundle: .appLanguage, comment: "Open-panel confirm button to add the chosen app to the exceptions list.")
        guard panel.runModal() == .OK,
              let url = panel.url,
              let bundleID = Bundle(url: url)?.bundleIdentifier,
              !rules.contains(where: { $0.bundleID == bundleID }) else { return }
        let name = FileManager.default.displayName(atPath: url.path)
            .replacingOccurrences(of: ".app", with: "")
        rules.append(ApplicationPerformanceRule(bundleID: bundleID, displayName: name, trigger: .frontmost))
        onChange()
    }

    private static func icon(forBundleID id: String) -> NSImage {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        return NSWorkspace.shared.icon(for: .applicationBundle)
    }
}
