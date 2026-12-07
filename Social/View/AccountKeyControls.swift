import SwiftUI
import UIKit
import SocialShared
import SocialClientCore

struct AccountKeyControls: View {
	@Environment(AppModel.self) private var model
	@State private var copied = false

	var body: some View {
		Button(copied ? "Account key copied" : "Copy account key", systemImage: "doc.on.doc") {
			do {
				guard let identity = model.identity else { return }
				let value = try identity.text()
				UIPasteboard.general.setItems(
					[[UIPasteboard.typeAutomatic: value]],
					options: [.localOnly: false, .expirationDate: Date().addingTimeInterval(120)])
				copied = true
				_ = Task {
					try await Task.sleep(for: .seconds(2))
					copied = false
				}
			} catch {
				model.error = error.localizedDescription
			}
		}
		Text(
			"This key gives access to your account. Set the server URL on your other device, then paste this key to sign in. The clipboard copy expires in two minutes."
		)
		.font(.caption).foregroundStyle(.secondary)
	}
}
