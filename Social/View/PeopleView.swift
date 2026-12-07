import SwiftUI
import SocialShared
import SocialClientCore

struct PeopleView: View {
	@Environment(AppModel.self) private var model
	@State private var query = ""

	var body: some View {
		List(model.people) { member in
			HStack {
				NavigationLink {
					ProfileView(member: member)
				} label: {
					Label("@\(member.username)", systemImage: "person.crop.circle")
				}
				if member.id != model.me?.id {
					Button(member.isFollowing ? "Following" : "Follow") { Task { await model.follow(member) } }
						.buttonStyle(.bordered)
				}
			}
		}
		.navigationTitle("People").searchable(text: $query, prompt: "Search usernames")
		.task(id: query) {
			try? await Task.sleep(for: .milliseconds(200))
			if !Task.isCancelled {
				await model.search(query)
			}
		}
		.refreshable { await model.search(query) }
	}
}
