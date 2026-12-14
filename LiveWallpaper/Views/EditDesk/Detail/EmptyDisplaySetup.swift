import LiveWallpaperCore
import SwiftUI

/// Setup actions for a display without a configured wallpaper.
struct EmptyDisplaySetup<Accessory: View>: View {
    let screen: Screen
    let chooseFile: () -> Void
    let applyWebSource: (HTMLSource) -> Void
    /// nil while the wallpaper library is empty.
    var chooseFromLibrary: (() -> Void)?
    var browseWorkshop: (() -> Void)?
    @ViewBuilder let accessory: Accessory
    @State private var showsWebSetup = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            VStack(spacing: 0) {
                Spacer(minLength: 24)
                accessory
                    .frame(width: showsWebSetup ? webSetupWidth(in: proxy.size) : introductionWidth)
                    .padding(.bottom, DesignTokens.EditDesk.Spacing.s12)
                if showsWebSetup {
                    HTMLEmptyState(apply: applyWebSource)
                        .frame(width: webSetupWidth(in: proxy.size), height: min(380, proxy.size.height - 100))
                        .adaptiveGlassSurface(.roundedRectangle(DesignTokens.Corner.sheet))
                        .overlay(alignment: .topLeading) {
                            GlassIconButton("chevron.left") { showsWebSetup = false }
                                .help(Text("Set up this display"))
                                .accessibilityLabel(Text("Set up this display"))
                                .padding(DesignTokens.Spacing.lg)
                        }
                } else {
                    introduction
                }
                Spacer(minLength: 24)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
        }
        .animation(reduceMotion ? DesignTokens.Motion.reducedMotionFade : DesignTokens.Motion.disclosure, value: showsWebSetup)
    }

    private let introductionWidth: CGFloat = 520

    private func webSetupWidth(in size: CGSize) -> CGFloat {
        min(540, size.width - 64)
    }

    private var introduction: some View {
        IllustratedEmptyState(
            symbol: "photo",
            title: "No Wallpaper Yet",
            message: "Choose a wallpaper for this display, or drop a file here.",
            accessibilityChildren: .contain
        ) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: DesignTokens.Spacing.md) { setupButtons }
                VStack(spacing: DesignTokens.Spacing.sm) { setupButtons }
            }
            .padding(.top, DesignTokens.Spacing.xs)
        }
        .frame(width: introductionWidth)
    }

    @ViewBuilder
    private var setupButtons: some View {
        Button("Choose File", action: chooseFile)
            .buttonStyle(.borderedProminent)
        if let chooseFromLibrary {
            Button("Open Wallpaper Library", action: chooseFromLibrary)
                .buttonStyle(.bordered)
        }
        #if !LITE_BUILD
        if let browseWorkshop {
            Button("Browse Workshop", action: browseWorkshop)
                .buttonStyle(.bordered)
        }
        #endif
        Button("Web") { showsWebSetup = true }
            .buttonStyle(.bordered)
            .atlasRole("EmptyDisplayWeb")
    }
}
