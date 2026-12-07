import Foundation
import SocialShared

public struct HTTPRequest: Sendable {
	public var method: String
	public var target: String
	public var authorization: String?
	public var contentType: String?
	public var body: Data

	public init(
		method: String, target: String, authorization: String? = nil, contentType: String? = nil, body: Data = Data()
	) {
		self.method = method
		self.target = target
		self.authorization = authorization
		self.contentType = contentType
		self.body = body
	}
}
public struct HTTPResponse: Sendable {
	public var status: Int
	public var contentType: String
	public var body: Data

	public static func json<T: Encodable>(_ value: T, status: Int = 200) throws -> Self {
		Self(status: status, contentType: "application/json", body: try Wire.encoder().encode(value))
	}
}
public struct Router: Sendable {
	public let database: SocialDatabase
	public let auth: Authentication
	public let images: ImageStore

	public init(database: SocialDatabase, auth: Authentication, images: ImageStore) {
		self.database = database
		self.auth = auth
		self.images = images
	}

	public func respond(_ request: HTTPRequest) async -> HTTPResponse {
		do {
			return try await route(request)
		} catch let e as ServerFailure {
			return (try? .json(e.error, status: e.status)) ?? Self.internalError
		} catch is DecodingError {
			return (try? .json(APIError("invalid_json", "The request body is invalid."), status: 400))
				?? Self.internalError
		} catch let e as APIError {
			return (try? .json(e, status: 400)) ?? Self.internalError
		} catch {
			return Self.internalError
		}
	}

	private static let internalError = HTTPResponse(
		status: 500, contentType: "application/json",
		body: Data("{\"code\":\"internal_error\",\"message\":\"The server could not complete this request.\"}".utf8))

	private func decode<T: Decodable>(_ type: T.Type, _ r: HTTPRequest) throws -> T {
		guard r.contentType?.split(separator: ";").first?.lowercased() == "application/json", r.body.count <= 16_384
		else {
			throw ServerFailure(400, "invalid_json", "Expected a JSON body of at most 16 KiB.")
		}
		return try Wire.decoder().decode(type, from: r.body)
	}

	private func route(_ r: HTTPRequest) async throws -> HTTPResponse {
		guard r.target.hasPrefix("/"), !r.target.hasPrefix("//"), let c = URLComponents(string: r.target),
			c.fragment == nil
		else { throw ServerFailure(400, "invalid_url", "Invalid request URL.") }
		let path = c.path.split(separator: "/").map(String.init)
		guard c.percentEncodedPath == c.path, c.path == "/" + path.joined(separator: "/") else {
			throw ServerFailure(400, "invalid_url", "Use the canonical endpoint path.")
		}
		let query = c.queryItems ?? []
		func value(_ key: String) -> String? {
			query.first { $0.name == key }?.value
		}
		func uuid(_ index: Int) throws -> UUID {
			guard path.indices.contains(index), let id = UUID(uuidString: path[index]) else {
				throw ServerFailure(400, "invalid_id", "Invalid identifier.")
			}
			return id
		}
		if r.method == "POST", path == ["v1", "auth", "challenge"] {
			return try .json(await auth.challenge(decode(ChallengeRequest.self, r)))
		}
		if r.method == "POST", path == ["v1", "auth", "register"] {
			return try .json(await auth.prove(decode(AuthProof.self, r), operation: .register), status: 201)
		}
		if r.method == "POST", path == ["v1", "auth", "session"] {
			return try .json(await auth.prove(decode(AuthProof.self, r), operation: .login))
		}
		let user = try await auth.authenticate(r.authorization)
		if r.method == "DELETE", path == ["v1", "auth", "session"] {
			await auth.logout(r.authorization)
			return try .json(Empty())
		}
		if r.method == "GET", path == ["v1", "me"] {
			return try .json(await database.member(user, viewer: user))
		}
		if r.method == "GET", path == ["v1", "users"] {
			return try .json(await database.members(search: String((value("search") ?? "").prefix(30)), viewer: user))
		}
		if path.count == 3, path.prefix(2) == ["v1", "users"], r.method == "GET" {
			return try .json(await database.member(uuid(2), viewer: user))
		}
		if path.count == 4, path.prefix(2) == ["v1", "users"] {
			if path[3] == "follow", ["PUT", "DELETE"].contains(r.method) {
				return try .json(await database.follow(uuid(2), viewer: user, enabled: r.method == "PUT"))
			}
			if path[3] == "posts", r.method == "GET" {
				return try .json(
					await database.posts(
						viewer: user, author: uuid(2), cursor: value("cursor"), limit: Int(value("limit") ?? "20") ?? 20
					))
			}
		}
		if path == ["v1", "feed"], r.method == "GET" {
			return try .json(
				await database.posts(viewer: user, cursor: value("cursor"), limit: Int(value("limit") ?? "20") ?? 20))
		}
		if path == ["v1", "uploads"], r.method == "POST" {
			guard r.contentType?.lowercased() == "image/jpeg" else {
				throw ServerFailure(415, "jpeg_required", "Upload a JPEG using image/jpeg.")
			}
			return try .json(await images.upload(r.body, owner: user), status: 201)
		}
		if path == ["v1", "posts"], r.method == "POST" {
			return try .json(await database.createPost(decode(CreatePost.self, r), viewer: user), status: 201)
		}
		if path.count >= 3, path.prefix(2) == ["v1", "posts"] {
			let id = try uuid(2)
			if path.count == 3, r.method == "GET" {
				return try .json(await database.post(id, viewer: user))
			}
			if path.count == 3, r.method == "DELETE" {
				if let image = try await database.deletePost(id, viewer: user) {
					await images.remove(image)
				}
				return try .json(Empty())
			}
			if path.count == 4, path[3] == "like", ["PUT", "DELETE"].contains(r.method) {
				return try .json(await database.like(id, viewer: user, enabled: r.method == "PUT"))
			}
			if path.count == 4, ["image", "thumbnail"].contains(path[3]), r.method == "GET" {
				return HTTPResponse(
					status: 200, contentType: "image/jpeg",
					body: try await images.read(postID: id, thumbnail: path[3] == "thumbnail"))
			}
		}
		throw ServerFailure(404, "not_found", "Endpoint not found.")
	}
}
