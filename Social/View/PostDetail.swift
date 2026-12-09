import SwiftUI
import Common
import SocialClientCore

struct PostDetail: View {
	@Environment(AppModel.self) private var model
	@Environment(\.dismiss) private var dismiss
	@State var post: Post

	var body: some View {
		ScrollView {
			VStack(alignment: .leading, spacing: 16) {
				PostCard(
					post: model.feed.first { $0.id == post.id } ?? post, onLike: { post = $0 }, onDelete: { dismiss() })
			}
			.padding(.vertical)
		}
		.navigationTitle("Post").navigationBarTitleDisplayMode(.inline)
		.task {
			guard let api = model.api else { return }
			do {
				post = try await api.request("/v1/posts/\(post.id)")
			} catch {
				model.errorLog.record(error, during: "Load post")
			}
		}
	}
}
