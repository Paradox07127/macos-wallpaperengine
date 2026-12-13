import CoreGraphics
import LiveWallpaperCore
import SwiftUI

/// The library's wallpaper modal, drawn as an overlay inside `HomePage`'s ZStack rather than a
/// sheet, because the display float layer has to stay reachable above it. Values arrive through
/// `WallpaperModalContract`; this view draws them in `WallpaperDetailLayout` and hands events back out.
@MainActor
struct WallpaperModal: View {
    let content: WallpaperModalContent
    let targets: [ModalDisplayTarget]
    let actions: WallpaperModalActions
    /// Open the home page's rename alert and delete confirmation for the shown item. Not presented here:
    /// ← → keep paging under a dialog, so one owned by the modal would act on whatever it shows by then.
    let requestRename: @MainActor () -> Void
    let requestDelete: @MainActor () -> Void
    let navigation: ModalNavigation
    /// The stage's own `bounds.size`. A `GeometryReader` here would measure one title bar short.
    let windowSize: CGSize
    /// Height the scrim leaves untouched so the traffic lights and window drag still work.
    let titlebarInset: CGFloat
    let onDismiss: () -> Void
    let onDrag: (ModalDragPhase) -> Void
    #if !LITE_BUILD
    /// The installed Workshop item's transfer or pending update; nil draws no status line.
    var downloadStatus: WorkshopDownloadPresentation?
    #endif

    /// A drag ESC cancelled must not restart on the next `onChanged`: the gesture keeps reporting
    /// until the mouse comes up.
    private enum DragState: Equatable { case idle, active, cancelled }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    @State private var dragState: DragState = .idle
    @State private var isNavigatingForward = true
    #if !LITE_BUILD
    @Environment(\.openURL) private var openURL
    @Environment(SteamCMDDoctorService.self) private var doctor: SteamCMDDoctorService?
    @State private var descriptionExpanded = false
    #endif

    var body: some View {
        EditDeskModalChrome(
            windowSize: windowSize,
            titlebarInset: titlebarInset,
            title: content.title,
            pageID: content.itemID,
            actions: actions.headerActions(requestRename: requestRename, requestDelete: requestDelete),
            primaryAction: actions.updateButton(for: content.installed?.updateState),
            onDismiss: onDismiss,
            onEscape: cancelDragForEscape,
            onTargetShortcut: applyToShortcut,
            onPrevious: navigation.canGoPrevious ? { navigate(forward: false) } : nil,
            onNext: navigation.canGoNext ? { navigate(forward: true) } : nil,
            shortcutIdentity: shortcutIdentity
        ) { _ in
            panelBody
        }
        .onChange(of: content.itemID) {
            if dragState == .active {
                onDrag(.cancelled)
            }
            dragState = .idle
            #if !LITE_BUILD
            descriptionExpanded = false
            #endif
        }
    }

    // MARK: Panel

    private var panelBody: some View {
        WallpaperDetailLayout(
            facts: content.facts,
            tags: content.tags,
            previewSize: previewFit.size,
            scrollResetID: content.itemID,
            preview: { previewArea },
            sidebar: { sidebar },
            status: { status },
            buttons: {
                ModalDisplayButtons(
                    targets: targets, canApply: content.canApply,
                    applyTo: actions.applyTo, showDisplay: actions.showDisplay, applyToAll: actions.applyToAllDisplays
                )
            }
        )
        .animation(navigationAnimation, value: previewFit.size)
    }

    // MARK: Preview

    private var previewShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: DesignTokens.EditDesk.Corner.panelLarge, style: .continuous)
    }

    /// The placeholder keeps the whole 4:3 box.
    private var previewFit: ModalGeometry.PreviewFit {
        guard let image = content.preview else {
            return ModalGeometry.PreviewFit(size: ModalGeometry.previewSize, isLowResolution: false)
        }
        return ModalGeometry.previewFit(pixels: CGSize(width: image.width, height: image.height), scale: displayScale)
    }

    /// The whole picture in a box of its own capped size, on a sunken fill.
    private var previewArea: some View {
        ZStack(alignment: .topLeading) {
            DesignTokens.Colors.surfaceSunken
            previewImage
                .frame(width: previewFit.size.width, height: previewFit.size.height)
                .id(content.itemID)
                .transition(previewTransition)
        }
        .frame(width: previewFit.size.width, height: previewFit.size.height)
        .clipShape(previewShape)
        .animation(navigationAnimation, value: content.itemID)
        .overlay(previewShape.strokeBorder(DesignTokens.EditDesk.Colors.strokeBadge, lineWidth: 1))
        .overlay(alignment: .topLeading) {
            mediaChip(
                previewFit.isLowResolution
                    ? Text("Low-resolution preview", comment: "Wallpaper modal chip over a still preview too small to show sharp at the preview's size.")
                    : Text("Still preview", comment: "Wallpaper modal chip over a preview that is a still frame, not the moving wallpaper.")
            )
            .padding(DesignTokens.EditDesk.Spacing.s8)
        }
        // MOTION 7 asks for .3 under the ghost; `quietStroke` is the nearest step in the scale.
        .opacity(dragState == .active ? DesignTokens.Opacity.quietStroke : 1)
        .accessibilityLabel(Text(verbatim: "\(content.title.translatedWallpaperName), \(content.kind.localizedName)"))
        .gesture(dragGesture, including: content.canApply ? .all : .subviews)
        .grabCursor(content.canApply)
    }

    @ViewBuilder
    private var previewImage: some View {
        if let image = content.preview {
            Image(decorative: image, scale: 1)
                .resizable()
                .scaledToFit()
        } else {
            Image(systemName: Self.placeholderSymbol(content.kind))
                .font(DesignTokens.Typography.modalTitle)
                .foregroundStyle(DesignTokens.EditDesk.Colors.textTertiary)
        }
    }

    /// A second line rather than a cut word when a small preview is narrower than the chip.
    private func mediaChip(_ label: Text) -> some View {
        label
            .font(DesignTokens.EditDesk.Typography.metaMono)
            .foregroundStyle(DesignTokens.Colors.overlayForeground)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, DesignTokens.EditDesk.Spacing.s8)
            .padding(.vertical, DesignTokens.Spacing.xs)
            .frame(minHeight: 22)
            .background(
                RoundedRectangle(cornerRadius: DesignTokens.EditDesk.Corner.chip, style: .continuous)
                    .fill(DesignTokens.EditDesk.Colors.mediaChipFill)
            )
    }

    // MARK: Right column

    /// Notices first, then the description, the required items and the presets; an item without a
    /// Workshop page says where its file lives instead.
    @ViewBuilder
    private var sidebar: some View {
        #if !LITE_BUILD
        if let origin = content.unsupportedOrigin {
            UnsupportedProjectNotice(origin: origin, showsIdentity: true)
        }
        #endif
        if let notice = content.notice {
            InlineNoticeBanner(
                tint: content.canApply ? DesignTokens.Colors.Status.warning : DesignTokens.Colors.Status.danger,
                symbol: "exclamationmark.triangle",
                title: Text(verbatim: notice)
            )
        }
        #if !MAS_BUILD
        if content.isUnavailableOnSteam {
            InlineNoticeBanner(
                tint: DesignTokens.Colors.Status.danger,
                symbol: "xmark.octagon.fill",
                title: Text("Unavailable — removed or hidden on Steam")
            )
        }
        #endif
        #if !LITE_BUILD
        if let text = content.descriptionText {
            WallpaperDetailSection(title: Text("Description")) {
                CollapsibleDescription(
                    text: text.isEmpty
                        ? String(localized: "No description provided.", bundle: .appLanguage, comment: "Placeholder when a Workshop item has no description.")
                        : text,
                    isExpanded: $descriptionExpanded,
                    collapsedLineLimit: 4
                )
            }
        }
        if !requiredItemIDs.isEmpty {
            DetailRequiredItemsSection(itemIDs: requiredItemIDs, onOpenItem: { openURL(WorkshopCommunityURL.item(itemID: $0)) })
        }
        if let id = content.workshopID, let doctor {
            DetailPresetsSection(wallpaperID: id, doctor: doctor)
        }
        #endif
        if !content.fileFacts.isEmpty {
            WallpaperDetailSection(title: Text("File", comment: "Wallpaper detail section: where the wallpaper's file or page lives.")) {
                WallpaperFactGrid(facts: content.fileFacts)
            }
        }
    }

    #if !LITE_BUILD
    /// The unsupported-project notice already lists the missing ones, so the section would repeat them.
    private var requiredItemIDs: [UInt64] {
        guard content.unsupportedOrigin?.missingDependencyIDs.isEmpty ?? true else { return [] }
        return content.dependencyIDs.compactMap(UInt64.init)
    }
    #endif

    // MARK: Status

    @ViewBuilder
    private var status: some View {
        #if !LITE_BUILD
        if let downloadStatus {
            ModalDownloadStatusLine(
                presentation: downloadStatus, button: actions.statusButton(for: content.installed?.updateState)
            )
        }
        #endif
    }

    // MARK: Keyboard

    private var shortcutIdentity: String {
        content.itemID + ":\(content.canApply):" + targets.map {
            "\($0.id):\($0.isApplied):\($0.isPreparing)"
        }.joined(separator: ",")
    }

    private func applyToShortcut(_ index: Int) {
        guard let target = ModalKeyMap.target(forShortcut: index, in: targets),
              ModalDisplayButtons.isPressable(
                  target, canApply: content.canApply, canShow: actions.showDisplay != nil, mode: .apply
              ) else { return }
        if let showDisplay = actions.showDisplay, ModalDisplayButtons.press(for: target, canShow: true) == .show {
            showDisplay(target.id)
        } else {
            actions.applyTo(target.id)
        }
    }

    /// True when ESC went to the drag instead of the modal.
    private func cancelDragForEscape() -> Bool {
        guard dragState == .active else { return false }
        dragState = .cancelled
        onDrag(.cancelled)
        return true
    }

    private func navigate(forward: Bool) {
        isNavigatingForward = forward
        if forward {
            navigation.next()
        } else {
            navigation.previous()
        }
    }

    // MARK: Drag

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .named(EditDeskCoordinateSpace.name))
            .onChanged { value in
                switch dragState {
                case .idle:
                    dragState = .active
                    onDrag(.began(value.location))
                case .active:
                    onDrag(.moved(value.location))
                case .cancelled:
                    break
                }
            }
            .onEnded { value in
                if dragState == .active {
                    onDrag(.ended(value.location))
                }
                dragState = .idle
            }
    }

    // MARK: Motion

    private var navigationAnimation: Animation {
        ModalPageMotion.animation(reduceMotion: reduceMotion)
    }

    private var previewTransition: AnyTransition {
        ModalPageMotion.previewTransition(forward: isNavigatingForward, reduceMotion: reduceMotion)
    }

    // MARK: Kind

    private static func placeholderSymbol(_ kind: LibraryItem.Kind) -> String {
        switch kind {
        case .video: "play.rectangle"
        case .web: "globe"
        case .scene: "cube.transparent"
        case .aerial: "sparkles"
        }
    }
}

/// Previous / next in the detail modals: the preview is keyed by the shown item and swaps with this.
enum ModalPageMotion {
    static func animation(reduceMotion: Bool) -> Animation {
        DesignTokens.Motion.navigationStep(reduceMotion: reduceMotion)
    }

    /// The incoming preview enters from the side the navigation is heading.
    static func previewTransition(forward: Bool, reduceMotion: Bool) -> AnyTransition {
        if reduceMotion {
            return .opacity
        }
        let travel: CGFloat = forward ? 24 : -24
        return .asymmetric(
            insertion: .offset(x: travel).combined(with: .opacity),
            // The leaving preview keeps the direction it was built with, so a reversed step would slide it the wrong way.
            removal: .opacity
        )
    }
}

private extension View {
    /// `pointerStyle` needs macOS 15; on 14 the preview keeps the arrow cursor.
    @ViewBuilder
    func grabCursor(_ enabled: Bool) -> some View {
        if #available(macOS 15.0, *) {
            pointerStyle(enabled ? .grabIdle : nil)
        } else {
            self
        }
    }
}

/// Draws `StageMenuItem` sections as SwiftUI menu content, a divider between sections: the library grid's context menu.
struct WallpaperMenuRows: View {
    let sections: [[StageMenuItem]]

    var body: some View {
        WallpaperMenuSections(sections: StageMenuItem.visible(sections))
    }
}

/// `sections` as `StageMenuItem.visible` leaves them.
private struct WallpaperMenuSections: View {
    let sections: [[StageMenuItem]]

    var body: some View {
        ForEach(Array(sections.enumerated()), id: \.offset) { index, section in
            if index > 0 {
                Divider()
            }
            ForEach(Array(section.enumerated()), id: \.offset) { _, item in
                if item.submenu.isEmpty {
                    Button(role: item.isDestructive ? .destructive : nil, action: item.action) {
                        if item.isDestructive {
                            Text(verbatim: item.title).foregroundStyle(DesignTokens.Colors.Status.danger)
                        } else {
                            Text(verbatim: item.title)
                        }
                    }
                } else {
                    Menu(item.title) {
                        WallpaperMenuSections(sections: item.submenu)
                    }
                }
            }
        }
    }
}

extension View {
    /// Confirms deleting an installed Workshop wallpaper; `itemID` is the entry it is open for, nil closes it.
    func wallpaperDeleteConfirmation(
        itemID: Binding<String?>, title: String, deletesFiles: Bool, delete: @escaping @MainActor (String) -> Void
    ) -> some View {
        confirmationDialog(
            Text("Delete this wallpaper?"),
            isPresented: Self.isPresented(itemID),
            titleVisibility: .visible,
            presenting: itemID.wrappedValue
        ) { id in
            if deletesFiles {
                Button("Delete & Free Up Space", role: .destructive) { delete(id) }
            } else {
                Button("Remove from Library Only", role: .destructive) { delete(id) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            if deletesFiles {
                Text(
                    "Delete “\(title)” from this Mac's Steam library and Loomscreen to free space. This cannot be undone; the wallpaper can be downloaded again. Steam subscriptions are unchanged."
                )
            } else {
                Text("Remove “\(title)” from Loomscreen. Original files are kept.")
            }
        }
    }

    /// Renames a saved Wallpaper Library entry; `itemID` is the entry it is open for, nil closes it.
    func wallpaperRenameAlert(
        itemID: Binding<String?>, name: Binding<String>, rename: @escaping @MainActor (String) -> Void
    ) -> some View {
        alert(
            Text("Rename Wallpaper"),
            isPresented: Self.isPresented(itemID),
            presenting: itemID.wrappedValue
        ) { id in
            TextField("Wallpaper name", text: name)
            Button("Cancel", role: .cancel) {}
            Button("Rename") { rename(id) }
        }
    }

    /// True while `itemID` holds an entry; dismissing clears it.
    private static func isPresented(_ itemID: Binding<String?>) -> Binding<Bool> {
        Binding(
            get: { itemID.wrappedValue != nil },
            set: { presented in
                if !presented {
                    itemID.wrappedValue = nil
                }
            }
        )
    }
}
