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
        let tracks = subtitles.tracks.filter(\.enabled)
        if !tracks.isEmpty, videoRect.width > 0, videoRect.height > 0 {
            SubtitleTextLayout(global: subtitles.globalPosition, embedded: subtitles.embeddedID >= 0,
                               overrides: tracks.map { $0.style.verticalPosition }) {
                ForEach(tracks) { track in
                    let text = subtitles.text(for: track, at: engine.position)
                    // Reserve a line during cue gaps so the upper track does not
                    // immediately jump into the lower track's reserved position.
                    Text(text.isEmpty ? " " : text)
                        .font(.system(size: CGFloat(max(12, min(48, track.style.size))), weight: .semibold))
                        .foregroundStyle(track.style.color.swiftUIColor)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .shadow(color: .black, radius: 2, x: 1, y: 1)
                        .shadow(color: .black, radius: 2, x: -1, y: -1)
                        .padding(.horizontal, 6).padding(.vertical, 3)
                        .background(track.style.background ? Color.black.opacity(0.65) : Color.clear, in: RoundedRectangle(cornerRadius: 4))
                        .opacity(text.isEmpty ? 0 : 1)
                        .accessibilityHidden(text.isEmpty)
                }
            }
            .frame(width: videoRect.width, height: videoRect.height)
            .clipped()
            .position(x: videoRect.midX, y: videoRect.midY)
            .allowsHitTesting(false)
        }
    }
}

private struct SubtitleTextLayout: Layout {
    let global: Double
    let embedded: Bool
    let overrides: [Double?]

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let textProposal = ProposedViewSize(width: max(1, bounds.width - 20), height: nil)
        let sizes = subviews.map { $0.sizeThatFits(textProposal) }
        let centers = SubtitlePlacement.centers(height: Double(bounds.height), heights: sizes.map { Double($0.height) },
                                                overrides: overrides, global: global, embedded: embedded)
        for (index, subview) in subviews.enumerated() where index < centers.count {
            subview.place(at: CGPoint(x: bounds.midX, y: bounds.minY + CGFloat(centers[index])),
                          anchor: .center, proposal: textProposal)
        }
    }
}
