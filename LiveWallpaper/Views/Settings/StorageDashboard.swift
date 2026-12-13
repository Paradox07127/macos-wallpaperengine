#if !LITE_BUILD
import LiveWallpaperCore
import SwiftUI

struct StorageSummary: View {
    let rings: [StorageRingSpec]
    let isMeasured: Bool
    let formatBytes: (UInt64) -> String
    @Binding var hoveredItemID: String?
    @Binding var selectedItemID: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let ringDiameter: CGFloat = 112

    var body: some View {
        HStack(spacing: DesignTokens.Spacing.lg) {
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                Text(verbatim: (rings.contains(where: \.isTotalPartial) ? "≥ " : "") + formatBytes(rings.reduce(0) { $0 + $1.total }))
                    .font(DesignTokens.Typography.pageTitle)
                    .monospacedDigit()
                    .contentTransition(reduceMotion ? .opacity : .numericText())
                    .redacted(reason: isMeasured ? [] : .placeholder)
                Text("Total")
                    .font(DesignTokens.Typography.caption)
                    .foregroundStyle(DesignTokens.Colors.textSecondary)
            }
            .accessibilityElement(children: .combine)

            Spacer(minLength: DesignTokens.Spacing.lg)

            ForEach(rings) { spec in
                StorageDonutRing(
                    title: spec.title, items: spec.slices, total: spec.total, isTotalPartial: spec.isTotalPartial,
                    isLoading: !isMeasured, formatBytes: formatBytes,
                    hoveredItemID: $hoveredItemID, selectedItemID: $selectedItemID
                )
                .frame(width: Self.ringDiameter, height: Self.ringDiameter)
            }
        }
        .padding(.vertical, DesignTokens.Spacing.xs)
    }
}
#endif
