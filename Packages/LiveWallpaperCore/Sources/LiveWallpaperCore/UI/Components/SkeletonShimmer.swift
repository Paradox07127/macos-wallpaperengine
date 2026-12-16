import SwiftUI

public struct SkeletonShimmer: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var sweeping = false

    public init() {}

    public var body: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.07))
            .overlay {
                if !reduceMotion {
                    GeometryReader { proxy in
                        let band = proxy.size.width * 0.6
                        LinearGradient(colors: [.clear, Color.primary.opacity(0.09), .clear],
                                       startPoint: .leading, endPoint: .trailing)
                            .frame(width: band)
                            .offset(x: sweeping ? proxy.size.width : -band)
                            .animation(sweeping ? DesignTokens.Motion.shimmer : nil, value: sweeping)
                    }
                    .clipped()
                }
            }
            .onAppear { sweeping = true }
            .onDisappear { sweeping = false }
            .accessibilityHidden(true)
    }
}
