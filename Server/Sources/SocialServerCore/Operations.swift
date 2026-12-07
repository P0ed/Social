import Foundation
import Darwin
import SocialShared

public final class DataDirectoryLock {
	private let descriptor: Int32

	public init(directory: URL) throws {
		try FileManager.default.createDirectory(
			at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
		let fd = open(directory.appendingPathComponent(".lock").path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
		guard fd >= 0 else { throw ServerFailure(500, "lock_failed", "Cannot open the data-directory lock.") }
		guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
			close(fd)
			throw ServerFailure(
				409, "directory_locked", "The data directory is in use. Stop the server before maintenance.")
		}
		descriptor = fd
	}

	deinit {
		flock(descriptor, LOCK_UN)
		close(descriptor)
	}
}

public enum Backup {
	/// Call while holding the exclusive directory lock, before opening a ModelContainer.
	public static func create(from source: URL, to destination: URL) throws {
		let source = source.standardizedFileURL.resolvingSymlinksInPath()
		let destination = destination.standardizedFileURL.resolvingSymlinksInPath()
		guard FileManager.default.fileExists(atPath: source.appendingPathComponent("Social.store").path) else {
			throw ServerFailure(404, "store_missing", "No Social store exists in this data directory.")
		}
		guard !destination.path.hasPrefix(source.path + "/"), destination != source,
			!FileManager.default.fileExists(atPath: destination.path)
		else {
			throw ServerFailure(400, "invalid_destination", "Choose a new backup directory outside the data directory.")
		}
		let temporary = destination.deletingLastPathComponent().appendingPathComponent(".social-backup-\(UUID())")
		do {
			try FileManager.default.createDirectory(
				at: temporary, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
			for file in try FileManager.default.contentsOfDirectory(at: source, includingPropertiesForKeys: nil)
			where file.lastPathComponent != ".lock" {
				try FileManager.default.copyItem(at: file, to: temporary.appendingPathComponent(file.lastPathComponent))
			}
			try Data(
				"Social backup v1\nIncludes SwiftData store, WAL/SHM, and images. Restore the entire directory while stopped.\n"
					.utf8
			)
			.write(to: temporary.appendingPathComponent("BACKUP.txt"))
			try FileManager.default.moveItem(at: temporary, to: destination)
		} catch {
			try? FileManager.default.removeItem(at: temporary)
			throw error
		}
	}
}
