import SwiftUI
import Common
import SocialClientCore

struct ProfileView: View {
	@Environment(AppModel.self) private var model
	let member: Member
	var own = false
	var reloadID = 0
	@State private var current: Member?
	@State private var posts: [Post] = []
	@State private var cursor: String?
	@State private var loading = false
	@State private var importing = false
	@State private var settings = false
	var shown: Member { own ? (model.me ?? member) : (current ?? model.people.first { $0.id == member.id } ?? member) }

	var body: some View {
		ScrollView {
			LazyVStack(alignment: .leading, spacing: 20) {
				header
					.padding(.horizontal)
					.frame(maxWidth: 900, alignment: .leading)
					.frame(maxWidth: .infinity)
				photoGrid
				Group {
					if cursor != nil {
						Button("Load more") { Task { await load(reset: false) } }.disabled(loading)
							.task { await load(reset: false) }
					}
					if loading {
						ProgressView()
					}
				}
				.padding(.horizontal)
				.frame(maxWidth: 900, alignment: .leading)
				.frame(maxWidth: .infinity)
			}
			.padding(.vertical)
		}
		.navigationTitle(own ? "Profile" : "\(member.username)").navigationBarTitleDisplayMode(.inline)
		.toolbar {
			if own {
				ToolbarItemGroup(placement: .topBarTrailing) {
					if model.debugModeEnabled {
						NavigationLink {
							LogsView(log: model.errorLog)
						} label: {
							Label("Logs", systemImage: "doc.text")
						}
					}
					Button("Account", systemImage: "key") { settings = true }
				}
			}
		}
		.task { await load(reset: true) }
		.onChange(of: reloadID) { _, _ in
			Task { await load(reset: true) }
		}
		.sheet(isPresented: $settings) {
			NavigationStack {
				Form {
					Section {
						Text("\(shown.username)")
					}
					Section("Server") {
						ServerControls()
					}
					Section {
						Button("Import account key") { importing = true }
						AccountKeyControls()
					}
					Section {
						Text("For help recovering your account, email [poed@me.com](mailto:poed@me.com).")
							.font(.caption).foregroundStyle(.secondary)
						RemoveAccountControls()
					}
				}
				.navigationTitle("Account").toolbar { Button("Done") { settings = false } }
				.sheet(isPresented: $importing) { ImportKeyView() }
				.interactiveDismissDisabled(model.busy)
			}
		}
	}

	private var header: some View {
		VStack(alignment: .leading, spacing: 20) {
			Text("\(shown.username)")
				.font(.title.bold())
			Text("\(shown.postCount) posts · \(shown.followers) followers · \(shown.following) following")
				.foregroundStyle(.secondary)

			if !own && member.id != model.me?.id {
				Button(shown.isFollowing ? "Unfollow" : "Follow") {
					Task {
						let previous = shown
						var optimistic = previous
						optimistic.isFollowing.toggle()
						optimistic.followers += optimistic.isFollowing ? 1 : -1
						current = optimistic
						await model.follow(previous)
						current = model.people.first { $0.id == member.id } ?? previous
						await load(reset: true)
					}
				}
				.buttonStyle(.borderedProminent)
			}
			if posts.isEmpty && !loading {
				ContentUnavailableView("No posts yet", systemImage: "photo.on.rectangle")
			}
		}
		.frame(maxWidth: .infinity, alignment: .leading)
	}

	private var photoGrid: some View {
		let columns = Array(repeating: GridItem(.flexible(minimum: 0), spacing: 0), count: 3)
		return LazyVGrid(columns: columns, spacing: 0) {
			ForEach(posts) { post in
				NavigationLink {
					PostDetail(post: post)
				} label: {
					Color.clear
						.aspectRatio(1, contentMode: .fit)
						.overlay {
							RemoteImage(post: post, thumbnail: true, contentMode: .fill)
						}
						.clipped()
						.contentShape(Rectangle())
				}
				.buttonStyle(.plain)
			}
		}
	}

	private func load(reset: Bool) async {
		guard let api = model.api, !loading else { return }
		loading = true
		defer { loading = false }
		do {
			let suffix =
				!reset
				? cursor.map {
					"?cursor="
						+ ($0.addingPercentEncoding(
							withAllowedCharacters: .urlQueryAllowed.subtracting(CharacterSet(charactersIn: "+&=")))
							?? "")
				} ?? "" : ""
			let page: Page<Post> = try await api.request("/v1/users/\(member.id)/posts\(suffix)")
			let updated: Member = try await api.request("/v1/users/\(member.id)")
			guard model.api === api else { return }
			current = updated
			if own {
				model.me = updated
			}
			if reset {
				posts = page.items
			} else {
				let seen = Set(posts.map(\.id))
				posts += page.items.filter { !seen.contains($0.id) }
			}
			cursor = page.nextCursor
		} catch {
			guard model.api === api else { return }
			model.errorLog.record(error, during: "Load profile")
		}
	}
}
