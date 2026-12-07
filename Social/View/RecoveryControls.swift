import SwiftUI
import UIKit
import SocialShared
import SocialClientCore

struct RecoveryControls: View {
	@Environment(AppModel.self) private var model
	@State private var replacement: AccountExport?
	@State private var server = ""
	@State private var username = ""

	var body: some View {
		Text("Administrator recovery").font(.headline)
		Text(
			"Generate a replacement key, send its public key to the server administrator, then activate it after they reset your account."
		)
		.font(.caption).foregroundStyle(.secondary)
		if model.identity == nil {
			TextField("http://your-server:8080", text: $server).textInputAutocapitalization(.never)
				.autocorrectionDisabled().keyboardType(.URL)
			TextField("Existing username", text: $username).textInputAutocapitalization(.never).autocorrectionDisabled()
		}
		Button("Generate replacement key") {
			do {
				let next = try IdentityVault.generate(
					server: model.identity?.server ?? server, username: model.identity?.username ?? username,
					accountID: model.identity?.accountID)
				try IdentityVault.save(next, name: "recovery")
				replacement = next
			} catch {
				model.error = error.localizedDescription
			}
		}
		.disabled(replacement != nil)
		if let replacement {
			Text("Replacement for @\(replacement.username) on \(replacement.server)").font(.caption)
				.foregroundStyle(.secondary)
			if let publicKey = try? IdentityVault.publicKey(replacement).base64EncodedString() {
				Text(publicKey).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
				Button("Copy replacement public key") {
					UIPasteboard.general.setItems(
						[[UIPasteboard.typeAutomatic: publicKey]],
						options: [.localOnly: false, .expirationDate: Date().addingTimeInterval(120)])
				}
			}
			Button("Activate replacement key") {
				Task {
					if let text = try? replacement.text() {
						await model.importKey(text)
					}
				}
			}
			.disabled(model.busy)
		}
		Color.clear.frame(height: 0)
			.task {
				if let saved = try? IdentityVault.load("recovery"), saved.privateKey != model.identity?.privateKey,
					model.identity == nil
						|| (saved.server == model.identity?.server && saved.username == model.identity?.username)
				{
					replacement = saved
				}
			}
	}
}
