import SwiftUI
import Common
import SocialClientCore

struct RootView: View {
	@Environment(AppModel.self) private var model
	@State private var selectedTab: Destination = .feed
	@State private var peopleReloadID = 0
	@State private var profileReloadID = 0

	private enum Destination: Hashable {
		case feed, people, profile, compose
	}

	private var selection: Binding<Destination> {
		Binding(
			get: { selectedTab },
			set: { destination in
				if destination == selectedTab {
					switch destination {
					case .feed:
						Task { await model.refresh() }
					case .people:
						peopleReloadID += 1
					case .profile:
						profileReloadID += 1
					case .compose:
						break
					}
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
					Tab("Feed", systemImage: "film", value: .feed) {
						NavigationStack {
							FeedView()
						}
					}
					Tab("People", systemImage: "person.2", value: .people) {
						NavigationStack {
							PeopleView(reloadID: peopleReloadID)
						}
					}
					Tab("Profile", systemImage: "person.crop.circle", value: .profile) {
						NavigationStack {
							if let me = model.me {
								ProfileView(member: me, own: true, reloadID: profileReloadID)
							}
						}
					}
				}
			}
		}
		.tint(.socialistRed)
		.disabled(model.removingAccount)
	}
}
