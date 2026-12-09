import SwiftUI
import UIKit
import Common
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
				model.errorLog.record(error, during: "Copy account key")
			}
		}
		.font(.caption).foregroundStyle(.secondary)
	}
}
