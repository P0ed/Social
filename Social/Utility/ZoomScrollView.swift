import SwiftUI
import UIKit
import PhotosUI
import UniformTypeIdentifiers
import SocialShared
import SocialClientCore

final class ZoomScrollView: UIScrollView, UIScrollViewDelegate {
	private let picture: UIImageView
	private var lastSize = CGSize.zero

	init(image: UIImage) {
		picture = UIImageView(image: image)
		super.init(frame: .zero)
		delegate = self
		backgroundColor = .black
		picture.frame = CGRect(origin: .zero, size: image.size)
		addSubview(picture)
		contentSize = image.size
		showsHorizontalScrollIndicator = false
		let tap = UITapGestureRecognizer(target: self, action: #selector(doubleTap(_:)))
		tap.numberOfTapsRequired = 2
		addGestureRecognizer(tap)
	}

	required init?(coder: NSCoder) {
		fatalError("init(coder:) is unavailable")
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		guard bounds.width > 0, bounds.height > 0, lastSize != bounds.size else { return }
		lastSize = bounds.size
		let fit = bounds.width / max(1, picture.bounds.width)
		minimumZoomScale = fit
		maximumZoomScale = max(fit * 4, 1)
		zoomScale = fit
	}

	func viewForZooming(in scrollView: UIScrollView) -> UIView? {
		picture
	}

	@objc private func doubleTap(_ sender: UITapGestureRecognizer) {
		if zoomScale > minimumZoomScale * 1.1 {
			setZoomScale(minimumZoomScale, animated: true)
		} else {
			let point = sender.location(in: picture), scale = min(maximumZoomScale, minimumZoomScale * 2)
			zoom(
				to: CGRect(
					x: point.x - bounds.width / scale / 2, y: point.y - bounds.height / scale / 2,
					width: bounds.width / scale, height: bounds.height / scale), animated: true)
		}
	}
}
