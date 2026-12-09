import SwiftUI

/// Non-interactive, intrinsic-size feedback; does not own chrome visibility.
struct PlayerGestureHUD: View {
    let feedback: GestureFeedback

    var body: some View {
        Group {
            if let level = feedback.level {
                VStack(spacing: 7) {
                    GeometryReader { geo in
                        ZStack(alignment: .bottom) {
                            Capsule().fill(.white.opacity(0.23))
                            Capsule().fill(.white)
                                .frame(height: geo.size.height * CGFloat(min(1, max(0, level))))
                        }
                    }
                    .frame(width: 10, height: 64)
                    Image(systemName: feedback.icon)
                        .font(.system(size: 15, weight: .medium))
                    Text(feedback.text)
                        .font(.caption2.weight(.medium).monospacedDigit())
                }
                .padding(.horizontal, 10).padding(.vertical, 12)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20))
            } else {
                Label(feedback.text, systemImage: feedback.icon)
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(.ultraThinMaterial, in: Capsule())
            }
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .shadow(color: .black.opacity(0.2), radius: 6, y: 2)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
