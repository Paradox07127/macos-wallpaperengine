import LiveWallpaperCore
import SwiftUI

/// SCREENS S1: traffic lights are the system's own, this just reserves their space
/// (x 16 + 3×12pt dots + 2×8pt gaps).
struct TopBar<Trailing: View>: View {
    @Binding var page: EditDeskRouter.Page
    let workshopAvailable: Bool
    /// The window's own width, which `TopBarBudget` splits between the pill and the trailing cluster.
    let windowWidth: CGFloat
    /// nil on pages that carry a control of their own instead (S8's Steam menu).
    let status: StatusCapsule?
    @ViewBuilder let trailing: () -> Trailing

    @Environment(OnboardingProgress.self) private var progress: OnboardingProgress?

    /// What the budget cannot derive: the pill is sized by its own localized titles, the status
    /// capsule and the page's own controls by their content. Measured, so no number here restates theirs.
    @State private var pillWidth: CGFloat = 0
    @State private var statusWidth: CGFloat = 0
    @State private var pageControlsWidth: CGFloat = 0
    @State private var guideGroupWidth: CGFloat = 0

    private static var trafficLightReserve: CGFloat {
        68
    }

    private var budget: TopBarBudget.Layout {
        // The budget reserves a lone guide button; the gear sharing its capsule widens the cluster by the rest.
        let guideGroupExtra = max(0, guideGroupWidth - DesignTokens.iconButtonDiameter(.large))
        return TopBarBudget.layout(
            windowWidth: windowWidth, pillWidth: pillWidth,
            capsuleWidth: OnboardingCapsuleFit.width(progress: progress),
            statusWidth: statusWidth, pageControlsWidth: pageControlsWidth + guideGroupExtra
        )
    }

    var body: some View {
        // The pill sits under the cluster so the open status panel draws over it; the cluster's
        // clear reserve and spacer take no hits, so clicks between them still reach the pill.
        ZStack {
            NavPill(selection: $page, workshopAvailable: workshopAvailable)
                .pageGuideTarget(.navigation)
                .onGeometryChange(for: CGFloat.self, of: \.size.width) { pillWidth = $0 }
            HStack(spacing: 0) {
                Color.clear.frame(width: Self.trafficLightReserve)
                Spacer(minLength: 0)
                trailingContent
            }
        }
        .padding(.horizontal, DesignTokens.Spacing.lg)
        .frame(height: DesignTokens.EditDesk.Spacing.topBar)
        .background(WindowDragRegion())
    }

    private var trailingContent: some View {
        HStack(spacing: DesignTokens.EditDesk.Spacing.s12) {
            if budget.showsCapsule {
                OnboardingCapsule()
            }
            GlassToolbarGroup {
                PageGuideButton(context: .page(page), grouped: true)
                GlassToolbarItem("gearshape") { page = .settings }
                    .help(Text("Settings"))
                    .accessibilityLabel(Text("Settings"))
            }
            .fixedSize()
            .onGeometryChange(for: CGFloat.self, of: \.size.width) { guideGroupWidth = $0 }
            trailing()
                .onGeometryChange(for: CGFloat.self, of: \.size.width) { pageControlsWidth = $0 }
            // Stay compact, but give long status text only the space beside navigation.
            status
                .frame(maxWidth: budget.maximumStatusWidth, alignment: .trailing)
                .fixedSize(horizontal: true, vertical: false)
                .pageGuideTarget(.status)
                .onGeometryChange(for: CGFloat.self, of: \.size.width) { statusWidth = $0 }
        }
    }
}

extension TopBar where Trailing == EmptyView {
    init(
        page: Binding<EditDeskRouter.Page>,
        workshopAvailable: Bool,
        windowWidth: CGFloat,
        status: StatusCapsule?
    ) {
        self.init(
            page: page, workshopAvailable: workshopAvailable, windowWidth: windowWidth, status: status,
            trailing: { EmptyView() }
        )
    }
}
