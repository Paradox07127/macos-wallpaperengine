import AppKit
import LiveWallpaperCore
import SwiftUI

struct OverlayCanvas: View {
    let session: OverlayEditorSession
    let cover: CGImage?
    let size: CGSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled
    @FocusState private var focused: Bool

    private static let coordinateSpace = "EditDeskOverlayCanvas"

    var body: some View {
        ZStack {
            ZStack {
                DesignTokens.Colors.surfaceRaised
                if let cover {
                    Image(decorative: cover, scale: 1)
                        .resizable()
                        .scaledToFill()
                        .frame(width: size.width, height: size.height)
                        .clipped()
                }
            }
            // Only the backdrop: rounding the whole canvas would also cut an edge object's outline and remove button.
            .clipShape(RoundedRectangle(cornerRadius: DesignTokens.EditDesk.Corner.content, style: .continuous))
            MonitorBoardRootContainer(
                model: session.interaction, data: session.data, reduceMotion: reduceMotion,
                suspended: true, preview: session.preview, logicalSize: session.logicalSize
            ) {
                layers
            }
            .environment(\.monitorBoardChrome, .editDesk(session))
            .id(session.gestureGeneration)
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .contentShape(Rectangle())
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .simultaneousGesture(TapGesture().onEnded { focused = true })
        .onDeleteCommand {
            if isEnabled {
                session.deleteSelection()
            }
        }
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow], phases: [.down, .repeat, .up]) { press in
            guard isEnabled, press.modifiers.isDisjoint(with: [.command, .control, .option, .shift]) else {
                session.endKeyboardMove()
                return .ignored
            }
            if press.phase == .up {
                session.endKeyboardMove(); return .handled
            }
            let direction: MonitorBoardPlacementDirection
            switch press.key {
            case .leftArrow: direction = .left
            case .rightArrow: direction = .right
            case .upArrow: direction = .up
            case .downArrow: direction = .down
            default: return .ignored
            }
            session.moveSelection(direction, isRepeat: press.phase == .repeat)
            return .handled
        }
        .onChange(of: focused) {
            if !focused {
                session.endKeyboardMove()
            }
        }
        .onChange(of: isEnabled) {
            if !isEnabled {
                focused = false
                session.endKeyboardMove()
            }
        }
        .onAppear {
            updateScale()
            focused = true
        }
        .onChange(of: size) { updateScale() }
        .onChange(of: session.logicalSize) { updateScale() }
    }

    private func updateScale() {
        session.renderScale = MonitorBoardRootContainer.previewScale(available: size, logical: session.logicalSize)
    }

    private var layers: some View {
        ZStack(alignment: .topLeading) {
            grid.allowsHitTesting(false)
            if session.overlay.clock.enabled {
                object(.clock) { singleton(.clock) }
            }
            #if !MAS_BUILD
            if session.overlay.music.enabled {
                object(.music) { singleton(.music) }
            }
            #endif
            dropPreview.allowsHitTesting(false)
            guides.allowsHitTesting(false)
        }
        .frame(width: session.logicalSize.width, height: session.logicalSize.height, alignment: .topLeading)
        .coordinateSpace(name: Self.coordinateSpace)
        .environment(\.monitorSuspended, true)
    }

    @ViewBuilder
    private func singleton(_ selection: OverlaySelection) -> some View {
        if selection == .clock {
            ClockOverlayFace(configuration: session.overlay.clock,
                             now: session.preview.chartReference(fallback: Date()), animates: false)
        } else {
            #if !MAS_BUILD
            NowPlayingWidgetView(context: MusicOverlayContext(
                snapshot: session.preview.snapshot ?? MonitorSnapshot(), size: session.overlay.music.size,
                options: session.overlay.music.options, isEditing: true, reduceMotion: true,
                now: session.preview.chartReference(fallback: Date())
            ))
            #endif
        }
    }

    private var grid: some View {
        Path { path in
            let spacing = OverlayGeometry.gridSpacing(forRenderScale: session.renderScale)
            for x in stride(from: spacing, to: session.logicalSize.width, by: spacing) {
                path.move(to: CGPoint(x: x, y: 0))
                path.addLine(to: CGPoint(x: x, y: session.logicalSize.height))
            }
            for y in stride(from: spacing, to: session.logicalSize.height, by: spacing) {
                path.move(to: CGPoint(x: 0, y: y))
                path.addLine(to: CGPoint(x: session.logicalSize.width, y: y))
            }
        }
        .stroke(DesignTokens.EditDesk.Colors.dotGrid,
                lineWidth: OverlayGeometry.decorationLineWidth(forRenderScale: session.renderScale))
    }

    @ViewBuilder
    private var guides: some View {
        let segments = guideSegments
        if !segments.isEmpty {
            Path { path in
                for segment in segments {
                    path.move(to: segment.start)
                    path.addLine(to: segment.end)
                }
            }
            .stroke(DesignTokens.EditDesk.Colors.success,
                    lineWidth: OverlayGeometry.decorationLineWidth(forRenderScale: session.renderScale))
        }
    }

    /// A canvas drag's guides, else those of the add strip's drop.
    private var guideSegments: [(start: CGPoint, end: CGPoint)] {
        let active: (guides: [MonitorSnapGuide?], rect: CGRect)
        if let drag = session.drag {
            active = ([drag.snap.guideX, drag.snap.guideY], drag.rect)
        } else if case let .widget(_, _, landing, guideX, guideY)? = session.addDrop {
            active = ([guideX, guideY], landing)
        } else if case let .singleton(_, rect, guideX, guideY)? = session.addDrop {
            active = ([guideX, guideY], rect)
        } else {
            return []
        }
        return active.guides.compactMap(\.self).map {
            LayoutEngine.guideSegment($0, draggedRect: active.rect, geometry: session.interaction.geometry)
        }
    }

    /// Where the add strip's drag would land, drawn on the board.
    @ViewBuilder
    private var dropPreview: some View {
        let geometry = session.interaction.geometry
        switch session.addDrop {
        case let .widget(kind, _, landing, _, _)?:
            let rect = geometry.renderRect(forRawRect: landing)
            MonitorWidgetNameTile(kind: kind, cellHeight: rect.height, cornerRadius: geometry.cornerRadius)
                .frame(width: rect.width, height: rect.height)
                .opacity(OverlayGeometry.dropPreviewOpacity)
                .modifier(OverlayObjectChrome(selected: true, dragging: true, renderScale: session.renderScale, claimsLanding: false))
                .position(x: rect.midX, y: rect.midY)
        case let .noRoom(_, footprint)?:
            let rect = geometry.renderRect(forRawRect: footprint)
            let shape = RoundedRectangle(cornerRadius: geometry.cornerRadius, style: .continuous)
            shape.fill(DesignTokens.EditDesk.Colors.danger.opacity(DesignTokens.Opacity.dragFill))
                .overlay(shape.strokeBorder(DesignTokens.EditDesk.Colors.danger,
                                            lineWidth: OverlayGeometry.refusedStrokeWidth(forRenderScale: session.renderScale)))
                .frame(width: rect.width, height: rect.height)
                .position(x: rect.midX, y: rect.midY)
        case let .singleton(selection, rect, _, _)?:
            singleton(selection)
                .frame(width: rect.width, height: rect.height)
                .opacity(OverlayGeometry.dropPreviewOpacity)
                .modifier(OverlayObjectChrome(selected: true, dragging: true, renderScale: session.renderScale, claimsLanding: false))
                .position(x: rect.midX, y: rect.midY)
        case .outside?, nil:
            EmptyView()
        }
    }

    private func object(_ selection: OverlaySelection, @ViewBuilder content: () -> some View) -> some View {
        let rect = session.rect(for: selection)
        let generation = session.gestureGeneration
        let remove = { session.removeSingleton(selection) }
        return content()
            .allowsHitTesting(false)
            .frame(width: rect.width, height: rect.height)
            .overlay { Color.clear.contentShape(Rectangle()) }
            .modifier(OverlayObjectChrome(selected: session.selection == selection,
                                          dragging: session.drag?.selection == selection, renderScale: session.renderScale,
                                          onRemove: remove))
            .opacity(isBeingMovedByDrop(selection) ? DesignTokens.Opacity.dimmedContent : 1)
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.coordinateSpace))
                .onChanged { value in
                    guard generation == session.gestureGeneration else { return }
                    focused = true
                    session.updateDrag(selection, translation: value.translation, bypassSnap: bypassSnap)
                }
                .onEnded { value in
                    guard generation == session.gestureGeneration else { return }
                    session.updateDrag(selection, translation: value.translation, bypassSnap: bypassSnap)
                    session.endDrag()
                    if session.isClick(value.translation) {
                        session.requestInspector()
                    }
                })
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(selection == .music ? Text("Drag to move the Music layer") : Text("Drag to move the Clock layer"))
            .accessibilityAddTraits(session.selection == selection ? .isSelected : [])
            .accessibilityAction {
                session.select(selection)
                session.requestInspector()
            }
            .accessibilityAction(named: Text("Remove"), remove)
            .position(x: rect.midX, y: rect.midY)
    }

    private func isBeingMovedByDrop(_ selection: OverlaySelection) -> Bool {
        if case let .singleton(target, _, _, _)? = session.addDrop {
            return target == selection
        }
        return false
    }

    private var bypassSnap: Bool {
        NSEvent.modifierFlags.contains(.command) || NSEvent.modifierFlags.contains(.option)
    }
}

struct OverlayObjectChrome: ViewModifier {
    let selected: Bool
    let dragging: Bool
    let renderScale: CGFloat
    /// False for drop previews, which are never the object that just landed.
    var claimsLanding = true
    /// nil draws no remove button.
    var onRemove: (() -> Void)?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.monitorBoardChrome) private var chrome
    @State private var landings = 0
    @State private var hovering = false
    @State private var hoveringButton = false

    func body(content: Content) -> some View {
        content
            // Each fade is scoped to its own overlay and keyed on selection or hover, never position: the caller's `.position` moves every drag frame.
            .overlay {
                ZStack {
                    if selected || dragging {
                        RoundedRectangle(cornerRadius: DesignTokens.EditDesk.Corner.chip)
                            .strokeBorder(DesignTokens.EditDesk.Colors.strokeHotShell,
                                          lineWidth: OverlayGeometry.decorationLineWidth(forRenderScale: renderScale))
                            .allowsHitTesting(false)
                            .transition(.opacity)
                    }
                }
                .animation(selectionFade, value: selected)
            }
            .overlay(alignment: .topTrailing) {
                ZStack {
                    if let onRemove, selected || hovering || hoveringButton {
                        let boost = MonitorChromeScale.boost(forRenderScale: renderScale)
                        // Board points: from the unscaled circle's centre to the corner, less 4pt on screen.
                        let reach = DesignTokens.iconButtonDiameter(.small) / 2 - DesignTokens.Spacing.xs * boost
                        GlassIconButton("xmark", prominence: .prominent, size: .small,
                                        tint: DesignTokens.Colors.Status.danger, action: onRemove)
                            .help(Text("Remove"))
                            .accessibilityLabel(Text("Remove"))
                            // Undoes the board shrink so the circle stays 20pt on screen; the offset centres it 4pt in from the corner.
                            .scaleEffect(boost)
                            .offset(x: reach, y: -reach)
                            // Part of the circle hangs outside the object, where the object's own hover has already ended.
                            .onHover { hoveringButton = $0 }
                            .transition(.opacity)
                    }
                }
                .animation(selectionFade, value: selected || hovering || hoveringButton)
            }
            .onHover { hovering = $0 }
            .shadow(color: DesignTokens.EditDesk.Shadow.floatPanel.color.opacity(dragging && !reduceMotion ? 1 : 0),
                    radius: DesignTokens.EditDesk.Shadow.floatPanel.radius,
                    y: reduceMotion ? 0 : DesignTokens.EditDesk.Shadow.floatPanel.y)
            .scaleEffect(dragging && !reduceMotion ? OverlayGeometry.liftScale : 1)
            .opacity(reduceMotion && dragging ? DesignTokens.Opacity.dimmedContent : 1)
            .animation(animation, value: dragging)
            .keyframeAnimator(initialValue: Landing(), trigger: landings) { view, value in
                view.scaleEffect(value.scale).opacity(value.opacity)
            } keyframes: { _ in
                KeyframeTrack(\.scale) {
                    MoveKeyframe(reduceMotion ? 1 : OverlayGeometry.landingScale)
                    SpringKeyframe(1, duration: OverlayGeometry.landingResponse,
                                   spring: Spring(response: OverlayGeometry.landingResponse, dampingRatio: OverlayGeometry.liftDamping))
                }
                KeyframeTrack(\.opacity) {
                    MoveKeyframe(reduceMotion ? DesignTokens.Opacity.dimmedContent : 1)
                    LinearKeyframe(1, duration: OverlayGeometry.reducedMotionDuration)
                }
            }
            .onAppear(perform: claimLanding)
            .onChange(of: chrome.editor?.landingToken) { claimLanding() }
    }

    /// A new object appears already selected; one that moved stays mounted and sees the token change.
    private func claimLanding() {
        guard claimsLanding, selected, chrome.editor?.claimLanding() == true else { return }
        landings += 1
    }

    private var selectionFade: Animation? {
        DesignTokens.motion(reduceMotion, DesignTokens.Motion.feedback)
    }

    private var animation: Animation {
        if reduceMotion {
            return .linear(duration: OverlayGeometry.reducedMotionDuration)
        }
        return dragging
            ? .spring(response: OverlayGeometry.liftResponse, dampingFraction: OverlayGeometry.liftDamping)
            : .easeOut(duration: OverlayGeometry.dropDuration)
    }
}

private struct Landing {
    var scale: CGFloat = 1
    var opacity: Double = 1
}
