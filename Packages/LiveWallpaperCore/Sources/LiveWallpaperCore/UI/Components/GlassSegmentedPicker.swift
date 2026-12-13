import SwiftUI

/// `.flat` for in-content hosts on an opaque background; `.glass` only for a
/// picker that genuinely floats over a preview.
public enum GlassSegmentedShell: Sendable, Equatable {
    case glass
    case flat
    /// Edit Desk top bars: a glass shell as tall as the `GlassToolbarMetrics.height` groups beside it.
    case editDesk
}

/// The app's toolbar tabs stay stock `.segmented` on purpose.
public struct GlassSegmentedPicker<Value: Hashable, SegmentLabel: View>: View {
    @Binding private var selection: Value
    private let values: [Value]
    private let shell: GlassSegmentedShell
    private let label: (Value, _ isSelected: Bool) -> SegmentLabel
    /// Each segment's VoiceOver name; nil leaves it to whatever the label view reads as.
    private let segmentName: ((Value) -> Text)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.appearsActive) private var appearsActive
    @Environment(\.segmentedSelectionNamespace) private var sharedSelectionNamespace
    @Namespace private var selectionNamespace

    public init(
        selection: Binding<Value>,
        values: [Value],
        shell: GlassSegmentedShell = .flat,
        segmentName: ((Value) -> Text)? = nil,
        @ViewBuilder label: @escaping (Value, _ isSelected: Bool) -> SegmentLabel
    ) {
        self._selection = selection
        self.values = values
        self.shell = shell
        self.segmentName = segmentName
        self.label = label
    }

    public var body: some View {
        let row = HStack(spacing: shell == .editDesk ? DesignTokens.Spacing.xxs : 0) {
            ForEach(values, id: \.self) { value in
                segment(value)
            }
        }
        .padding(shell == .editDesk ? Self.editDeskInset : DesignTokens.Spacing.xxs)
        .atlasRole("GlassSegmentedPicker")

        switch shell {
        case .glass:
            row.adaptiveGlassSurface(.capsule, interactive: true)
        case .flat:
            row.background(Capsule().fill(Color.gray.opacity(0.18)))
        case .editDesk:
            // One container so the selected glass samples the shell's glass instead of rendering over it blind.
            AdaptiveGlassContainer {
                row.adaptiveGlassSurface(.capsule, interactive: true)
            }
        }
    }

    private static var editDeskInset: CGFloat {
        3
    }

    private static var editDeskSegmentHeight: CGFloat {
        GlassToolbarMetrics.height - 2 * editDeskInset
    }

    private func segment(_ value: Value) -> some View {
        let isSelected = selection == value
        return Button {
            withAnimation(DesignTokens.motion(reduceMotion, DesignTokens.Motion.selection)) {
                selection = value
            }
        } label: {
            label(value, isSelected)
                .frame(maxWidth: shell == .editDesk ? nil : .infinity)
                .frame(height: shell == .editDesk ? Self.editDeskSegmentHeight : nil)
                .padding(.horizontal, shell == .editDesk ? DesignTokens.EditDesk.Spacing.s14 : 0)
                .padding(.vertical, shell == .editDesk ? 0 : 3)
                .background(selectionBacking(isSelected: isSelected))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .modifier(SegmentName(name: segmentName?(value)))
    }

    /// One capsule handed across the segments slides rather than cross-fading. Position stays with
    /// `matchedGeometryEffect`: each page builds its own nav pill, and `glassEffectID` cannot morph across containers.
    @ViewBuilder
    private func selectionBacking(isSelected: Bool) -> some View {
        if shell == .editDesk {
            if isSelected {
                // Keyed by the segment set: pages rebuilding the same nav pill share a capsule, while the other
                // Edit Desk pickers mounted under the same namespace (detail tabs, automation modes) keep their own.
                AdaptiveGlassSelectionCapsule(fill: segmentFill(isSelected: true))
                    .matchedGeometryEffect(id: values, in: sharedSelectionNamespace ?? selectionNamespace)
            }
        } else {
            Capsule().fill(segmentFill(isSelected: isSelected))
        }
    }

    private func segmentFill(isSelected: Bool) -> Color {
        guard isSelected else { return .clear }
        switch shell {
        case .editDesk: return DesignTokens.EditDesk.Colors.fillSelectedNavItem
        case .flat, .glass: return GlassSegmentedShell.flatSelectionFill(appearsActive: appearsActive)
        }
    }
}

public extension GlassSegmentedShell {
    /// Selected `.flat`/`.glass` segment; also the on state of preview toggles that sit beside one.
    static func flatSelectionFill(appearsActive: Bool) -> Color {
        // `accentColor` stays blue in an inactive window; a native segmented control greys its selection there.
        appearsActive ? Color.accentColor.opacity(0.35) : Color.gray.opacity(0.35)
    }
}

private struct SegmentName: ViewModifier {
    let name: Text?

    func body(content: Content) -> some View {
        if let name {
            content.accessibilityLabel(name)
        } else {
            content
        }
    }
}

public extension EnvironmentValues {
    /// nil = each picker uses its own namespace.
    @Entry var segmentedSelectionNamespace: Namespace.ID?
}

public extension GlassSegmentedPicker where SegmentLabel == Text {
    init(
        selection: Binding<Value>,
        values: [Value],
        shell: GlassSegmentedShell = .flat,
        title: @escaping (Value) -> LocalizedStringKey
    ) {
        self.init(selection: selection, values: values, shell: shell, segmentName: { Text(title($0)) }, label: { value, isSelected in
            Text(title(value))
                .font(isSelected ? DesignTokens.Typography.bodyEmphasized : DesignTokens.Typography.body)
        })
    }
}
