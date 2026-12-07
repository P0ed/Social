import Testing
import Foundation
import CryptoKit
import ImageIO
import CoreGraphics
import UniformTypeIdentifiers
import SocialShared
@testable import SocialClientCore

@Suite(.serialized) struct ClientTests {
	@Test func accountExportRoundTripAndValidation() throws {
		let identity = try IdentityVault.generate(
			server: "https://SOCIAL.test:443/", username: "alice", accountID: UUID())
		#expect(identity.server == "https://social.test")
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

	@Test func httpServerAddressesWorkForRegistrationAndKeyImport() throws {
		for address in ["HTTP://SOCIAL.test:8080/", "http://192.168.1.10:8080", "http://social.local:8080"] {
			let identity = try IdentityVault.generate(server: address, username: "alice")
			#expect(identity.server.hasPrefix("http://"))
			#expect(try AccountExport.parse(identity.text()) == identity)
			let corrected = try identity.changingRegistrationServer(to: "http://other.test:8080")
			#expect(corrected.server == "http://other.test:8080")
			#expect(corrected.privateKey == identity.privateKey)
		}
		#expect(try Wire.origin("HTTP://SOCIAL.test:8080/") == "http://social.test:8080")
		for invalid in [
			"ftp://social.test", "file:///tmp/server", "http://user:password@social.test", "http://social.test/path",
		] {
			#expect(throws: FormatError.self) { try Wire.origin(invalid) }
		}
	}

	@Test func connectionRefusedExplainsTheMissingServerPort() async throws {
		let configuration = URLSessionConfiguration.ephemeral
		configuration.protocolClasses = [ConnectionRefusedProtocol.self]
		let network = URLSession(configuration: configuration)
		defer { network.invalidateAndCancel() }
		for address in ["http://100.120.253.83", "http://100.120.253.83:8080"] {
			let identity = try IdentityVault.generate(server: address, username: "alice")
			do {
				_ = try await APIClient(identity: identity, network: network).authenticate(operation: .register)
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
