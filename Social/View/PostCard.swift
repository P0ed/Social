import SwiftUI
import UIKit
import Common
import SocialClientCore

struct PostCard: View {
	@Environment(AppModel.self) private var model
	let post: Post
	var onLike: ((Post) -> Void)?
	var onDelete: (() -> Void)?
	@State private var showingActions = false
	@State private var preparingShare = false
	@State private var sharedPost: SharedPost?

	var body: some View {
		VStack(alignment: .leading, spacing: 12) {
			header
			image
			controls
		}
		.sheet(item: $sharedPost) { item in
			PostShareSheet(imageURL: item.imageURL, caption: post.caption)
				.onDisappear {
					try? FileManager.default.removeItem(at: item.imageURL)
				}
		}
	}

	private var header: some View {
		HStack {
			NavigationLink {
				ProfileView(member: post.author, own: post.author.id == model.me?.id)
			} label: {
				Text("\(post.author.username)")
					.font(.headline)
					.foregroundStyle(Color.primary)
			}
			Spacer()
			Text(post.createdAt, style: .relative)
				.font(.caption)
				.foregroundStyle(.secondary)
		}
		.padding(.horizontal)
	}

	private var image: some View {
		RemoteImage(post: post, thumbnail: false)
			.aspectRatio(
				CGFloat(post.width) / CGFloat(max(1, post.height)),
				contentMode: .fit
			)
	}

	private var controls: some View {
		HStack(alignment: .top) {
			like
			likesCount
			caption
			Spacer(minLength: 0)
			actions
		}
		.padding(.horizontal)
	}

	private var like: some View {
		Button("Like", systemImage: post.isLiked ? "star.fill" : "star") {
			Task {
				let updated = await model.like(post)
				onLike?(updated)
			}
		}
		.labelStyle(.iconOnly)
	}

	private var likesCount: some View {
		Text("\(post.likeCount)")
	}

	@ViewBuilder
	private var caption: some View {
		if let caption = post.caption {
			Text(caption).frame(maxWidth: .infinity, alignment: .leading)
		}
	}

	private var actions: some View {
		Button("Post actions", systemImage: "ellipsis") {
			showingActions = true
		}
		.labelStyle(.iconOnly)
		.disabled(preparingShare)
		.confirmationDialog("Post actions", isPresented: $showingActions, titleVisibility: .hidden) {
			Button("Share") {
				Task { await sharePost() }
			}
			if post.author.id == model.me?.id {
				Button("Remove", role: .destructive) {
					Task {
						if await model.delete(post) {
							onDelete?()
						}
					}
				}
			}
			Button("Cancel", role: .cancel) {}
		}
	}

	private func sharePost() async {
		guard !preparingShare else { return }
		preparingShare = true
		defer { preparingShare = false }
		let namespace = model.namespace
		let data = await model.image(post, thumbnail: false)
		guard namespace == model.namespace else { return }
		guard let data else {
			model.errorLog.record("Could not load the photo.", during: "Share post")
			return
		}
		do {
			let imageURL = FileManager.default.temporaryDirectory
				.appendingPathComponent("post-\(UUID()).jpg")
			try data.write(to: imageURL, options: .atomic)
			sharedPost = SharedPost(imageURL: imageURL)
		} catch {
			model.errorLog.record(error, during: "Share post")
		}
	}

	private struct SharedPost: Identifiable {
		let id = UUID()
		let imageURL: URL
	}
}

private struct PostShareSheet: UIViewControllerRepresentable {
	let imageURL: URL
	let caption: String?

	func makeUIViewController(context: Context) -> UIActivityViewController {
		var items: [Any] = [imageURL]
		if let caption, !caption.isEmpty {
			items.append(caption)
		}
		return UIActivityViewController(activityItems: items, applicationActivities: nil)
	}

	func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
