import SwiftUI
import UIKit

/// Screen direction is independent of the rendering view and playback lifetime.
@MainActor
enum OrientationController {
    static func apply(_ orientation: PlayerOrientation, scene explicitScene: UIWindowScene? = nil, onError: ((String) -> Void)? = nil) {
        let mask: UIInterfaceOrientationMask
        switch orientation {
        case .portrait: mask = .portrait
        case .landscape: mask = .landscape
        case .automatic: mask = [.portrait, .landscapeLeft, .landscapeRight]
        }
        AppDelegate.orientationMask = mask
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = explicitScene ?? scenes.first(where: { $0.activationState == .foregroundActive && $0.windows.contains(where: \.isKeyWindow) })
            ?? scenes.first(where: { $0.activationState == .foregroundActive }),
              let root = scene.windows.first(where: \.isKeyWindow)?.rootViewController else { return }
        // Media views call this after appearance or sheet dismissal, using their own scene.
        var controller: UIViewController? = root
        while let current = controller {
            current.setNeedsUpdateOfSupportedInterfaceOrientations()
            controller = current.presentedViewController
        }
        // A broad automatic mask permits system rotation; no forced jump is needed.
        let current = scene.interfaceOrientation
        let alreadyAllowed = (current.isLandscape && mask.contains(.landscape)) || (current == .portrait && mask.contains(.portrait))
        if !alreadyAllowed {
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { error in
                Task { @MainActor in onError?("无法切换屏幕方向：\(error.localizedDescription)") }
            }
        }
    }
}
