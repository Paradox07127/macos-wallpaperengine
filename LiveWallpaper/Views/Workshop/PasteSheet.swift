#if !LITE_BUILD
import LiveWallpaperCore
import SwiftUI

struct PasteSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(SteamCMDDoctorService.self) private var doctor
    @State private var model = WorkshopPasteQueueModel()
    @State private var downloads = WorkshopDownloadCoordinator.shared
    @State private var queue = WorkshopDownloadQueue.shared
    @State private var toastVisible = false
    @State private var pendingDestructive: PendingDestructive?
    @State private var confirmsClearQueue = false
    @State private var confirmsDiscard = false
    @FocusState private var textFieldIsFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.md) {
                SteamSheetHeader(
                    icon: "tray.and.arrow.down.fill",
                    title: "Add from Steam Workshop",
                    iconTint: .accentColor
                )
                pasteArea
                SteamDownloadBlockerBanner()
            }
            .padding(.horizontal, DesignTokens.Settings.formHorizontalMargin)
            .padding(.top, DesignTokens.Settings.formVerticalMargin)
            .padding(.bottom, DesignTokens.Spacing.md)

            queueHeader
            queueArea

            // Queue actions commit immediately; Done closes without discarding them.
            SheetFooterBar(
                primaryTitle: "Done",
                primaryAction: { requestClose() }
            )
        }
        .background {
            Button("Close") { requestClose() }
                .keyboardShortcut(.cancelAction)
                .opacity(0)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
        .frame(
            minWidth: SteamSheetWidth.dense,
            idealWidth: SteamSheetWidth.dense,
            maxWidth: 720
        )
        .fixedSize(horizontal: false, vertical: true)
        .background(DesignTokens.Colors.pageBackground)
        .overlay(alignment: .bottom) {
            CopiedToast(isPresented: $toastVisible)
                .padding(.bottom, 22)
                .allowsHitTesting(false)
        }
        .confirmDestructive($pendingDestructive)
        .alert(
            Text("Discard this list?", comment: "Title of the alert before closing the Add from Steam Workshop sheet would drop its unsent input."),
            isPresented: $confirmsDiscard
        ) {
            Button("Discard", role: .destructive) { dismiss() }
            Button("Keep Editing", role: .cancel) {}
                .keyboardShortcut(.defaultAction)
        } message: {
            Text(
                "The pasted text and the items you haven't downloaded will be removed.",
                comment: "Message of the alert before closing the Add from Steam Workshop sheet would drop its unsent input."
            )
        }
        .onAppear { textFieldIsFocused = true }
        .onDisappear { model.removeAll() }
    }

    private func requestClose() {
        let losesWork = model.hasUnsavedWork { id in
            downloads.phase(for: id) != .idle || queue.isQueued(id)
        }
        if losesWork {
            confirmsDiscard = true
        } else {
            dismiss()
        }
    }

    // MARK: - Queue header

    @ViewBuilder
    private var queueHeader: some View {
        if !model.rows.isEmpty {
            HStack(spacing: DesignTokens.Spacing.sm) {
                Text("\(model.rows.count) queued")
                    .font(DesignTokens.Typography.caption)
                    .foregroundStyle(.secondary)

                Spacer(minLength: DesignTokens.Spacing.sm)

                if !downloadableRows.isEmpty {
                    Button {
                        // replacesLocalCopy false: a row holding a local copy fails as already in the library instead of asking — one alert can't carry several rows.
                        queue.enqueue(downloadableRows.compactMap { row in
                            row.publishedFileID.map {
                                WorkshopDownloadQueue.Request(
                                    itemID: $0, title: row.metadata?.title ?? String($0),
                                    replacesLocalCopy: false, doctor: doctor
                                )
                            }
                        })
                    } label: {
                        Label("Download all", systemImage: "arrow.down.circle.fill")
                            .font(DesignTokens.Typography.caption)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }

                Menu {
                    Button("Open all in Steam") { model.openAllInSteam() }
                    Divider()
                    Button("Clear queue", role: .destructive) { confirmsClearQueue = true }
                } label: {
                    Image(systemName: "ellipsis")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel(Text("Queue actions"))
            }
            .padding(.horizontal, DesignTokens.Settings.formHorizontalMargin)
            .padding(.bottom, DesignTokens.Spacing.xs)
            .confirmationDialog(
                Text("Clear the queue?", comment: "Title of the confirmation before the Add from Steam Workshop sheet empties its queue."),
                isPresented: $confirmsClearQueue,
                titleVisibility: .visible
            ) {
                Button("Clear queue") { clearQueue() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(
                    "Downloads in progress are canceled.",
                    comment: "Message of the confirmation before the Add from Steam Workshop sheet empties its queue."
                )
            }
        }
    }

    private func clearQueue() {
        for row in model.rows {
            if let id = row.publishedFileID {
                queue.cancel(id)
            }
        }
        model.removeAll()
    }

    // MARK: - Paste area

    private var pasteArea: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: DesignTokens.Corner.md, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor))
                    .overlay {
                        RoundedRectangle(cornerRadius: DesignTokens.Corner.md, style: .continuous)
                            .strokeBorder(Color.primary.opacity(DesignTokens.Card.strokeOpacity), lineWidth: DesignTokens.Card.strokeWidth)
                    }
                TextEditor(text: Binding(
                    get: { model.rawInput },
                    set: { model.updateRawInput($0) }
                ))
                .focused($textFieldIsFocused)
                .accessibilityLabel(Text("Workshop URLs or item IDs"))
                .font(DesignTokens.Typography.body)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .scrollContentBackground(.hidden)

                if model.rawInput.isEmpty {
                    Text("https://steamcommunity.com/sharedfiles/filedetails/?id=…\n3725117707\nsteam://url/CommunityFilePage/…")
                        .font(DesignTokens.Typography.body)
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, DesignTokens.Spacing.cardInset)
                        .padding(.vertical, DesignTokens.Spacing.cardInset)
                        .allowsHitTesting(false)
                }
            }
            .frame(minHeight: 66, maxHeight: 96)

            HStack(spacing: 8) {
                if let summary = model.lastIngestionSummary, summary != .init(added: 0, duplicates: 0, invalid: 0) {
                    Text(summaryString(summary))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(Text(summaryString(summary)))
                }
                Spacer()
                Button {
                    model.ingestFromRawInput()
                } label: {
                    Label("Add to List", systemImage: "plus.circle.fill")
                        .font(DesignTokens.Typography.bodyEmphasized)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .keyboardShortcut(.return, modifiers: [.command])
                .disabled(model.rawInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    // MARK: - Queue area

    @ViewBuilder
    private var queueArea: some View {
        if !model.rows.isEmpty {
            queueList
        }
    }

    private var queueList: some View {
        ScrollView {
            LazyVStack(spacing: DesignTokens.Spacing.md) {
                ForEach(model.rows) { row in
                    PasteRowCard(
                        row: row,
                        onRetry: { model.retry(rowID: row.id) },
                        onRemove: {
                            if let id = row.publishedFileID {
                                queue.cancel(id)
                            }
                            model.remove(rowID: row.id)
                        },
                        onOpenInSteam: { openInSteam(row) },
                        onCopyDiagnostic: { copyDiagnostic(for: row.id) },
                        onDownload: downloadAction(for: row),
                        downloadPhase: row.publishedFileID.map { downloads.phase(for: $0) } ?? .idle,
                        isQueued: row.publishedFileID.map { queue.isQueued($0) } ?? false
                    )
                }
            }
            .padding(.horizontal, DesignTokens.Settings.formHorizontalMargin)
            .padding(.vertical, DesignTokens.Settings.formVerticalMargin)
        }
        .frame(minHeight: 200, idealHeight: 280, maxHeight: 520)
    }

    private var downloadableRows: [WorkshopPasteQueueModel.QueueRow] {
        guard doctor.isDownloadReady else { return [] }
        return model.rows.filter { row in
            guard let id = row.publishedFileID, !isApplication(row) else { return false }
            return downloads.phase(for: id) == .idle && !queue.isQueued(id)
        }
    }

    // MARK: - Helpers

    private func isApplication(_ row: WorkshopPasteQueueModel.QueueRow) -> Bool {
        row.metadata.map { WorkshopQueryItem.isApplication(tags: $0.tags) } ?? false
    }

    /// `nil` hides the button: no id to download, an Application item, already queued, or SteamCMD is not set up and signed in.
    private func downloadAction(for row: WorkshopPasteQueueModel.QueueRow) -> (() -> Void)? {
        guard let itemID = row.publishedFileID, !isApplication(row), doctor.isDownloadReady, !queue.isQueued(itemID) else { return nil }
        let title = row.metadata?.title ?? String(itemID)
        return {
            guard let local = downloads.localCopyToReplace(for: itemID) else {
                queue.enqueue([.init(itemID: itemID, title: title, replacesLocalCopy: false, doctor: doctor)])
                return
            }
            pendingDestructive = PendingDestructive(.replaceLocalCopy(title: local.origin.title)) {
                queue.enqueue([.init(itemID: itemID, title: title, replacesLocalCopy: true, doctor: doctor, approvedReplacement: local)])
            }
        }
    }

    private func openInSteam(_ row: WorkshopPasteQueueModel.QueueRow) {
        guard let url = row.steamURL else { return }
        NSWorkspace.shared.open(url)
    }

    @MainActor
    private func copyDiagnostic(for rowID: UUID) {
        guard let payload = model.diagnosticPayload(for: rowID) else { return }
        if payload.copyToPasteboard() {
            withAnimation(DesignTokens.Motion.feedback) { toastVisible = true }
        }
    }

    private func summaryString(_ summary: WorkshopPasteQueueModel.IngestionSummary) -> String {
        var fragments: [String] = []
        if summary.added > 0 {
            fragments.append(String(localized: "\(summary.added) added", bundle: .appLanguage, comment: "Paste queue ingestion summary fragment."))
        }
        if summary.duplicates > 0 {
            fragments.append(String(localized: "\(summary.duplicates) duplicate", bundle: .appLanguage, comment: "Paste queue ingestion summary fragment."))
        }
        if summary.invalid > 0 {
            fragments.append(String(localized: "\(summary.invalid) invalid", bundle: .appLanguage, comment: "Paste queue ingestion summary fragment."))
        }
        return fragments.joined(separator: " · ")
    }
}
#endif
