#if !LITE_BUILD
import LiveWallpaperCore
import SwiftUI

struct ExportToast: View {
    @Binding var isPresented: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if isPresented {
                HStack(spacing: 10) {
                    ZStack {
                        Circle()
                            .fill(DesignTokens.Colors.Status.active.opacity(0.18))
                            .frame(width: 28, height: 28)
                        Image(systemName: "checkmark")
                            .font(DesignTokens.Typography.bodyEmphasized)
                            .foregroundStyle(DesignTokens.Colors.Status.active)
                    }
                    Text("Copied")
                        .font(DesignTokens.Typography.bodyEmphasized)
                }
                .padding(.horizontal, DesignTokens.Spacing.cardInset)
                .padding(.vertical, 10)
                .adaptiveGlassSurface(.roundedRectangle(DesignTokens.Corner.xl))
                .shadow(color: .black.opacity(DesignTokens.Card.shadowOpacity), radius: 14, x: 0, y: 6)
                .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                .task(id: isPresented) {
                    guard isPresented else { return }
                    try? await Task.sleep(for: .seconds(3.5))
                    withAnimation(.easeOut(duration: DesignTokens.Motion.exitDuration)) {
                        isPresented = false
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isStaticText)
                .accessibilityLabel(Text("Copied"))
            }
        }
        .animation(.easeOut(duration: DesignTokens.Motion.exitDuration), value: isPresented)
    }
}
#endif
