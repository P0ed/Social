import Testing
import Foundation
import CryptoKit
import ImageIO
import CoreGraphics
import UniformTypeIdentifiers
import Common
import SocialClientCore
@testable import SocialServerCore

private struct Fixture {
	let directory: URL
	let database: SocialDatabase
	let auth: Authentication
	let images: ImageStore
	let router: Router

	init() throws {
		directory = FileManager.default.temporaryDirectory.appendingPathComponent("social-test-\(UUID())")
		database = try SocialDatabase(directory: directory)
		auth = Authentication(database: database)
		images = try ImageStore(directory: directory, database: database)
		router = Router(database: database, auth: auth, images: images)
	}

	func cleanup() {
		try? FileManager.default.removeItem(at: directory)
	}

	func account(_ username: String, key: Curve25519.Signing.PrivateKey = .init()) async throws -> (
		Member, Curve25519.Signing.PrivateKey
	) {
		let c = try await auth.challenge(
			ChallengeRequest(operation: .register, username: username, publicKey: key.publicKey.rawRepresentation))
		let session = try await auth.prove(
			AuthProof(challengeID: c.id, signature: key.signature(for: c.signingBytes())), operation: .register)
		return (session.member, key)
	}

	func post(owner: UUID, id: UUID = UUID(), caption: String? = nil, now: Date = Date()) async throws -> (
		Post, CreatePost
	) {
		let upload = try await images.upload(jpeg(), owner: owner, now: now)
		let request = CreatePost(id: id, uploadID: upload.id, caption: caption)
		return (try await database.createPost(request, viewer: owner, now: now), request)
	}
}

private func jpeg(width: Int = 24, height: Int = 40, orientation: Int = 1) throws -> Data {
	let c = CGContext(
		data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
		space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
	c.setFillColor(CGColor(red: 0.3, green: 0.5, blue: 0.7, alpha: 1))
	c.fill(CGRect(x: 0, y: 0, width: width, height: height))
	let data = NSMutableData(), image = c.makeImage()!
	let out = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)!
	CGImageDestinationAddImage(
		out, image,
		[
			kCGImagePropertyOrientation: orientation,
			kCGImagePropertyExifDictionary: [kCGImagePropertyExifUserComment: "private metadata"],
		] as CFDictionary)
	#expect(CGImageDestinationFinalize(out))
	return data as Data
}

private func failure(_ code: String, _ operation: () async throws -> Void) async {
	do {
		try await operation()
		Issue.record("Expected failure: \(code)")
	} catch let error as ServerFailure {
		#expect(error.error.code == code)
	} catch {
		Issue.record("Unexpected error: \(error)")
	}
}

@Suite(.serialized) struct ServerTests {
	@Test func challengesBindAllFieldsAndAreSingleUse() async throws {
		let f = try Fixture()
		defer { f.cleanup() }
		let key = Curve25519.Signing.PrivateKey(), now = Date()
		for field in ["id", "username", "publicKey", "operation", "nonce", "expiry"] {
			let c = try await f.auth.challenge(
				ChallengeRequest(operation: .register, username: "alice", publicKey: key.publicKey.rawRepresentation),
				now: now)
			let tampered = Challenge(
				id: field == "id" ? UUID() : c.id, nonce: field == "nonce" ? Data(repeating: 0, count: 32) : c.nonce,
				operation: field == "operation" ? .login : c.operation,
				username: field == "username" ? "bob" : c.username,
				publicKey: field == "publicKey"
					? Curve25519.Signing.PrivateKey().publicKey.rawRepresentation : c.publicKey,
				expiresAt: field == "expiry" ? c.expiresAt.addingTimeInterval(1) : c.expiresAt)
			let proof = AuthProof(challengeID: c.id, signature: try key.signature(for: tampered.signingBytes()))
			await failure("invalid_proof") { _ = try await f.auth.prove(proof, operation: .register, now: now) }
			let correct = AuthProof(challengeID: c.id, signature: try key.signature(for: c.signingBytes()))
			await failure("invalid_proof") { _ = try await f.auth.prove(correct, operation: .register, now: now) }
		}
		let c = try await f.auth.challenge(
			ChallengeRequest(operation: .register, username: "alice", publicKey: key.publicKey.rawRepresentation),
			now: now)
		let proof = AuthProof(challengeID: c.id, signature: try key.signature(for: c.signingBytes()))
		await failure("invalid_proof") {
			_ = try await f.auth.prove(proof, operation: .register, now: now.addingTimeInterval(61))
		}
		let (member, _) = try await f.account("alice", key: key)
		#expect(member.username == "alice")
	}

	@Test func sessionsExpireRestartAndRecoveryPreservesPosts() async throws {
		let f = try Fixture()
		defer { f.cleanup() }
		let (alice, key) = try await f.account("alice")
		let (post, _) = try await f.post(owner: alice.id)
		let c = try await f.auth.challenge(
			ChallengeRequest(operation: .login, username: "alice", publicKey: key.publicKey.rawRepresentation))
		let s = try await f.auth.prove(
			AuthProof(challengeID: c.id, signature: key.signature(for: c.signingBytes())), operation: .login)
		#expect(try await f.auth.authenticate("Bearer " + s.token) == alice.id)
		await failure("unauthorized") { _ = try await f.auth.authenticate("Bearer " + s.token, now: s.expiresAt) }
		await f.auth.logout("Bearer " + s.token)
		await failure("unauthorized") { _ = try await f.auth.authenticate("Bearer " + s.token) }
		let restarted = Authentication(database: f.database)
		await failure("unauthorized") { _ = try await restarted.authenticate("Bearer " + s.token) }
		let replacement = Curve25519.Signing.PrivateKey()
		try await f.database.resetKey(username: "alice", publicKey: replacement.publicKey.rawRepresentation)
		await failure("invalid_identity") {
			_ = try await f.database.login(username: "alice", publicKey: key.publicKey.rawRepresentation)
		}
		#expect(
			try await f.database.login(username: "alice", publicKey: replacement.publicKey.rawRepresentation).id
				== alice.id)
		#expect(try await f.database.post(post.id, viewer: alice.id).id == post.id)
	}

	@Test func authorizationDuplicatesAndLostResponseRetries() async throws {
		let f = try Fixture()
		defer { f.cleanup() }
		let (a, _) = try await f.account("alice"), (b, _) = try await f.account("bobby")
		let (post, request) = try await f.post(owner: a.id, caption: "Hello")
		#expect(try await f.database.createPost(request, viewer: a.id).id == post.id)
		let changed = CreatePost(id: request.id, uploadID: request.uploadID, caption: "changed")
		await failure("id_conflict") { _ = try await f.database.createPost(changed, viewer: a.id) }
		await failure("id_conflict") { _ = try await f.database.createPost(request, viewer: b.id) }
		await failure("forbidden") { _ = try await f.database.deletePost(post.id, viewer: b.id) }
		let pending = try await f.images.upload(jpeg(), owner: a.id)
		await failure("invalid_upload") {
			_ = try await f.database.createPost(
				CreatePost(id: UUID(), uploadID: pending.id, caption: nil), viewer: b.id)
		}
		#expect(try await f.database.posts(viewer: b.id).items.isEmpty)
		for _ in 0..<2 {
			_ = try await f.database.follow(a.id, viewer: b.id, enabled: true)
			_ = try await f.database.like(post.id, viewer: b.id, enabled: true)
		}
		#expect(try await f.database.posts(viewer: b.id).items.count == 1)
		#expect(try await f.database.member(a.id, viewer: b.id).followers == 1)
		#expect(try await f.database.post(post.id, viewer: b.id).likeCount == 1)
		for _ in 0..<2 {
			_ = try await f.database.follow(a.id, viewer: b.id, enabled: false)
			_ = try await f.database.like(post.id, viewer: b.id, enabled: false)
		}
		#expect(try await f.database.member(a.id, viewer: b.id).followers == 0)
		#expect(try await f.database.post(post.id, viewer: b.id).likeCount == 0)
		let response = await f.router.respond(HTTPRequest(method: "GET", target: "/v1/posts/\(post.id)/image"))
		#expect(response.status == 401)
		_ = try await f.database.deletePost(post.id, viewer: a.id)
		#expect(try await f.database.deletePost(post.id, viewer: a.id) == nil)
	}

	@Test func removingUserDeletesTheirDataAndPreservesOtherMembers() async throws {
		let f = try Fixture()
		defer { f.cleanup() }
		let (alice, key) = try await f.account("alice")
		let (bobby, _) = try await f.account("bobby")
		let (charlie, _) = try await f.account("charlie")
		let (first, firstRequest) = try await f.post(owner: alice.id)
		let (second, secondRequest) = try await f.post(owner: alice.id)
		let (kept, keptRequest) = try await f.post(owner: bobby.id)
		let removedUpload = try await f.images.upload(jpeg(), owner: alice.id)
		let keptUpload = try await f.images.upload(jpeg(), owner: bobby.id)
		for (source, target) in [
			(alice.id, bobby.id), (bobby.id, alice.id), (alice.id, charlie.id),
			(charlie.id, alice.id), (bobby.id, charlie.id),
		] {
			_ = try await f.database.follow(target, viewer: source, enabled: true)
		}
		for (viewer, post) in [
			(alice.id, kept.id), (charlie.id, first.id), (bobby.id, second.id), (charlie.id, kept.id),
		] {
			_ = try await f.database.like(post, viewer: viewer, enabled: true)
		}
		await failure("not_found") { try await f.database.removeUser(username: "ali") }
		#expect(try await f.database.members(search: "", viewer: bobby.id).count == 3)
		try await f.database.removeUser(username: "alice")
		try await f.images.cleanup()
		let reopened = try SocialDatabase(directory: f.directory)
		#expect(try await reopened.members(search: "", viewer: bobby.id).map(\.username) == ["bobby", "charlie"])
		await failure("not_found") { _ = try await reopened.member(alice.id, viewer: bobby.id) }
		for post in [first, second] {
			await failure("not_found") { _ = try await reopened.post(post.id, viewer: bobby.id) }
		}
		await failure("invalid_identity") {
			_ = try await reopened.login(username: "alice", publicKey: key.publicKey.rawRepresentation)
		}
		let member = try await reopened.member(bobby.id, viewer: bobby.id)
		#expect(member.followers == 0 && member.following == 1 && member.postCount == 1)
		#expect(try await reopened.member(charlie.id, viewer: bobby.id).followers == 1)
		#expect(try await reopened.member(charlie.id, viewer: bobby.id).following == 0)
		#expect(try await reopened.post(kept.id, viewer: bobby.id).likeCount == 1)
		#expect(try await reopened.liveImageIDs() == Set([keptRequest.uploadID, keptUpload.id]))
		for image in [firstRequest.uploadID, secondRequest.uploadID, removedUpload.id] {
			for suffix in [".jpg", "-thumb.jpg"] {
				#expect(
					!FileManager.default.fileExists(
						atPath: f.directory.appendingPathComponent("images/\(image)\(suffix)").path))
			}
		}
		#expect(try await f.images.read(postID: kept.id, thumbnail: false).count > 0)
		#expect(try await f.images.read(postID: kept.id, thumbnail: true).count > 0)
		let replacement = try await reopened.register(
			username: "alice", publicKey: Curve25519.Signing.PrivateKey().publicKey.rawRepresentation)
		#expect(replacement.id != alice.id && replacement.postCount == 0)
		// Removing a member with no posts still removes their likes and follows.
		try await reopened.removeUser(username: "charlie")
		#expect(try await reopened.post(kept.id, viewer: bobby.id).likeCount == 0)
		#expect(try await reopened.member(bobby.id, viewer: bobby.id).following == 0)
	}

	@Test func stableChronologicalPagination() async throws {
		let f = try Fixture()
		defer { f.cleanup() }
		let (a, _) = try await f.account("alice"), time = Date()
		var expected: [UUID] = []
		for _ in 0..<5 {
			let (p, _) = try await f.post(owner: a.id, now: time)
			expected.append(p.id)
		}
		let (newest, _) = try await f.post(owner: a.id, now: time.addingTimeInterval(1))
		expected = [newest.id] + expected.sorted { $0.uuidString > $1.uuidString }
		var cursor: String?, seen: [UUID] = []
		repeat {
			let page = try await f.database.posts(viewer: a.id, cursor: cursor, limit: 2)
			seen += page.items.map(\.id)
			cursor = page.nextCursor
		} while cursor != nil
		#expect(seen == expected)
	}

	@Test func imageOrientationLimitsMetadataAndCleanup() async throws {
		let f = try Fixture()
		defer { f.cleanup() }
		let (a, _) = try await f.account("alice")
		let rotated = try await f.images.upload(jpeg(width: 20, height: 40, orientation: 6), owner: a.id)
		#expect(rotated.width == 40 && rotated.height == 20)
		let (p, _) = try await f.post(owner: a.id)
		let data = try await f.images.read(postID: p.id, thumbnail: false)
		let source = CGImageSourceCreateWithData(data as CFData, nil)!
		let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil)! as NSDictionary
		#expect((props[kCGImagePropertyExifDictionary] as? NSDictionary)?[kCGImagePropertyExifUserComment] == nil)
		let wide = try await f.images.upload(jpeg(width: 4_200, height: 10), owner: a.id)
		#expect(wide.width <= 4_096 && wide.height <= 10)
		let tall = try await f.images.upload(jpeg(width: 10, height: 16_500), owner: a.id)
		#expect(tall.height <= 16_384 && tall.width <= 10)
		await failure("invalid_image") { _ = try await f.images.upload(Data("not jpeg".utf8), owner: a.id) }
		let truncated = try jpeg().prefix(40)
		await failure("invalid_image") { _ = try await f.images.upload(Data(truncated), owner: a.id) }
		let tinyLimit = try ImageStore(directory: f.directory, database: f.database, byteLimit: 10)
		await failure("upload_too_large") { _ = try await tinyLimit.upload(jpeg(), owner: a.id) }
		let partial = f.directory.appendingPathComponent("images/\(UUID()).jpg.partial")
		try Data([0]).write(to: partial)
		try await f.images.cleanup(now: Date().addingTimeInterval(3_601))
		#expect(!FileManager.default.fileExists(atPath: partial.path))
		#expect(
			!FileManager.default.fileExists(atPath: f.directory.appendingPathComponent("images/\(rotated.id).jpg").path)
		)
		#expect(try await f.images.read(postID: p.id, thumbnail: true).count > 0)
	}

	@Test func diskPersistenceBackupAndExclusiveLock() async throws {
		let f = try Fixture()
		defer { f.cleanup() }
		let (a, _) = try await f.account("alice"), (p, _) = try await f.post(owner: a.id)
		let reopened = try SocialDatabase(directory: f.directory)
		#expect(try await reopened.post(p.id, viewer: a.id).author.id == a.id)
		let lock = try DataDirectoryLock(directory: f.directory)
		do {
			_ = try DataDirectoryLock(directory: f.directory)
			Issue.record("Expected exclusive lock")
		} catch let e as ServerFailure {
			#expect(e.error.code == "directory_locked")
		}
		let backup = f.directory.deletingLastPathComponent().appendingPathComponent("social-backup-\(UUID())")
		defer {
			try? FileManager.default.removeItem(at: backup)
			withExtendedLifetime(lock) {}
		}
		try Backup.create(from: f.directory, to: backup)
		let restored = try SocialDatabase(directory: backup)
		#expect(try await restored.post(p.id, viewer: a.id).id == p.id)
		let restoredImages = try ImageStore(directory: backup, database: restored)
		#expect(try await restoredImages.read(postID: p.id, thumbnail: false).count > 0)
	}

	@Test func tlsFailureCanRetryLocalRegistrationWithoutLosingTheKey() async throws {
		let f = try Fixture()
		defer { f.cleanup() }
		let port = Int.random(in: 40_000...59_999), origin = "http://127.0.0.1:\(port)"
		let auth = Authentication(database: f.database)
		let server = try await HTTPServer.start(
			router: Router(database: f.database, auth: auth, images: f.images), host: "127.0.0.1", port: port)
		do {
			let pending = try IdentityVault.generate(username: "alice")
			do {
				_ = try await APIClient(server: "https://127.0.0.1:\(port)", identity: pending)
					.authenticate(operation: .register)
				Issue.record("Expected HTTPS against the HTTP listener to fail")
			} catch let error as APIError {
				#expect(error.code == "tls_failed")
				#expect(error.message.contains("http://127.0.0.1:8080"))
				#expect(error.message.contains("server's HTTP address"))
			}
			#expect(try await f.database.members(search: "", viewer: UUID()).isEmpty)
			let session = try await APIClient(server: origin, identity: pending).authenticate(operation: .register)
			#expect(session.member.username == "alice")
			let expectedKey = try IdentityVault.publicKey(pending)
			#expect(try await f.database.login(username: "alice", publicKey: expectedKey).id == session.member.id)
			try await server.stop()
		} catch {
			try? await server.stop()
			throw error
		}
	}

	@Test func clientCanChangeServerURLWithoutChangingIdentity() async throws {
		let f = try Fixture()
		defer { f.cleanup() }
		let first = try await HTTPServer.start(router: f.router, host: "127.0.0.1", port: 0)
		let second = try await HTTPServer.start(router: f.router, host: "127.0.0.1", port: 0)
		do {
			let originalURL = "http://127.0.0.1:\(first.port!)"
			let changedURL = "http://127.0.0.1:\(second.port!)"
			let pending = try IdentityVault.generate(username: "alice")
			let original = try APIClient(server: originalURL, identity: pending)
			let session = try await original.authenticate(operation: .register)
			let identity = AccountExport(
				username: "alice", accountID: session.member.id, privateKey: pending.privateKey)
			let (post, _) = try await f.post(owner: session.member.id)
			let exported = try identity.text()
			await original.invalidate()
			let changed = try APIClient(server: changedURL, identity: identity)
			let renewed = try await changed.authenticate()
			#expect(renewed.member.id == session.member.id)
			#expect(renewed.token != session.token)
			#expect(changed.identity.privateKey == pending.privateKey)
			#expect(try changed.identity.text() == exported)
			let feed: Page<Post> = try await changed.request("/v1/feed")
			#expect(feed.items.first?.id == post.id)
			let challenge = try await f.auth.challenge(
				ChallengeRequest(operation: .login, username: "alice", publicKey: IdentityVault.publicKey(identity)))
			let json = try #require(
				JSONSerialization.jsonObject(with: Wire.encoder().encode(challenge)) as? [String: Any])
			#expect(json["server"] == nil)
			try await first.stop()
			try await second.stop()
		} catch {
			try? await first.stop()
			try? await second.stop()
			throw error
		}
	}

	@Test func clientReauthenticatesAcrossServerRestartAndValidatesImports() async throws {
		let f = try Fixture()
		defer { f.cleanup() }
		let port = Int.random(in: 40_000...59_999), origin = "http://127.0.0.1:\(port)"
		let auth = Authentication(database: f.database)
		let router = Router(database: f.database, auth: auth, images: f.images)
		let server = try await HTTPServer.start(router: router, host: "127.0.0.1", port: port)
		let pending = try IdentityVault.generate(username: "alice")
		let registration = try APIClient(server: origin, identity: pending)
		let session = try await registration.authenticate(operation: .register)
		let identity = AccountExport(
			username: "alice", accountID: session.member.id, privateKey: pending.privateKey)
		let client = try APIClient(server: origin, identity: identity, session: session)
		let upload: Upload = try await client.request(
			"/v1/uploads", method: "POST", body: jpeg(), contentType: "image/jpeg")
		let request = CreatePost(id: UUID(), uploadID: upload.id, caption: "Across a restart")
		let post: Post = try await client.request("/v1/posts", method: "POST", body: Wire.encoder().encode(request))
		try await server.stop()
		let freshAuth = Authentication(database: f.database)
		let restarted = try await HTTPServer.start(
			router: Router(database: f.database, auth: freshAuth, images: f.images), host: "127.0.0.1", port: port)
		do {
			let feed: Page<Post> = try await client.request("/v1/feed")
			#expect(feed.items.first?.id == post.id)
			let retry: Post = try await client.request(
				"/v1/posts", method: "POST", body: Wire.encoder().encode(request))
			#expect(retry.id == post.id)
			#expect(try await client.jpeg("/v1/posts/\(post.id)/image").count > 0)
			let imported = try AccountExport.parse(identity.text())
			let secondDevice = try APIClient(server: origin, identity: imported)
			#expect(try await secondDevice.authenticate().member.id == session.member.id)
			let wrongID = AccountExport(
				username: "alice", accountID: UUID(), privateKey: pending.privateKey)
			do {
				_ = try await APIClient(server: origin, identity: wrongID).authenticate()
				Issue.record("Expected account mismatch")
			} catch let e as APIError {
				#expect(e.code == "account_mismatch")
			}
			let stillWorks: Member = try await client.request("/v1/me")
			#expect(stillWorks.id == session.member.id)
			try await restarted.stop()
		} catch {
			try? await restarted.stop()
			throw error
		}
	}

	@Test func executableRestartBackupRestoreAndAdministratorRecovery() async throws {
		let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
			.deletingLastPathComponent()
		let candidates: [URL]
		if let executable = ProcessInfo.processInfo.environment["SOCIAL_SERVER_EXECUTABLE"] {
			candidates = [URL(fileURLWithPath: executable)]
		} else {
			candidates = [".build/debug/social-server", ".build/out/Products/Debug/social-server"]
				.map { root.appendingPathComponent($0) }
		}
		let binary = try #require(
			candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) },
			"Build social-server before running the process-level test.")
		let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("social-cli-\(UUID())")
		try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
		defer { try? FileManager.default.removeItem(at: temporary) }
		let directory = temporary.appendingPathComponent("data"), backup = temporary.appendingPathComponent("backup")
		let port = Int.random(in: 40_000...59_999), origin = "http://127.0.0.1:\(port)"
		func command(_ arguments: [String]) throws -> (Int32, String) {
			let process = Process(), output = Pipe()
			process.executableURL = binary
			process.arguments = arguments
			process.standardOutput = output
			process.standardError = output
			try process.run()
			process.waitUntilExit()
			return (
				process.terminationStatus,
				String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
			)
		}
		func serve(_ path: URL, explicitCommand: Bool = false) async throws -> Process {
			let process = Process()
			process.executableURL = binary
			process.arguments =
				(explicitCommand ? ["serve"] : []) + [
					"--data", path.path, "--host", "127.0.0.1", "--port", String(port),
				]
			process.standardOutput = FileHandle.nullDevice
			process.standardError = FileHandle.nullDevice
			try process.run()
			for _ in 0..<100 {
				var ping = URLRequest(url: URL(string: origin + "/v1/feed")!)
				ping.timeoutInterval = 0.2
				if let (_, r) = try? await URLSession.shared.data(for: ping), (r as? HTTPURLResponse)?.statusCode == 401
				{
					return process
				}
				if !process.isRunning {
					throw APIError("server_exited", "Server exited before accepting requests.")
				}
				try await Task.sleep(for: .milliseconds(50))
			}
			process.terminate()
			process.waitUntilExit()
			throw APIError("server_timeout", "Server did not start.")
		}
		let first = try await serve(directory)
		defer {
			if first.isRunning {
				first.terminate()
				first.waitUntilExit()
			}
		}
		let pending = try IdentityVault.generate(username: "alice")
		let client = try APIClient(server: origin, identity: pending)
		let registration = try await client.authenticate(operation: .register)
		let upload: Upload = try await client.request(
			"/v1/uploads", method: "POST", body: jpeg(), contentType: "image/jpeg")
		let post: Post = try await client.request(
			"/v1/posts", method: "POST",
			body: Wire.encoder().encode(CreatePost(id: UUID(), uploadID: upload.id, caption: "Persistent")))
		let locked = try command(["backup", "--data", directory.path, "--to", backup.path])
		#expect(locked.0 != 0 && locked.1.contains("in use"))
		let lockedRemoval = try command(["remove-user", "--data", directory.path, "--username", "alice"])
		#expect(lockedRemoval.0 != 0 && lockedRemoval.1.contains("in use"))
		first.terminate()
		first.waitUntilExit()
		#expect(first.terminationStatus == 0)
		let saved = try command(["backup", "--data", directory.path, "--to", backup.path])
		#expect(saved.0 == 0)
		let replacement = Curve25519.Signing.PrivateKey()
		let reset = try command([
			"reset-key", "--data", backup.path, "--username", "alice", "--public-key",
			replacement.publicKey.rawRepresentation.base64EncodedString(),
		])
		#expect(reset.0 == 0)
		let restored = try await serve(backup, explicitCommand: true)
		defer {
			if restored.isRunning {
				restored.terminate()
				restored.waitUntilExit()
			}
		}
		let recovered = AccountExport(
			username: "alice", accountID: registration.member.id,
			privateKey: replacement.rawRepresentation)
		let newClient = try APIClient(server: origin, identity: recovered)
		let feed: Page<Post> = try await newClient.request("/v1/feed")
		#expect(feed.items.first?.id == post.id)
		#expect(try await newClient.jpeg("/v1/posts/\(post.id)/thumbnail").count > 0)
		do {
			_ = try await client.authenticate()
			Issue.record("Expected old key to fail after reset")
		} catch let e as APIError {
			#expect(e.code == "invalid_identity")
		}
		restored.terminate()
		restored.waitUntilExit()
		#expect(restored.terminationStatus == 0)
		let missing = try command(["remove-user", "--data", backup.path, "--username", "nobody"])
		#expect(missing.0 != 0 && missing.1.contains("Member not found"))
		let invalid = try command(["remove-user", "--data", backup.path, "--username", "Alice"])
		#expect(invalid.0 != 0 && invalid.1.contains("--username"))
		let removed = try command(["remove-user", "--data", backup.path, "--username", "alice"])
		#expect(removed.0 == 0 && removed.1.contains("Removed alice"))
		let empty = try SocialDatabase(directory: backup)
		#expect(try await empty.members(search: "", viewer: UUID()).isEmpty)
		#expect(
			try FileManager.default.contentsOfDirectory(atPath: backup.appendingPathComponent("images").path).isEmpty)
	}

	@Test func configuredBindAddressServesHTTP() async throws {
		let f = try Fixture()
		defer { f.cleanup() }
		let server = try await HTTPServer.start(router: f.router, host: "::1", port: 0)
		do {
			let url = URL(string: "http://[::1]:\(server.port!)/v1/feed")!
			let (data, response) = try await URLSession.shared.data(from: url)
			#expect((response as? HTTPURLResponse)?.statusCode == 401)
			#expect(try Wire.decoder().decode(APIError.self, from: data).code == "unauthorized")
			try await server.stop()
		} catch {
			try? await server.stop()
			throw error
		}
	}

	@Test func realHTTPTransportLimitsAndJSONErrors() async throws {
		let f = try Fixture()
		defer { f.cleanup() }
		let server = try await HTTPServer.start(router: f.router, host: "127.0.0.1", port: 0, uploadLimit: 1_024)
		let url = URL(string: "http://127.0.0.1:\(server.port!)/v1/feed")!
		let (data, response) = try await URLSession.shared.data(from: url)
		#expect((response as? HTTPURLResponse)?.statusCode == 401)
		#expect(try Wire.decoder().decode(APIError.self, from: data).code == "unauthorized")
		var request = URLRequest(url: url.deletingLastPathComponent().appendingPathComponent("uploads"))
		request.httpMethod = "POST"
		request.httpBody = Data(repeating: 1, count: 1_025)
		let (_, oversized) = try await URLSession.shared.data(for: request)
		#expect((oversized as? HTTPURLResponse)?.statusCode == 413)
		try await server.stop()
	}
}
