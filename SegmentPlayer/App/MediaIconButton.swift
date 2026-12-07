import SwiftUI

/// Instant press feedback with an accessible, full-size hit region.
struct MediaPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.55 : 1)
            .scaleEffect(configuration.isPressed ? 0.93 : 1)
            .background(configuration.isPressed ? Color.white.opacity(0.15) : Color.clear, in: RoundedRectangle(cornerRadius: 12))
            .contentShape(Rectangle())
    }
}

struct MediaIconButton: View {
    var icon: String
    var title: String
    var highlighted = false
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 20, weight: .medium))
                .foregroundStyle(highlighted ? Color.blue : Color.white)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(MediaPressStyle())
        .accessibilityLabel(title)
    }
}
