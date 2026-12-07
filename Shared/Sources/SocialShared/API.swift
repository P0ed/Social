import Foundation

public enum Limits {
	public static let accounts = 128
	public static let caption = 2_200
	public static let uploadBytes = 64 * 1_024 * 1_024
	public static let imageWidth = 4_096
	public static let imageHeight = 16_384
	public static let thumbnailEdge = 512
	public static let feedCacheCount = 128
	public static let imageCacheBytes = 512 * 1_024 * 1_024

	public static func validUsername(_ value: String) -> Bool {
		(3...30).contains(value.utf8.count) && value.utf8.allSatisfy {
			(97...122).contains($0) || (48...57).contains($0) || $0 == 95
		}
	}
}

public enum Wire {

	public static func encoder() -> JSONEncoder {
		let e = JSONEncoder()
		e.dateEncodingStrategy = .millisecondsSince1970
		e.outputFormatting = [.sortedKeys]
		return e
	}

	public static func decoder() -> JSONDecoder {
		let d = JSONDecoder()
		d.dateDecodingStrategy = .millisecondsSince1970
		return d
	}

	/// A canonical origin is also the challenge audience. No paths, queries, or credentials.
	public static func origin(_ input: String) throws -> String {
		guard var c = URLComponents(string: input.trimmingCharacters(in: .whitespacesAndNewlines)),
			  let host = c.host?.lowercased(), !host.isEmpty,
			  c.user == nil, c.password == nil, c.query == nil, c.fragment == nil,
			  c.path.isEmpty || c.path == "/",
			  ["http", "https"].contains(c.scheme?.lowercased() ?? "")
				else { throw FormatError.invalidServer }
		c.scheme = c.scheme?.lowercased()
		c.host = host
		c.path = ""
		if c.scheme == "https" && c.port == 443 {
			c.port = nil
		}
		guard let value = c.string else { throw FormatError.invalidServer }
		return value
	}
}

public enum FormatError: Error, LocalizedError {
	case invalidServer, invalidKey

	public var errorDescription: String? {
		switch self {
		case .invalidServer: "Enter an HTTP or HTTPS server address (for example http://your-server:8080)."
		case .invalidKey: "This account key is invalid or uses an unsupported format."
		}
	}
}

public struct APIError: Codable, Sendable, Error, LocalizedError, Equatable {
	public let code: String
	public let message: String

	public init(_ code: String, _ message: String) {
		self.code = code
		self.message = message
	}

	public var errorDescription: String? { message }
}

public enum AuthOperation: String, Codable, Sendable { case register, login }

public struct ChallengeRequest: Codable, Sendable {
	public var operation: AuthOperation
	public var username: String
	public var publicKey: Data

	public init(operation: AuthOperation, username: String, publicKey: Data) {
		self.operation = operation
		self.username = username
		self.publicKey = publicKey
	}
}

public struct Challenge: Codable, Sendable, Equatable {
	public let id: UUID
	public let nonce: Data
	public let operation: AuthOperation
	public let server: String
	public let username: String
	public let publicKey: Data
	public let expiresAt: Date

	public init(
		id: UUID, nonce: Data, operation: AuthOperation, server: String, username: String, publicKey: Data,
		expiresAt: Date
	) {
		self.id = id
		self.nonce = nonce
		self.operation = operation
		self.server = server
		self.username = username
		self.publicKey = publicKey
		self.expiresAt = expiresAt
	}

	/// Domain-separated, deterministic encoding. Sign these bytes, never a caller-provided payload.
	public func signingBytes() throws -> Data {
		Data("social-auth-v1\n".utf8) + (try Wire.encoder().encode(self))
	}
}

public struct AuthProof: Codable, Sendable {
	public let challengeID: UUID
	public let signature: Data

	public init(challengeID: UUID, signature: Data) {
		self.challengeID = challengeID
		self.signature = signature
	}
}

public struct Member: Codable, Sendable, Equatable, Identifiable {
	public var id: UUID
	public var username: String
	public var followers: Int
	public var following: Int
	public var postCount: Int
	public var isFollowing: Bool

	public init(
		id: UUID, username: String, followers: Int = 0, following: Int = 0, postCount: Int = 0,
		isFollowing: Bool = false
	) {
		self.id = id
		self.username = username
		self.followers = followers
		self.following = following
		self.postCount = postCount
		self.isFollowing = isFollowing
	}
}

public struct Session: Codable, Sendable {
	public let token: String
	public let expiresAt: Date
	public let member: Member

	public init(token: String, expiresAt: Date, member: Member) {
		self.token = token
		self.expiresAt = expiresAt
		self.member = member
	}
}

public struct Post: Codable, Sendable, Equatable, Identifiable {
	public var id: UUID
	public var author: Member
	public var createdAt: Date
	public var caption: String?
	public var width: Int
	public var height: Int
	public var likeCount: Int
	public var isLiked: Bool

	public init(
		id: UUID, author: Member, createdAt: Date, caption: String?, width: Int, height: Int, likeCount: Int = 0,
		isLiked: Bool = false
	) {
		self.id = id
		self.author = author
		self.createdAt = createdAt
		self.caption = caption
		self.width = width
		self.height = height
		self.likeCount = likeCount
		self.isLiked = isLiked
	}
}

public struct Page<T: Codable & Sendable>: Codable, Sendable {
	public var items: [T]
	public var nextCursor: String?

	public init(items: [T], nextCursor: String?) {
		self.items = items
		self.nextCursor = nextCursor
	}
}

public struct Upload: Codable, Sendable {
	public var id: UUID
	public var expiresAt: Date
	public var width: Int
	public var height: Int

	public init(id: UUID, expiresAt: Date, width: Int, height: Int) {
		self.id = id
		self.expiresAt = expiresAt
		self.width = width
		self.height = height
	}
}

public struct CreatePost: Codable, Sendable {
	public var id: UUID
	public var uploadID: UUID
	public var caption: String?

	public init(id: UUID, uploadID: UUID, caption: String?) {
		self.id = id
		self.uploadID = uploadID
		self.caption = caption
	}
}

public struct Empty: Codable, Sendable { public init() {} }

public struct FeedCursor: Codable, Sendable {
	public let time: Date
	public let id: UUID

	public init(time: Date, id: UUID) {
		self.time = time
		self.id = id
	}

	public func encoded() throws -> String {
		try Wire.encoder().encode(self).base64EncodedString()
	}

	public static func decode(_ text: String) throws -> Self {
		guard text.count < 512, let data = Data(base64Encoded: text) else {
			throw APIError("invalid_cursor", "Invalid pagination cursor.")
		}
		return try Wire.decoder().decode(Self.self, from: data)
	}
}

/// Private key material belongs only on clients. This format must never be accepted by server endpoints.
public struct AccountExport: Codable, Sendable, Equatable {
	public let version: Int
	public let server: String
	public let username: String
	public let accountID: UUID?
	public let privateKey: Data

	public init(server: String, username: String, accountID: UUID?, privateKey: Data) {
		version = 1
		self.server = server
		self.username = username
		self.accountID = accountID
		self.privateKey = privateKey
	}

	public func text() throws -> String {
		"social-account-v1:" + (try Wire.encoder().encode(self)).base64EncodedString()
	}

	public static func parse(_ text: String) throws -> Self {
		let prefix = "social-account-v1:"
		let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
		guard trimmed.count < 8_192, trimmed.hasPrefix(prefix),
			  let data = Data(base64Encoded: String(trimmed.dropFirst(prefix.count))),
			  let value = try? Wire.decoder().decode(Self.self, from: data), value.version == 1,
			  value.privateKey.count == 32, Limits.validUsername(value.username),
			  (try? Wire.origin(value.server)) == value.server
				else { throw FormatError.invalidKey }
		return value
	}
}
