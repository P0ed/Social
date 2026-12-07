import SwiftUI
import SocialShared
import SocialClientCore

struct WelcomeView: View {
	@Environment(AppModel.self) private var model
	@State private var username = ""
	@State private var importing = false

	var body: some View {
		NavigationStack {
			Form {
				Section("Server") {
					Image(systemName: "star.fill").font(.system(size: 64))
						.foregroundStyle(.socialistRed).frame(maxWidth: .infinity).padding()

					ServerControls()
				}

				if let identity = model.identity {
					Section("Finish creating @\(identity.username)") {
						Text(
							"Your account key has been saved on this device. Retry to finish connecting, or import an existing account."
						)
						Button("Retry registration") { Task { await model.retryRegistration() } }
							.disabled(model.busy || model.serverURL.isEmpty)
						if model.pendingNameConflict {
							TextField("Different username", text: $username).textInputAutocapitalization(.never)
								.autocorrectionDisabled()
							Button("Use this username") { Task { await model.changePendingUsername(username) } }
								.disabled(model.busy || !Limits.validUsername(username))
						}
					}
					Section {
						AccountKeyControls()
					}
				} else {
					Section("Create an account") {
						TextField("Username", text: $username).textInputAutocapitalization(.never)
							.autocorrectionDisabled()
						Text("3–30 lowercase letters, digits, or underscores. Your username is permanent.")
							.font(.caption).foregroundStyle(.secondary)
						Button("Create account") {
							Task { await model.register(username: username) }
						}
						.disabled(model.busy || !Limits.validUsername(username) || model.serverURL.isEmpty)
					}
				}
				Section {
					Button("Import account key") { importing = true }
					Text("For help recovering your account, email [poed@me.com](mailto:poed@me.com).")
						.font(.caption).foregroundStyle(.secondary)
				}
				if model.busy {
					ProgressView("Connecting…")
				}
			}
			.navigationTitle("Social").sheet(isPresented: $importing) { ImportKeyView() }
		}
	}
}
