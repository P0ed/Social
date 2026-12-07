import SwiftUI

struct RemoveAccountControls: View {
	@Environment(AppModel.self) private var model
	@State private var confirming = false

	var body: some View {
		Button("Remove account", systemImage: "person.crop.circle.badge.minus", role: .destructive) {
			confirming = true
		}
		.disabled(model.busy)
		if model.removingAccount {
			ProgressView("Removing account…")
		}
		Text(
			"Clears all saved keys, drafts, posts, and images from this device. Your account and posts stay on the server."
		)
		.font(.caption).foregroundStyle(.secondary)
		.confirmationDialog("Remove account from this device?", isPresented: $confirming, titleVisibility: .visible) {
			Button("Remove account", role: .destructive) {
				Task { await model.removeAccount() }
			}
			Button("Cancel", role: .cancel) {}
		} message: {
			Text(
				"All saved keys, drafts, and cached content will be cleared. Save your account key before continuing so you can sign in again. Your server account will remain."
			)
		}
	}
}
