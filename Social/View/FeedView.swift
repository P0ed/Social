import SwiftUI
import Common
import SocialClientCore

struct FeedView: View {
	@Environment(AppModel.self) private var model
	@State private var compose = false

	var body: some View {
		ScrollView {
			LazyVStack(spacing: 24) {
				HStack {
					Image(systemName: model.stale ? "wifi.slash" : "checkmark.circle")
					Text(model.status).font(.caption)
					Spacer()
				}
				.foregroundStyle(.secondary).padding(.horizontal)
				if model.feed.isEmpty {
					ContentUnavailableView(
						"Your feed is ready", systemImage: "rectangle.stack",
						description: Text(
							"Follow people or share your first photo. Saved posts will appear here when you’re offline."
						))
				}
				ForEach(model.feed) { post in PostCard(post: post) }
				if model.hasMore {
					Button("Load more") { Task { await model.more() } }.task { await model.more() }
						.disabled(model.loadingFeed)
				}
				if model.loadingFeed {
					ProgressView()
				}
			}
			.padding(.vertical).frame(maxWidth: 720).frame(maxWidth: .infinity)
		}
		.navigationTitle("Feed")
		.toolbar {
//			if model {
				Button("New post", systemImage: "plus") { compose = true }
//			}
		}
		.sheet(isPresented: $compose) { ComposerView() }
	}
}
