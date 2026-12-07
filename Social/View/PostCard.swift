import SwiftUI
import SocialShared
import SocialClientCore

struct PostCard: View {
	@Environment(AppModel.self) private var model
	let post: Post
	var onLike: ((Post) -> Void)?
	var onDelete: (() -> Void)?
	@State private var viewing = false
	@State private var confirmingDelete = false

	var body: some View {
		VStack(alignment: .leading, spacing: 12) {
			HStack {
				NavigationLink {
					ProfileView(member: post.author, own: post.author.id == model.me?.id)
				} label: {
					Text("@\(post.author.username)").font(.headline)
				}
				Spacer()
				Text(post.createdAt, style: .relative).font(.caption).foregroundStyle(.secondary)
			}
			.padding(.horizontal)
			Button {
				viewing = true
			} label: {
				RemoteImage(post: post, thumbnail: false)
					.aspectRatio(CGFloat(post.width) / CGFloat(max(1, post.height)), contentMode: .fit)
			}
			.buttonStyle(.plain)
			HStack(alignment: .top) {
				Button {
					Task {
						let updated = await model.like(post)
						onLike?(updated)
					}
				} label: {
					Label("\(post.likeCount)", systemImage: post.isLiked ? "star.fill" : "star")
				}
				.tint(post.isLiked ? .socialistGray : .socialistRed as Color)

				if let caption = post.caption {
					Text(caption).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
				}
				Spacer(minLength: 0)
				if post.author.id == model.me?.id {
					Button("Delete", systemImage: "trash", role: .destructive) {
						confirmingDelete = true
					}
					.labelStyle(.iconOnly)
				}
			}
			.padding(.horizontal)
		}
		.fullScreenCover(isPresented: $viewing) { ImageViewer(post: post) }
		.confirmationDialog("Delete this post?", isPresented: $confirmingDelete, titleVisibility: .visible) {
			Button("Delete post", role: .destructive) {
				Task {
					if await model.delete(post) {
						onDelete?()
					}
				}
			}
		}
	}
}
