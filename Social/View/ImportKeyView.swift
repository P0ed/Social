import SwiftUI
import UIKit
import SocialShared
import SocialClientCore

struct ImportKeyView: View {
	@Environment(AppModel.self) private var model
	@Environment(\.dismiss) private var dismiss
	@State private var text = ""

	var body: some View {
		NavigationStack {
			Form {
				if let error = model.error {
					Text(error).foregroundStyle(.red)
				}
				Section("Server") { ServerControls() }
				Section("Account key") {
					PasteButton(payloadType: String.self) { values in
						if let first = values.first {
							text = first
						}
					}
					TextEditor(text: $text).font(.system(.caption, design: .monospaced)).frame(minHeight: 140)
						.textInputAutocapitalization(.never).autocorrectionDisabled().privacySensitive()
					Text(
						"Your existing key stays active until the imported key signs in successfully. Both devices must be able to reach the server."
					)
					.font(.caption).foregroundStyle(.secondary)
				}
				Button(model.busy ? "Validating…" : "Import and sign in") {
					Task {
						let previous = model.identity
						await model.importKey(text)
						if model.identity != previous
							|| (try? AccountExport.parse(text))?.privateKey == model.identity?.privateKey
						{
							if model.error == nil {
								text = ""
								dismiss()
							}
						}
					}
				}
				.disabled(text.isEmpty || model.busy || model.serverURL.isEmpty)
			}
			.navigationTitle("Import account")
			.toolbar {
				Button("Cancel") {
					text = ""
					dismiss()
				}
				.disabled(model.busy)
			}
			.interactiveDismissDisabled(model.busy)
		}
	}
}
