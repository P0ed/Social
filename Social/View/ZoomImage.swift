import SwiftUI
import UIKit
import PhotosUI
import UniformTypeIdentifiers
import SocialShared
import SocialClientCore

struct ZoomImage: UIViewRepresentable {
	let image: UIImage

	func makeUIView(context: Context) -> ZoomScrollView {
		ZoomScrollView(image: image)
	}

	func updateUIView(_ uiView: ZoomScrollView, context: Context) {}
}
