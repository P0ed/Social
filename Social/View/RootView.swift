import SwiftUI
import SocialShared
import SocialClientCore

struct RootView: View {
	@Environment(AppModel.self) private var model
	@State private var compose = false

	var body: some View {
		Group {
			if model.identity?.accountID == nil {
				WelcomeView()
			} else {
				TabView {
					Tab("Feed", systemImage: "rectangle.stack") { NavigationStack { FeedView() } }
					Tab("People", systemImage: "person.2") { NavigationStack { PeopleView() } }
					Tab("Profile", systemImage: "person.crop.circle") {
						NavigationStack {
							if let me = model.me {
								ProfileView(member: me, own: true)
							}
						}
					}
				}
				.safeAreaInset(edge: .bottom, alignment: .trailing) {
					Button {
						compose = true
					} label: {
						Label("New post", systemImage: "plus").padding(12)
					}
					.buttonStyle(.borderedProminent).clipShape(Capsule()).padding(.horizontal).padding(.bottom, 8)
				}
				.sheet(isPresented: $compose) { ComposerView() }
			}
		}
		.tint(.socialistRed)
	}
}
