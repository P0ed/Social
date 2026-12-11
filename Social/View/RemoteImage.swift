import SwiftUI
import UIKit
import PhotosUI
import UniformTypeIdentifiers
import Common
import SocialClientCore

struct RemoteImage: View {
	@Environment(AppModel.self) private var model
	let post: Post
	let thumbnail: Bool
	var contentMode: ContentMode = .fit
	@State private var image: UIImage?
	@State private var loaded = false

	var body: some View {
		Group {
			if let image {
				if thumbnail {
					Image(uiImage: image).resizable().aspectRatio(contentMode: contentMode)
				} else {
					PinchZoomPhoto(image: image)
						.aspectRatio(image.size, contentMode: contentMode)
						.accessibilityElement(children: .ignore)
						.accessibilityAddTraits(.isImage)
				}
			} else {
				ZStack {
					Color.secondary.opacity(0.08)
					if loaded {
						Label("Image not saved", systemImage: "photo")
							.font(.caption).foregroundStyle(.secondary)
					} else {
						ProgressView()
					}
				}
			}
		}
		.task(id: "\(model.namespace ?? ""):\(post.id):\(model.stale)") {
			image = nil
			loaded = false
			if let data = await model.image(post, thumbnail: thumbnail) {
				let edge = thumbnail ? 512 : 2_048
				let decoded =
					await Task.detached(priority: .userInitiated) { MediaPreparation.downsample(data, edge: edge) }
					.value
				if let decoded {
					image = UIImage(cgImage: decoded)
				} else {
					model.errorLog.record(
						"Could not decode the image.", during: thumbnail ? "Show thumbnail" : "Show photo")
				}
			}
			loaded = true
		}
		.accessibilityLabel(post.caption ?? "Photo by \(post.author.username)")
	}
}
