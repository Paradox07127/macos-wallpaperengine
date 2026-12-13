#if !LITE_BUILD

import LiveWallpaperCore
import SwiftUI

struct WorkshopAPIKeySection: View {
    let services: WorkshopServices

    @State private var model: SteamWebAPIKeyEntryModel
    @State private var isEditing = false
    @State private var pendingDestructive: PendingDestructive?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(services: WorkshopServices) {
        self.services = services
        _model = State(initialValue: SteamWebAPIKeyEntryModel(services: services))
    }

    var body: some View {
        Section {
            SettingRow(
                icon: "key",
                iconColor: .orange,
                title: "Steam Web API key",
                subtitle: subtitle,
                info: "Optional. Adds ratings, authors, and faster search. Stored only on this Mac; requests go directly to Steam."
            ) {
                summaryControl
                    .fixedSize()
            }
            // Keep modifiers on the row so Form recognizes the Section.
            .animation(reduceMotion ? DesignTokens.Motion.reducedMotionFade : DesignTokens.Motion.disclosure, value: isEditing)
            .onChange(of: services.hasWebAPIKey, initial: true) { _, hasKey in
                isEditing = !hasKey
            }
            .confirmDestructive($pendingDestructive)

            if isEditing {
                editor
            }
        } header: {
            SettingsSearchSectionHeader("Steam Web API key (optional)", anchor: .workshopSetup)
        }
    }

    private var subtitle: LocalizedStringKey? {
        if services.apiKeyAccessDenied {
            return "Key access denied. Allow access in macOS or enter the key again."
        }

        if services.apiKeyRejected {
            return "Steam rejected the key. Enter a new key."
        }
        return nil
    }

    @ViewBuilder
    private var summaryControl: some View {
        if isEditing {
            if services.hasWebAPIKey {
                Button("Cancel") {
                    model.reset()
                    setEditing(false)
                }
            }
        } else if services.hasWebAPIKey {
            HStack(spacing: DesignTokens.Spacing.xs) {
                Button("Replace") { setEditing(true) }
                Button("Forget", role: .destructive) {
                    pendingDestructive = PendingDestructive(.forgetSteamWebAPIKey) {
                        Task {
                            await model.forget()
                            // The editor is where the deletion failure is shown.
                            if model.savingError != nil {
                                setEditing(true)
                            }
                        }
                    }
                }
                .destructiveControlTint()
                .help(Text(verbatim: WorkshopAPIKeyOwnershipInfo.forgetTooltip))
            }
        } else {
            Button("Set key") { setEditing(true) }
                .buttonStyle(.borderedProminent)
        }
    }

    private var editor: some View {
        SteamWebAPIKeyEditor(model: model, onSubmit: save)
            .padding(.vertical, DesignTokens.Spacing.xxs)
    }

    private func save() {
        Task {
            if await model.save() {
                model.reset()
                setEditing(false)
            }
        }
    }

    private func setEditing(_ editing: Bool) {
        withAnimation(reduceMotion ? DesignTokens.Motion.reducedMotionFade : DesignTokens.Motion.disclosure) {
            isEditing = editing
        }
    }
}
#endif
