import SwiftUI
import SocialShared
import SocialClientCore

struct RootView: View {
	@Environment(AppModel.self) private var model
	@State private var compose = false
	@State private var selectedTab: Destination = .feed

	private enum Destination: Hashable {
		case feed, people, profile, compose
	}

	private var selection: Binding<Destination> {
		Binding(
			get: { selectedTab },
			set: { destination in
				if destination == .compose {
					compose = true
				} else {
					selectedTab = destination
				}
			}
		)
	}

	var body: some View {
		Group {
			if model.identity?.accountID == nil {
				WelcomeView()
			} else {
				TabView(selection: selection) {
					Tab("Feed", systemImage: "film", value: .feed) { NavigationStack { FeedView() } }
					Tab("People", systemImage: "person.2", value: .people) { NavigationStack { PeopleView() } }
					Tab("Profile", systemImage: "person.crop.circle", value: .profile) {
						NavigationStack {
							if let me = model.me {
								ProfileView(member: me, own: true)
							}
						}
					}
					Tab("New post", systemImage: "plus", value: .compose, role: .prominent) {
						EmptyView()
					}
				}
				.sheet(isPresented: $compose) { ComposerView() }
			}
		}
		.tint(.socialistRed)
		.disabled(model.removingAccount)
	}
}
