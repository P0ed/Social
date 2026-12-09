import Foundation
import OSLog
import Common

struct ErrorLog: Sendable {
	private static let maxBytes = 128 * 1_024
	private let queue = DispatchQueue(label: "Social.ErrorLog")
	private let file: URL

	init(directory: URL) {
		file = directory.appendingPathComponent("errors.log")
	}

	func record(_ error: any Error, during operation: String) {
		guard !(error is CancellationError), (error as? URLError)?.code != .cancelled else { return }
		if let error = error as? APIError {
			record("[\(error.code)] \(error.message)", during: operation)
		} else {
			let error = error as NSError
			record("[\(error.domain) \(error.code)] \(error.localizedDescription)", during: operation)
		}
	}

	func record(_ message: String, during operation: String) {
		guard !Task.isCancelled else { return }
		let detail = String(decoding: message.utf8.prefix(4_096), as: UTF8.self)
			.components(separatedBy: .newlines).joined(separator: " ")
		let entry = Data("\(Date.now.ISO8601Format()) \(operation): \(detail)\n".utf8)
		queue.async {
			do {
				try FileManager.default.createDirectory(
					at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
				var data = try read()
				data.append(entry)
				let excess = data.count - Self.maxBytes
				if excess > 0, let endOfLine = data[excess...].firstIndex(of: 0x0A) {
					data.removeSubrange(...endOfLine)
				}
				try data.write(to: file, options: [.atomic, .completeFileProtectionUnlessOpen])
			} catch {
				Logger(subsystem: "Social", category: "ErrorLog")
					.error("Could not write the error log: \(error.localizedDescription)")
			}
		}
	}

	func contents() async throws -> String {
		try await withCheckedThrowingContinuation { continuation in
			queue.async {
				continuation.resume(with: Result { String(decoding: try read(), as: UTF8.self) })
			}
		}
	}

	private func read() throws -> Data {
		do {
			return try Data(contentsOf: file)
		} catch let error as CocoaError where error.code == .fileReadNoSuchFile {
			return Data()
		}
	}
}
