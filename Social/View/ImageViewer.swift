import SwiftUI
import UIKit
import PhotosUI
import UniformTypeIdentifiers
import SocialShared
import SocialClientCore

struct ImageViewer: View {
	@Environment(AppModel.self) private var model
	@Environment(\.dismiss) private var dismiss
	let post: Post
	@State private var image: UIImage?
	@State private var loaded = false

	var body: some View {
		NavigationStack {
			Group {
				if let image {
					ZoomImage(image: image).ignoresSafeArea(edges: .bottom)
				} else if loaded {
					ContentUnavailableView(
						"Image unavailable", systemImage: "photo", description: Text("Reconnect to load this image."))
				} else {
					ProgressView("Loading image…")
				}
			}
			.background(.black).navigationTitle("@\(post.author.username)").navigationBarTitleDisplayMode(.inline)
			.toolbar { Button("Done") { dismiss() } }
			.task {
				if let data = await model.image(post, thumbnail: false) {
					let decoded =
						await Task.detached(priority: .userInitiated) {
							MediaPreparation.downsample(data, edge: 8_192)
						}
						.value
					if let decoded {
						image = UIImage(cgImage: decoded)
					}
				}
				loaded = true
			}
		}
	}
}
