import Foundation
import OSLog
import Common

@globalActor
private actor ErrorLogActor {
	static let shared = ErrorLogActor()
}

@MainActor
final class ErrorLog {
	private nonisolated static let maxBytes = 128 * 1_024
	private let file: URL
	private var lastWrite: Task<Void, Never>?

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
		// Wait for the previous write so entries stay in the order they were recorded.
		lastWrite = Task { @ErrorLogActor [file, previous = lastWrite] in
			await previous?.value
			Self.append(entry, to: file)
		}
	}

	func contents() async throws -> String {
		await lastWrite?.value
		return String(decoding: try await Self.read(from: file), as: UTF8.self)
	}

	@ErrorLogActor
	private static func append(_ entry: Data, to file: URL) {
		do {
			try FileManager.default.createDirectory(
				at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
			var data = try read(from: file)
			data.append(entry)
			let excess = data.count - maxBytes
			if excess > 0, let endOfLine = data[excess...].firstIndex(of: 0x0A) {
				data.removeSubrange(...endOfLine)
			}
			try data.write(to: file, options: [.atomic, .completeFileProtectionUnlessOpen])
		} catch {
			Logger(subsystem: "Social", category: "ErrorLog")
				.error("Could not write the error log: \(error.localizedDescription)")
		}
	}

	@ErrorLogActor
	private static func read(from file: URL) throws -> Data {
		do {
			return try Data(contentsOf: file)
		} catch let error as CocoaError where error.code == .fileReadNoSuchFile {
			return Data()
		}
	}
}
