#if !LITE_BUILD
import LiveWallpaperCore
import SwiftUI

struct CollapsibleDescription: View {
    let text: String
    @Binding var isExpanded: Bool
    let collapsedLineLimit: Int

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The text's height with no crop of any kind.
    @State private var fullHeight: CGFloat = 0
    @State private var limitedHeight: CGFloat = 0

    private var isExpandable: Bool {
        fullHeight > limitedHeight + 1
    }

    var body: some View {
        let collapsed = isExpandable && !isExpanded
        VStack(alignment: .leading, spacing: 4) {
            description(collapsed: collapsed)
            if isExpandable {
                Button {
                    withAnimation(DesignTokens.motion(reduceMotion, DesignTokens.Motion.disclosure)) { isExpanded.toggle() }
                } label: {
                    Text(isExpanded ? "Show less" : "Show more")
                        .font(DesignTokens.Typography.caption)
                        .foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(Text(isExpanded ? "Show less" : "Show more"))
            }
        }
        .onChange(of: text) { _, _ in
            fullHeight = 0
            limitedHeight = 0
            isExpanded = false
        }
        .wpeTranslateWallpaperDescription(text)
    }

    private func description(collapsed: Bool) -> some View {
        Text(verbatim: text.translatedWallpaperDescription)
            .font(.body)
            .foregroundStyle(.secondary)
            .lineLimit(collapsed ? collapsedLineLimit : nil)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(alignment: .topLeading) { rulers }
            .clipped()
            .wpeAuthorLabelHelp(text.wallpaperDescriptionHelp)
    }

    /// Hidden copies rather than a reader on the visible text: `lineLimit` shortens what the
    /// visible text reports, which is the very difference the toggle is looking for.
    private var rulers: some View {
        ZStack(alignment: .topLeading) {
            ruler(lineLimit: nil) { fullHeight = $0 }
            ruler(lineLimit: collapsedLineLimit) { limitedHeight = $0 }
        }
        .hidden()
        .accessibilityHidden(true)
    }

    private func ruler(lineLimit: Int?, report: @escaping (CGFloat) -> Void) -> some View {
        Text(verbatim: text.translatedWallpaperDescription)
            .font(.body)
            .lineLimit(lineLimit)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { report($0) }
    }
}
#endif
