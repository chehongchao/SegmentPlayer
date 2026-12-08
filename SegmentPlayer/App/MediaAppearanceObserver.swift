import SwiftUI
import UIKit

/// Reports UIKit appearance completion and the window scene that owns the media view.
/// The observer has no playback or orientation policy and never intercepts touches.
@MainActor
struct MediaAppearanceObserver: UIViewControllerRepresentable {
    let onDidAppear: (UIWindowScene) -> Void

    func makeUIViewController(context: Context) -> Controller {
        let controller = Controller()
        controller.onDidAppear = onDidAppear
        return controller
    }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.onDidAppear = onDidAppear
    }

    final class Controller: UIViewController {
        var onDidAppear: ((UIWindowScene) -> Void)?

        override func loadView() {
            let background = UIView()
            background.backgroundColor = .clear
            background.isUserInteractionEnabled = false
            view = background
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            guard let scene = view.window?.windowScene else { return }
            onDidAppear?(scene)
        }
    }
}
