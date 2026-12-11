import SwiftUI
import UIKit

struct PinchZoomPhoto: UIViewRepresentable {
	let image: UIImage

	func makeUIView(context: Context) -> PhotoView { PhotoView() }

	func updateUIView(_ view: PhotoView, context: Context) {
		view.photo.image = image
	}

	final class PhotoView: UIView, UIGestureRecognizerDelegate {
		let photo = UIImageView()
		private var overlay: UIView?
		private var anchor = CGPoint.zero
		private weak var pausedPan: UIPanGestureRecognizer?

		init() {
			super.init(frame: .zero)
			photo.contentMode = .scaleAspectFit
			addSubview(photo)
			let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch))
			pinch.delegate = self
			addGestureRecognizer(pinch)
		}

		required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

		override func layoutSubviews() {
			super.layoutSubviews()
			if photo.superview === self { photo.frame = bounds }
		}

		override func didMoveToWindow() {
			super.didMoveToWindow()
			if window == nil { restorePhoto() }
		}

		func gestureRecognizer(
			_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
		) -> Bool {
			guard let scroll = other.view as? UIScrollView else { return false }
			return other === scroll.panGestureRecognizer
		}

		@objc private func handlePinch(_ pinch: UIPinchGestureRecognizer) {
			switch pinch.state {
			case .began:
				guard let window else { return }
				restorePhoto()
				for case let scroll as UIScrollView in sequence(first: self as UIView, next: \.superview) {
					if scroll.panGestureRecognizer.isEnabled {
						pausedPan = scroll.panGestureRecognizer
						pausedPan?.isEnabled = false
					}
					break
				}
				let overlay = UIView(frame: window.bounds)
				overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
				overlay.isUserInteractionEnabled = false
				overlay.accessibilityElementsHidden = true
				window.addSubview(overlay)
				self.overlay = overlay
				let frame = convert(bounds, to: overlay)
				overlay.addSubview(photo)
				photo.frame = frame
				let location = pinch.location(in: overlay)
				anchor = CGPoint(x: location.x - frame.midX, y: location.y - frame.midY)
				fallthrough
			case .changed:
				guard let overlay, pinch.numberOfTouches >= 2 else { return }
				let scale = min(max(pinch.scale, 1), 4)
				let location = pinch.location(in: overlay)
				photo.transform = CGAffineTransform(scaleX: scale, y: scale)
				photo.center = CGPoint(x: location.x - anchor.x * scale, y: location.y - anchor.y * scale)
				overlay.backgroundColor = UIColor.black.withAlphaComponent(min((scale - 1) * 0.5, 0.65))
			case .ended, .cancelled, .failed:
				guard let overlay else { return }
				let frame = convert(bounds, to: overlay)
				UIView.animate(
					withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.22,
					animations: {
						self.photo.transform = .identity
						self.photo.frame = frame
						overlay.backgroundColor = .clear
					},
					completion: { _ in
						if self.overlay === overlay { self.restorePhoto() }
					})
			default:
				break
			}
		}

		private func restorePhoto() {
			guard let overlay else { return }
			self.overlay = nil
			photo.layer.removeAllAnimations()
			photo.transform = .identity
			addSubview(photo)
			photo.frame = bounds
			overlay.removeFromSuperview()
			pausedPan?.isEnabled = true
			pausedPan = nil
		}
	}
}
