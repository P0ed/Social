import SwiftUI

struct LogsView: View {
	let log: ErrorLog
	@State private var result: Result<String, Error>?

	var body: some View {
		ScrollView {
			switch result {
			case .success(let contents) where contents.isEmpty:
				ContentUnavailableView("No errors logged", systemImage: "doc.text")
			case .success(let contents):
				Text(contents)
					.font(.system(.footnote, design: .monospaced))
					.textSelection(.enabled)
					.frame(maxWidth: .infinity, alignment: .leading)
					.padding()
			case .failure:
				ContentUnavailableView("Logs unavailable", systemImage: "doc.text")
			case nil:
				ProgressView()
					.padding()
			}
		}
		.navigationTitle("Logs")
		.navigationBarTitleDisplayMode(.inline)
		.task { await load() }
		.refreshable { await load() }
	}

	private func load() async {
		do {
			let contents = try await log.contents().split(separator: "\n").reversed().joined(separator: "\n\n")
			result = .success(contents)
		} catch {
			result = .failure(error)
		}
	}
}
