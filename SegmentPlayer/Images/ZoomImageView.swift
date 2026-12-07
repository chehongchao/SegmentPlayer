import SwiftUI
import UIKit

/// Native scroll-view zoom, with paging gestures only when the picture is at fit scale.
struct ZoomImageView: UIViewRepresentable {
    let image: UIImage?
    let onTap: () -> Void
    let onPage: (Int) -> Void

    func makeUIView(context: Context) -> ImageCanvas { ImageCanvas() }
    func updateUIView(_ view: ImageCanvas, context: Context) {
        view.onTap = onTap
        view.onPage = onPage
        view.display(image)
    }
}

final class ImageCanvas: UIScrollView, UIScrollViewDelegate {
    var onTap: (() -> Void)?
    var onPage: ((Int) -> Void)?
    private let picture = UIImageView()
    private var lastBounds = CGSize.zero
    private var needsFit = true
    private var fitting = false
    private let nextSwipe = UISwipeGestureRecognizer()
    private let previousSwipe = UISwipeGestureRecognizer()

    init() {
        super.init(frame: .zero)
        backgroundColor = .black
        delegate = self
        minimumZoomScale = 1
        maximumZoomScale = 5
        showsVerticalScrollIndicator = false
        showsHorizontalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        picture.contentMode = .scaleAspectFit
        picture.isAccessibilityElement = true
        picture.accessibilityTraits = .image
        picture.accessibilityLabel = "图片"
        addSubview(picture)
        let tap = UITapGestureRecognizer(target: self, action: #selector(singleTap))
        let double = UITapGestureRecognizer(target: self, action: #selector(doubleTap(_:)))
        double.numberOfTapsRequired = 2
        tap.require(toFail: double)
        addGestureRecognizer(tap)
        addGestureRecognizer(double)
        nextSwipe.direction = .left
        previousSwipe.direction = .right
        nextSwipe.addTarget(self, action: #selector(page(_:)))
        previousSwipe.addTarget(self, action: #selector(page(_:)))
        addGestureRecognizer(nextSwipe)
        addGestureRecognizer(previousSwipe)
        updateGestures()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func display(_ image: UIImage?) {
        guard picture.image !== image else { return }
        picture.image = image
        needsFit = true
        setNeedsLayout()
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        guard !fitting, bounds.width > 0, bounds.height > 0 else { return }
        if needsFit || lastBounds != bounds.size {
            fitting = true
            needsFit = false
            lastBounds = bounds.size
            setZoomScale(1, animated: false)
            let size = picture.image?.size ?? .zero
            if size.width > 0, size.height > 0 {
                let scale = min(bounds.width / size.width, bounds.height / size.height)
                picture.frame = CGRect(origin: .zero, size: CGSize(width: size.width * scale, height: size.height * scale))
            } else { picture.frame = .zero }
            contentSize = picture.frame.size
            centerImage()
            contentOffset = CGPoint(x: -contentInset.left, y: -contentInset.top)
            fitting = false
        } else { centerImage() }
        updateGestures()
    }
    private func centerImage() {
        let x = max(0, (bounds.width - contentSize.width) / 2)
        let y = max(0, (bounds.height - contentSize.height) / 2)
        let inset = UIEdgeInsets(top: y, left: x, bottom: y, right: x)
        if contentInset != inset { contentInset = inset }
    }
    private func updateGestures() {
        let zoomed = zoomScale > minimumZoomScale + 0.02
        if panGestureRecognizer.isEnabled != zoomed { panGestureRecognizer.isEnabled = zoomed }
        if nextSwipe.isEnabled == zoomed { nextSwipe.isEnabled = !zoomed; previousSwipe.isEnabled = !zoomed }
    }
    func viewForZooming(in scrollView: UIScrollView) -> UIView? { picture.image == nil ? nil : picture }
    func scrollViewDidZoom(_ scrollView: UIScrollView) { if !fitting { centerImage() } }
    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) { updateGestures() }
    @objc private func singleTap() { onTap?() }
    @objc private func doubleTap(_ gesture: UITapGestureRecognizer) {
        guard picture.image != nil else { return }
        if zoomScale > 1.02 { setZoomScale(1, animated: true); return }
        let target: CGFloat = 2.5
        let center = gesture.location(in: picture)
        let size = CGSize(width: bounds.width / target, height: bounds.height / target)
        zoom(to: CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height), animated: true)
    }
    @objc private func page(_ gesture: UISwipeGestureRecognizer) {
        guard zoomScale <= minimumZoomScale + 0.02 else { return }
        onPage?(gesture.direction == .left ? 1 : -1)
    }
}
