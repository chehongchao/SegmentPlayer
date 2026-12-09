import SwiftUI

/// Non-interactive feedback; vertical gestures use one top-centered horizontal HUD.
struct PlayerGestureHUD: View {
    let feedback: GestureFeedback

    var body: some View {
        Group {
            if let level = feedback.level {
                VStack(spacing: 7) {
                    HStack(spacing: 7) {
                        Image(systemName: feedback.icon)
                            .font(.system(size: 15, weight: .medium))
                        Text(feedback.kind == .brightness ? "亮度" : "音量")
                            .font(.subheadline.weight(.medium))
                        Spacer(minLength: 4)
                        Text(feedback.text)
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                    }
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(.white.opacity(0.23))
                            Capsule().fill(.white)
                                .frame(width: geo.size.width * CGFloat(min(1, max(0, level))))
                        }
                    }
                    .frame(height: 5)
                }
                .frame(width: 154)
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18))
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
