import SwiftUI
import SocialShared
import SocialClientCore

struct WelcomeView: View {
	@Environment(AppModel.self) private var model
	@State private var server = ""
	@State private var username = ""
	@State private var importing = false

	var body: some View {
		NavigationStack {
			Form {
				Section {
					Image(systemName: "person.2.crop.square.stack.fill").font(.system(size: 48))
						.foregroundStyle(.indigo).frame(maxWidth: .infinity).padding()
					Text("A small place for your people.").font(.title2.bold())
					Text("Connect to your private server, follow friends, and share a photo.")
						.foregroundStyle(.secondary)
				}
				if let identity = model.identity {
					Section("Finish creating @\(identity.username)") {
						TextField("Server URL", text: $server).textInputAutocapitalization(.never)
							.autocorrectionDisabled().keyboardType(.URL)
							.accessibilityLabel("Server URL")
						Text(
							"Enter the full server address, including its port. Use http://127.0.0.1:8080 locally, or http://your-server:8080 on another device."
						)
						.font(.caption).foregroundStyle(.secondary)
						Text(
							"Your account key has been saved on this device. Retry to finish connecting, or import an existing account."
						)
						Button("Retry registration") { Task { await model.retryRegistration(server: server) } }
							.disabled(model.busy || server.isEmpty)
						if model.pendingNameConflict {
							TextField("Different username", text: $username).textInputAutocapitalization(.never)
								.autocorrectionDisabled()
							Button("Use this username") { Task { await model.changePendingUsername(username) } }
								.disabled(model.busy || !Limits.validUsername(username))
						}
					}
					Section { AccountKeyControls() }
				} else {
					Section("Create an account") {
						TextField("http://your-server:8080", text: $server).textInputAutocapitalization(.never)
							.autocorrectionDisabled().keyboardType(.URL)
						Text("For local testing on the server Mac or a simulator, use http://127.0.0.1:8080.")
							.font(.caption).foregroundStyle(.secondary)
						TextField("Username", text: $username).textInputAutocapitalization(.never)
							.autocorrectionDisabled()
						Text("3–30 lowercase letters, digits, or underscores. Your username is permanent.")
							.font(.caption).foregroundStyle(.secondary)
						Button("Create account") { Task { await model.register(server: server, username: username) } }
							.disabled(model.busy || !Limits.validUsername(username) || server.isEmpty)
					}
				}
				Section { Button("Import account key") { importing = true } }
				Section { RecoveryControls() }
				if model.busy {
					ProgressView("Connecting…")
				}
			}
			.navigationTitle("Social").sheet(isPresented: $importing) { ImportKeyView() }
			.onAppear {
				if let identity = model.identity {
					server = identity.server
				}
			}
			.onChange(of: model.identity?.server) { _, value in
				if let value {
					server = value
				}
			}
		}
	}
}
