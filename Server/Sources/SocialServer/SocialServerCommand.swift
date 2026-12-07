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
		let args = Array(CommandLine.arguments.dropFirst())
		if args.isEmpty || args == ["--help"] {
			print(
				"""
				social-server serve --data PATH --origin http://HOST:8080 [--host 127.0.0.1] [--port 8080] [--upload-mib 64]
				social-server reset-key --data PATH --username NAME --public-key BASE64
				social-server backup --data PATH --to NEW_DIRECTORY
				Maintenance commands require the server to be stopped. Use --origin http://127.0.0.1:8080 for local testing.
				For direct Tailscale access, set --host to the Mac's Tailscale IP and include :8080 in --origin and the client URL.
				--origin is the client-facing URL; --host and --port control the listening socket.
				""")
			return
		}
		let command = args[0]
		guard ["serve", "reset-key", "backup"].contains(command), (args.count - 1).isMultiple(of: 2) else {
			throw ServerFailure(400, "arguments", "Invalid command. Run --help.")
		}
		let allowed: Set<String> =
			command == "serve"
			? ["--data", "--origin", "--host", "--port", "--upload-mib"]
			: command == "backup" ? ["--data", "--to"] : ["--data", "--username", "--public-key"]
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
		let directory = URL(fileURLWithPath: try required("--data"), isDirectory: true).standardizedFileURL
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
		let origin = try SocialShared.Wire.origin(required("--origin"))
		let host = options["--host"] ?? "127.0.0.1"
		guard !host.isEmpty else { throw ServerFailure(400, "arguments", "--host must be a listening address.") }
		guard let port = Int(options["--port"] ?? "8080"), (1...65535).contains(port),
			let mib = Int(options["--upload-mib"] ?? "64"), (1...64).contains(mib)
		else { throw ServerFailure(400, "arguments", "Port must be 1–65535 and upload limit 1–64 MiB.") }
		let database = try SocialDatabase(directory: directory)
		let images = try ImageStore(directory: directory, database: database, byteLimit: mib * 1_024 * 1_024)
		try await images.cleanup()
		let auth = Authentication(server: origin, database: database)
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
		print("Social listening on http://\(address):\(port)")
		print("Client server URL: \(origin)")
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
