import SwiftUI
import SocialShared
import SocialClientCore

@main
struct SocialApp: App {
	@State private var model = AppModel()
	@Environment(\.scenePhase) private var phase

	var body: some Scene {
		WindowGroup {
			RootView().id(model.namespace).environment(model)
				.task { await model.start() }
				.onChange(of: phase) { _, value in
					if value == .active {
						Task { await model.refresh() }
					}
				}
				.alert(
					"Unable to complete",
					isPresented: Binding(
						get: { model.error != nil },
						set: {
							if !$0 {
								model.error = nil
							}
						})
				) {
					Button("OK") { model.error = nil }
				} message: {
					Text(model.error ?? "")
				}
		}
	}
}
