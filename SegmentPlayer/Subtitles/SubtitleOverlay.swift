import SwiftUI

extension SubtitleColor {
    var swiftUIColor: Color {
        switch self {
        case .white: return .white
        case .yellow: return Color(red: 1, green: 0.88, blue: 0.43)
        case .cyan: return .cyan
        case .green: return .green
        }
    }
}

struct SubtitleOverlay: View {
    let subtitles: SubtitleSession
    let engine: VLCPlayerEngine
    let videoRect: CGRect
    var body: some View {
        // Stable UUIDs retain each track's own color and position even during gaps in other tracks.
        ForEach(subtitles.tracks.filter(\.enabled)) { track in
            let text = subtitles.text(for: track, at: engine.position)
            if !text.isEmpty {
                Text(text)
                    .font(.system(size: CGFloat(max(12, min(48, track.style.size))), weight: .semibold))
                    .foregroundStyle(track.style.color.swiftUIColor)
                    .multilineTextAlignment(.center)
                    .shadow(color: .black, radius: 2, x: 1, y: 1)
                    .shadow(color: .black, radius: 2, x: -1, y: -1)
                    .padding(.horizontal, 6).padding(.vertical, 3)
                    .background(track.style.background ? Color.black.opacity(0.65) : Color.clear, in: RoundedRectangle(cornerRadius: 4))
                    .frame(maxWidth: max(1, videoRect.width - 20))
                    .position(x: videoRect.midX, y: videoRect.minY + videoRect.height * CGFloat(min(0.94, max(0.06, track.style.verticalPosition))))
            }
        }
        .allowsHitTesting(false)
    }
}
