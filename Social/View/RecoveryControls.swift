import SwiftUI

struct RecoveryControls: View {
	var body: some View {
		Text("Account recovery").font(.headline)
		Text("For help recovering your account, email [poed@me.com](mailto:poed@me.com).")
			.font(.caption).foregroundStyle(.secondary)
	}
}
