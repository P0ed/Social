import SwiftUI

struct ServerControls: View {
	@Environment(AppModel.self) private var model
	@State private var address = ""

	var body: some View {
		TextField("Server URL", text: $address)
			.textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
			.accessibilityLabel("Server URL")
			.disabled(model.busy)
		Text(
			"Enter an HTTP or HTTPS address, including its port. You can change it without changing your username or account key."
		)
		.font(.caption).foregroundStyle(.secondary)
		Button("Save server URL") {
			Task { await model.changeServerURL(address) }
		}
		.disabled(
			model.busy || address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || address == model.serverURL
		)
		.onAppear { address = model.serverURL }
		.onChange(of: model.serverURL) { _, value in address = value }
	}
}
