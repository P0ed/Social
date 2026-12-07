import Foundation
import Dispatch
import Darwin
import SocialServerCore

@main struct SocialServerCommand {
	static func main() async {
		umask(0o077)
		do {
			try await run()
		} catch let e as ServerFailure {
			FileHandle.standardError.write(Data("\(e.error.message)\n".utf8))
			exit(1)
		} catch {
			FileHandle.standardError.write(Data("Operation failed: \(error.localizedDescription)\n".utf8))
			exit(1)
		}
	}

	static func run() async throws {
		var args = Array(CommandLine.arguments.dropFirst())
		if args == ["--help"] || args == ["serve", "--help"] {
			print(
				"""
				social-server [serve] [--data PATH] [--host \(ServerDefaults.host)] [--port \(ServerDefaults.port)] [--upload-mib 64]
				social-server reset-key --data PATH --username NAME --public-key BASE64
				social-server remove-user --username NAME [--data PATH]
				social-server backup --data PATH --to NEW_DIRECTORY
				With no arguments, starts the server using these defaults.
				The default data directory is ~/Library/Application Support/SocialServer.
				Maintenance commands require the server to be stopped. The app defaults to \(ServerDefaults.url).
				For loopback testing, set --host 127.0.0.1 and use http://127.0.0.1:8080 in the client.
				--host and --port control the listening socket. Clients can use any reachable server URL.
				""")
			return
		}
		if args.isEmpty || args[0].hasPrefix("--") {
			args.insert("serve", at: 0)
		}
		let command = args[0]
		guard ["serve", "reset-key", "remove-user", "backup"].contains(command), (args.count - 1).isMultiple(of: 2)
		else {
			throw ServerFailure(400, "arguments", "Invalid command. Run --help.")
		}
		let allowed: Set<String>
		switch command {
		case "serve": allowed = ["--data", "--host", "--port", "--upload-mib"]
		case "backup": allowed = ["--data", "--to"]
		case "remove-user": allowed = ["--data", "--username"]
		default: allowed = ["--data", "--username", "--public-key"]
		}
		var options: [String: String] = [:]
		for index in stride(from: 1, to: args.count, by: 2) {
			guard allowed.contains(args[index]), options[args[index]] == nil else {
				throw ServerFailure(400, "arguments", "Unknown or duplicate option.")
			}
			options[args[index]] = args[index + 1]
		}
		func required(_ key: String) throws -> String {
			guard let value = options[key], !value.isEmpty else {
				throw ServerFailure(400, "arguments", "Missing \(key).")
			}
			return value
		}
		let directory: URL
		if ["serve", "remove-user"].contains(command), options["--data"] == nil {
			directory =
				FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
				.appendingPathComponent("SocialServer", isDirectory: true).standardizedFileURL
		} else {
			directory = URL(fileURLWithPath: try required("--data"), isDirectory: true).standardizedFileURL
		}
		if command != "serve",
			!FileManager.default.fileExists(atPath: directory.appendingPathComponent("Social.store").path)
		{
			throw ServerFailure(404, "store_missing", "No Social store exists in this data directory.")
		}
		let lock = try DataDirectoryLock(directory: directory)
		defer { withExtendedLifetime(lock) {} }
		if command == "backup" {
			try Backup.create(from: directory, to: URL(fileURLWithPath: try required("--to"), isDirectory: true))
			print("Backup complete.")
			return
		}
		if command == "remove-user" {
			let name = try required("--username")
			guard Limits.validUsername(name) else {
				throw ServerFailure(
					400, "arguments", "Use 3–30 lowercase letters, digits, or underscores for --username.")
			}
			let database = try SocialDatabase(directory: directory)
			let images = try ImageStore(directory: directory, database: database)
			try await database.removeUser(username: name)
			try await images.cleanup()
			print("Removed @\(name) and their posts, images, uploads, likes, and follows.")
			return
		}
		if command == "reset-key" {
			let name = try required("--username")
			guard let key = Data(base64Encoded: try required("--public-key")), key.count == 32 else {
				throw ServerFailure(400, "arguments", "Expected a base64-encoded 32-byte public key.")
			}
			let database = try SocialDatabase(directory: directory)
			try await database.resetKey(username: name, publicKey: key)
			print("Account key replaced. Existing posts and follows are preserved.")
			return
		}
		let host = options["--host"] ?? ServerDefaults.host
		guard !host.isEmpty else { throw ServerFailure(400, "arguments", "--host must be a listening address.") }
		guard let port = Int(options["--port"] ?? String(ServerDefaults.port)), (1...65535).contains(port),
			let mib = Int(options["--upload-mib"] ?? "64"), (1...64).contains(mib)
		else { throw ServerFailure(400, "arguments", "Port must be 1–65535 and upload limit 1–64 MiB.") }
		let database = try SocialDatabase(directory: directory)
		let images = try ImageStore(directory: directory, database: database, byteLimit: mib * 1_024 * 1_024)
		try await images.cleanup()
		let auth = Authentication(database: database)
		let server = try await HTTPServer.start(
			router: Router(database: database, auth: auth, images: images), host: host, port: port,
			uploadLimit: mib * 1_024 * 1_024
		)
		let cleanup = Task {
			while !Task.isCancelled {
				do {
					try await Task.sleep(for: .seconds(300))
					try await images.cleanup()
				} catch {
					if Task.isCancelled {
						return
					}
					FileHandle.standardError.write(Data("Image cleanup failed; will retry.\n".utf8))
				}
			}
		}
		let address = host.contains(":") ? "[\(host)]" : host
		print("Data directory: \(directory.path)")
		print("Social listening on http://\(address):\(port)")
		await waitForSignal()
		cleanup.cancel()
		try await server.stop()
		print("Social stopped.")
	}

	static func waitForSignal() async {
		signal(SIGINT, SIG_IGN)
		signal(SIGTERM, SIG_IGN)
		await withCheckedContinuation { continuation in
			let gate = SignalGate()
			let sources = [SIGINT, SIGTERM].map { DispatchSource.makeSignalSource(signal: $0, queue: .main) }
			for source in sources {
				source.setEventHandler {
					if gate.claim() {
						sources.forEach { $0.cancel() }
						continuation.resume()
					}
				}
				source.resume()
			}
		}
	}
}
import SocialShared

private final class SignalGate: @unchecked Sendable {
	private let lock = NSLock()
	private var claimed = false

	func claim() -> Bool {
		lock.lock()
		defer { lock.unlock() }
		if claimed {
			return false
		}
		claimed = true
		return true
	}
}
