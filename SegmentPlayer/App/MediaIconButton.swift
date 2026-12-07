import SwiftUI

/// Shared media chrome, independent of the VLC and image renderers.
struct MediaIconButton: View {
    var icon: String
    var title: String
    var highlighted = false
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 20, weight: .medium))
                .foregroundStyle(highlighted ? Color.blue : Color.white)
                .frame(minWidth: 44, minHeight: 44)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }
}

