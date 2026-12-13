#if !LITE_BUILD
import LiveWallpaperCore
import SwiftUI

struct CopiedToast: View {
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
                .padding(.horizontal, DesignTokens.EditDesk.Spacing.s14)
                .padding(.vertical, DesignTokens.EditDesk.Spacing.s8)
                .adaptiveGlassSurface(.capsule, tint: DesignTokens.Colors.Status.active)
                .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                .task(id: isPresented) {
                    guard isPresented else { return }
                    // Cancelled means this toast is already gone; dismissing now could hide the next one.
                    do { try await Task.sleep(for: .seconds(3.5)) } catch { return }
                    withAnimation(DesignTokens.motion(reduceMotion, DesignTokens.Motion.stateChange)) {
                        isPresented = false
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isStaticText)
                .accessibilityLabel(Text("Copied"))
            }
        }
        .animation(
            DesignTokens.motion(
                reduceMotion,
                isPresented ? DesignTokens.Motion.modalPresentation(reduceMotion: reduceMotion) : DesignTokens.Motion.stateChange
            ),
            value: isPresented
        )
    }
}
#endif
