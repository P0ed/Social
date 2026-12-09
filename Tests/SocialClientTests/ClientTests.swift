import Testing
import Foundation
import CryptoKit
import ImageIO
import CoreGraphics
import UniformTypeIdentifiers
import Common
@testable import SocialClientCore

@Suite(.serialized) struct ClientTests {
	@Test func accountExportRoundTripAndValidation() throws {
		let identity = try IdentityVault.generate(
			username: "alice", accountID: UUID())
		let decoded = try AccountExport.parse(identity.text())
		#expect(decoded == identity)
		#expect(try IdentityVault.publicKey(decoded) == IdentityVault.publicKey(identity))
		#expect(throws: FormatError.self) { try AccountExport.parse("social-account-v2:bad") }
		#expect(throws: FormatError.self) { try AccountExport.parse("secret") }
		#expect(throws: FormatError.self) { try Wire.origin("https://user:password@social.test") }
		#expect(try Wire.origin("http://social.test") == "http://social.test")
		#expect(throws: FormatError.self) { try Wire.origin("https://social.test/path") }
		#expect(!Limits.validUsername("Alice"))
		#expect(!Limits.validUsername("ab"))
		#expect(Limits.validUsername("alice_123"))
	}

	@Test func serverSettingsAreIndependentOfExportedKeys() throws {
		let suite = "social-settings-test-\(UUID())"
		let defaults = try #require(UserDefaults(suiteName: suite))
		defer { defaults.removePersistentDomain(forName: suite) }
		let identity = try IdentityVault.generate(username: "alice", accountID: UUID())
		let exported = try identity.text()
		let json = try #require(JSONSerialization.jsonObject(with: Wire.encoder().encode(identity)) as? [String: Any])
		#expect(json["server"] == nil)
		#expect(ServerSettings.load(defaults: defaults) == "https://mbp.tail7e3f4e.ts.net")
		for address in [
			"http://100.120.253.83:8080", "HTTP://SOCIAL.test:8080/", "http://192.168.1.10:8080", "http://social.local:8080",
		] {
			let saved = try ServerSettings.save(address, defaults: defaults)
			#expect(ServerSettings.load(defaults: defaults) == saved)
			#expect(try identity.text() == exported)
			#expect(try AccountExport.parse(exported) == identity)
			#expect(try APIClient(server: saved, identity: identity).server == saved)
		}
		for invalid in [
			"ftp://social.test", "file:///tmp/server", "http://user:password@social.test", "http://social.test/path",
		] {
			#expect(throws: FormatError.self) { try ServerSettings.save(invalid, defaults: defaults) }
			#expect(throws: FormatError.self) { try APIClient(server: invalid, identity: identity) }
		}
		#expect(ServerSettings.load(defaults: defaults) == "http://social.local:8080")
		ServerSettings.remove(defaults: defaults)
		#expect(ServerSettings.load(defaults: defaults) == "https://mbp.tail7e3f4e.ts.net")
	}

	@Test func connectionRefusedExplainsTheMissingServerPort() async throws {
		let configuration = URLSessionConfiguration.ephemeral
		configuration.protocolClasses = [ConnectionRefusedProtocol.self]
		let network = URLSession(configuration: configuration)
		defer { network.invalidateAndCancel() }
		for address in ["http://100.120.253.83", "http://100.120.253.83:8080"] {
			let identity = try IdentityVault.generate(username: "alice")
			do {
				_ = try await APIClient(server: address, identity: identity, network: network)
					.authenticate(operation: .register)
				Issue.record("Expected connection refusal")
			} catch let error as APIError {
				#expect(error.code == "connection_failed")
				#expect(error.message.contains(address))
				if URLComponents(string: address)?.port == nil {
					#expect(error.message.contains("port 80."))
					#expect(error.message.contains("http://100.120.253.83:8080"))
				} else {
					#expect(!error.message.contains("port 80."))
				}
			}
		}
	}

	@Test func feedPrunesPersistsAndSeparatesAccounts() async throws {
		let dir = FileManager.default.temporaryDirectory.appendingPathComponent("social-cache-\(UUID())")
		defer { try? FileManager.default.removeItem(at: dir) }
		let cache = try FeedCache(directory: dir), author = Member(id: UUID(), username: "alice")
		let posts = (0..<150)
			.map {
				Post(
					id: UUID(), author: author, createdAt: Date().addingTimeInterval(Double(-$0)), caption: "\($0)",
					width: 10, height: 20)
			}
		let namespace = FeedCache.namespace(server: "https://one.test", account: author.id)
		let otherAccount = FeedCache.namespace(server: "https://one.test", account: UUID())
		let otherServer = FeedCache.namespace(server: "https://two.test", account: author.id)
		try await cache.save(posts, namespace: namespace)
		#expect(try await cache.load(namespace: namespace).posts.count == 128)
		#expect(try await cache.load(namespace: otherAccount).posts.isEmpty)
		#expect(try await cache.load(namespace: otherServer).posts.isEmpty)
		try await cache.save([posts[1], posts[1], posts[0]], namespace: otherAccount)
		#expect(try await cache.load(namespace: otherAccount).posts.count == 2)
		let reopened = try FeedCache(directory: dir)
		#expect(try await reopened.load(namespace: namespace).posts.map(\.id) == Array(posts.prefix(128)).map(\.id))
		try await cache.save([posts[0]], namespace: namespace)
		#expect(try await cache.load(namespace: namespace).posts.count == 1)
	}

	@Test func imageCacheEvictsLeastRecentlyUsedAcrossNamespaces() async throws {
		let dir = FileManager.default.temporaryDirectory.appendingPathComponent("social-images-\(UUID())")
		defer { try? FileManager.default.removeItem(at: dir) }
		let cache = try ImageCache(directory: dir, limit: 20)
		try await cache.save(Data(repeating: 1, count: 10), namespace: "alice", path: "/one")
		try await Task.sleep(for: .milliseconds(20))
		try await cache.save(Data(repeating: 2, count: 10), namespace: "bobby", path: "/two")
		try await Task.sleep(for: .milliseconds(20))
		#expect(try await cache.read(namespace: "alice", path: "/one")?.first == 1)
		#expect(try await cache.read(namespace: "bobby", path: "/one") == nil)
		try await cache.save(Data(repeating: 3, count: 10), namespace: "alice", path: "/three")
		#expect(try await cache.read(namespace: "bobby", path: "/two") == nil)
		#expect(try await cache.read(namespace: "alice", path: "/one") != nil)
		let reopened = try ImageCache(directory: dir, limit: 20)
		#expect(try await reopened.read(namespace: "alice", path: "/three")?.count == 10)
	}

	@Test func removingCachesClearsAllAccountsAndPersists() async throws {
		let dir = FileManager.default.temporaryDirectory.appendingPathComponent("social-clear-\(UUID())")
		defer { try? FileManager.default.removeItem(at: dir) }
		let feedDirectory = dir.appendingPathComponent("feed"), imageDirectory = dir.appendingPathComponent("images")
		let feed = try FeedCache(directory: feedDirectory), images = try ImageCache(directory: imageDirectory)
		let author = Member(id: UUID(), username: "alice")
		let post = Post(id: UUID(), author: author, createdAt: Date(), caption: nil, width: 10, height: 20)
		let namespaces = [
			FeedCache.namespace(server: "https://one.test", account: author.id),
			FeedCache.namespace(server: "https://one.test", account: UUID()),
			FeedCache.namespace(server: "https://two.test", account: author.id),
		]
		for namespace in namespaces {
			try await feed.save([post], namespace: namespace)
			try await images.save(Data([1, 2, 3]), namespace: namespace, path: "/image")
		}
		for _ in 0..<2 {
			try await feed.removeAll()
			try await images.removeAll()
		}
		let reopenedFeed = try FeedCache(directory: feedDirectory)
		let reopenedImages = try ImageCache(directory: imageDirectory)
		for namespace in namespaces {
			#expect(try await reopenedFeed.load(namespace: namespace).posts.isEmpty)
			#expect(try await reopenedFeed.load(namespace: namespace).loadedAt == nil)
			#expect(try await reopenedImages.read(namespace: namespace, path: "/image") == nil)
		}
		#expect(try FileManager.default.contentsOfDirectory(atPath: imageDirectory.path).isEmpty)
		// A subsequent sign-in can use the same caches.
		try await feed.save([post], namespace: namespaces[0])
		try await images.save(Data([4]), namespace: namespaces[0], path: "/image")
		#expect(try await feed.load(namespace: namespaces[0]).posts.count == 1)
		#expect(try await images.read(namespace: namespaces[0], path: "/image") == Data([4]))
	}

	@Test func invalidatingClientBlocksAuthenticationAndCachedSessionRequestsOffline() async throws {
		let configuration = URLSessionConfiguration.ephemeral
		configuration.protocolClasses = [ConnectionRefusedProtocol.self]
		let network = URLSession(configuration: configuration)
		let identity = try IdentityVault.generate(username: "alice", accountID: UUID())
		let session = Session(
			token: "saved-token", expiresAt: Date().addingTimeInterval(3_600),
			member: Member(id: identity.accountID!, username: identity.username))
		let client = try APIClient(
			server: "https://social.test", identity: identity, session: session, network: network)
		await client.invalidate()
		await client.invalidate()
		await #expect(throws: CancellationError.self) { try await client.authenticate() }
		await #expect(throws: CancellationError.self) {
			let _: Member = try await client.request("/v1/me")
		}
		await #expect(throws: CancellationError.self) { try await client.jpeg("/v1/posts/\(UUID())/image") }
	}

	@Test(.timeLimit(.minutes(1))) func invalidatingClientCancelsAnInFlightRequest() async throws {
		let configuration = URLSessionConfiguration.ephemeral
		configuration.protocolClasses = [PendingRequestProtocol.self]
		let network = URLSession(configuration: configuration)
		let identity = try IdentityVault.generate(username: "alice", accountID: UUID())
		let session = Session(
			token: "saved-token", expiresAt: Date().addingTimeInterval(3_600),
			member: Member(id: identity.accountID!, username: identity.username))
		let client = try APIClient(
			server: "https://social.test", identity: identity, session: session, network: network)
		let pending = Task {
			let _: Member = try await client.request("/v1/me")
		}
		for await _ in PendingRequestProtocol.started.stream { break }
		await client.invalidate()
		do {
			try await pending.value
			Issue.record("Expected the in-flight request to be cancelled")
		} catch let error as URLError {
			#expect(error.code == .cancelled)
		}
		await #expect(throws: CancellationError.self) { try await client.authenticate() }
	}

	@Test func clientNormalizesOrientationAndDoesNotUpscale() throws {
		let c = CGContext(
			data: nil, width: 20, height: 40, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
			bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
		let data = NSMutableData(),
			destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)!
		CGImageDestinationAddImage(destination, c.makeImage()!, [kCGImagePropertyOrientation: 6] as CFDictionary)
		#expect(CGImageDestinationFinalize(destination))
		let result = try MediaPreparation.jpeg(from: data as Data)
		let image = MediaPreparation.downsample(result, edge: 512)!
		#expect(image.width == 40 && image.height == 20)
		#expect(throws: APIError.self) { try MediaPreparation.jpeg(from: Data([1, 2, 3])) }
	}
}

private final class ConnectionRefusedProtocol: URLProtocol, @unchecked Sendable {
	override class func canInit(with request: URLRequest) -> Bool { true }

	override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

	override func startLoading() {
		client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
	}

	override func stopLoading() {}
}

private final class PendingRequestProtocol: URLProtocol, @unchecked Sendable {
	static let started = AsyncStream<Void>.makeStream()

	override class func canInit(with request: URLRequest) -> Bool { true }

	override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

	override func startLoading() {
		Self.started.continuation.yield(())
	}

	override func stopLoading() {}
}
