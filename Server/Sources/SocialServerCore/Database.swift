import Foundation
import SwiftData
import SocialShared

public struct ServerFailure: Error, Sendable {
	public let status: Int
	public let error: APIError

	public init(_ status: Int, _ code: String, _ message: String) {
		self.status = status
		error = APIError(code, message)
	}
}

public enum SocialSchemaV1: VersionedSchema {
	public static let versionIdentifier = Schema.Version(1, 0, 0)

	public static var models: [any PersistentModel.Type] {
		[UserRow.self, PostRow.self, FollowRow.self, LikeRow.self, UploadRow.self]
	}

	@Model public final class UserRow {
		@Attribute(.unique) public var id: UUID
		@Attribute(.unique) public var username: String
		public var publicKey: Data
		public var createdAt: Date

		public init(id: UUID = UUID(), username: String, publicKey: Data, createdAt: Date) {
			self.id = id
			self.username = username
			self.publicKey = publicKey
			self.createdAt = createdAt
		}
	}

	@Model public final class PostRow {
		@Attribute(.unique) public var id: UUID
		public var sortID: String
		public var authorID: UUID
		public var imageID: UUID
		public var createdAt: Date
		public var caption: String?
		public var width: Int
		public var height: Int

		public init(id: UUID, authorID: UUID, imageID: UUID, createdAt: Date, caption: String?, width: Int, height: Int)
		{
			self.id = id
			self.sortID = id.uuidString
			self.authorID = authorID
			self.imageID = imageID
			self.createdAt = createdAt
			self.caption = caption
			self.width = width
			self.height = height
		}
	}

	@Model public final class FollowRow {
		@Attribute(.unique) public var pair: String
		public var source: UUID
		public var target: UUID

		public init(source: UUID, target: UUID) {
			self.source = source
			self.target = target
			pair = "\(source):\(target)"
		}
	}

	@Model public final class LikeRow {
		@Attribute(.unique) public var pair: String
		public var userID: UUID
		public var postID: UUID

		public init(userID: UUID, postID: UUID) {
			self.userID = userID
			self.postID = postID
			pair = "\(userID):\(postID)"
		}
	}

	@Model public final class UploadRow {
		@Attribute(.unique) public var id: UUID
		public var ownerID: UUID
		public var expiresAt: Date
		public var width: Int
		public var height: Int

		public init(id: UUID, ownerID: UUID, expiresAt: Date, width: Int, height: Int) {
			self.id = id
			self.ownerID = ownerID
			self.expiresAt = expiresAt
			self.width = width
			self.height = height
		}
	}
}
public enum SocialMigrations: SchemaMigrationPlan {
	public static var schemas: [any VersionedSchema.Type] { [SocialSchemaV1.self] }
	public static var stages: [MigrationStage] { [] }
}

private typealias UserRow = SocialSchemaV1.UserRow
private typealias PostRow = SocialSchemaV1.PostRow
private typealias FollowRow = SocialSchemaV1.FollowRow
private typealias LikeRow = SocialSchemaV1.LikeRow
private typealias UploadRow = SocialSchemaV1.UploadRow

@ModelActor
public actor SocialDatabase {
	public init(directory: URL) throws {
		try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
		let schema = Schema(versionedSchema: SocialSchemaV1.self)
		let config = ModelConfiguration(
			"Social", schema: schema, url: directory.appendingPathComponent("Social.store"), cloudKitDatabase: .none)
		let container = try ModelContainer(for: schema, migrationPlan: SocialMigrations.self, configurations: [config])
		modelContainer = container
		let context = ModelContext(container)
		context.autosaveEnabled = false
		modelExecutor = DefaultSerialModelExecutor(modelContext: context)
	}

	private func user(_ id: UUID) throws -> UserRow {
		guard let u = try modelContext.fetch(FetchDescriptor<UserRow>(predicate: #Predicate { $0.id == id })).first
		else {
			throw ServerFailure(404, "not_found", "Member not found.")
		}
		return u
	}

	private func postRow(_ id: UUID) throws -> PostRow {
		guard let p = try modelContext.fetch(FetchDescriptor<PostRow>(predicate: #Predicate { $0.id == id })).first
		else {
			throw ServerFailure(404, "not_found", "Post not found.")
		}
		return p
	}

	private func commit() throws {
		do {
			try modelContext.save()
		} catch {
			modelContext.rollback()
			throw error
		}
	}

	private func memberValue(_ u: UserRow, viewer: UUID) throws -> Member {
		let id = u.id
		let followers = try modelContext.fetchCount(
			FetchDescriptor<FollowRow>(predicate: #Predicate { $0.target == id }))
		let following = try modelContext.fetchCount(
			FetchDescriptor<FollowRow>(predicate: #Predicate { $0.source == id }))
		let posts = try modelContext.fetchCount(FetchDescriptor<PostRow>(predicate: #Predicate { $0.authorID == id }))
		let pair = "\(viewer):\(id)"
		let follows =
			try modelContext.fetchCount(FetchDescriptor<FollowRow>(predicate: #Predicate { $0.pair == pair })) > 0
		return Member(
			id: id, username: u.username, followers: followers, following: following, postCount: posts,
			isFollowing: follows)
	}

	private func postValue(_ p: PostRow, viewer: UUID) throws -> Post {
		let id = p.id, pair = "\(viewer):\(p.id)"
		let count = try modelContext.fetchCount(FetchDescriptor<LikeRow>(predicate: #Predicate { $0.postID == id }))
		let liked = try modelContext.fetchCount(FetchDescriptor<LikeRow>(predicate: #Predicate { $0.pair == pair })) > 0
		return Post(
			id: p.id, author: try memberValue(user(p.authorID), viewer: viewer), createdAt: p.createdAt,
			caption: p.caption, width: p.width, height: p.height, likeCount: count, isLiked: liked)
	}

	public func register(username: String, publicKey: Data, now: Date = Date()) throws -> Member {
		guard Limits.validUsername(username), publicKey.count == 32 else {
			throw ServerFailure(400, "invalid_account", "Invalid username or public key.")
		}
		guard
			try modelContext.fetchCount(FetchDescriptor<UserRow>(predicate: #Predicate { $0.username == username }))
				== 0
		else {
			throw ServerFailure(409, "username_taken", "That username is already registered.")
		}
		guard try modelContext.fetchCount(FetchDescriptor<UserRow>()) < Limits.accounts else {
			throw ServerFailure(409, "server_full", "This server has reached 128 accounts.")
		}
		let u = UserRow(username: username, publicKey: publicKey, createdAt: now)
		modelContext.insert(u)
		try commit()
		return try memberValue(u, viewer: u.id)
	}

	public func login(username: String, publicKey: Data) throws -> Member {
		guard
			let u = try modelContext.fetch(FetchDescriptor<UserRow>(predicate: #Predicate { $0.username == username }))
				.first, u.publicKey == publicKey
		else {
			throw ServerFailure(401, "invalid_identity", "The username or account key is incorrect.")
		}
		return try memberValue(u, viewer: u.id)
	}

	public func resetKey(username: String, publicKey: Data) throws {
		guard publicKey.count == 32 else {
			throw ServerFailure(400, "invalid_key", "Expected a 32-byte Ed25519 public key.")
		}
		guard
			let u = try modelContext.fetch(FetchDescriptor<UserRow>(predicate: #Predicate { $0.username == username }))
				.first
		else { throw ServerFailure(404, "not_found", "Member not found.") }
		u.publicKey = publicKey
		try commit()
	}

	public func removeUser(username: String) throws {
		guard
			let user =
				try modelContext.fetch(FetchDescriptor<UserRow>(predicate: #Predicate { $0.username == username }))
				.first
		else { throw ServerFailure(404, "not_found", "Member not found.") }
		let id = user.id
		let posts = try modelContext.fetch(FetchDescriptor<PostRow>(predicate: #Predicate { $0.authorID == id }))
		let postIDs = posts.map(\.id)
		let follows = try modelContext.fetch(
			FetchDescriptor<FollowRow>(predicate: #Predicate { $0.source == id || $0.target == id }))
		let likes = try modelContext.fetch(
			FetchDescriptor<LikeRow>(predicate: #Predicate { $0.userID == id || postIDs.contains($0.postID) }))
		let uploads = try modelContext.fetch(FetchDescriptor<UploadRow>(predicate: #Predicate { $0.ownerID == id }))
		likes.forEach { modelContext.delete($0) }
		follows.forEach { modelContext.delete($0) }
		uploads.forEach { modelContext.delete($0) }
		posts.forEach { modelContext.delete($0) }
		modelContext.delete(user)
		try commit()
	}

	public func member(_ id: UUID, viewer: UUID) throws -> Member {
		try memberValue(user(id), viewer: viewer)
	}

	public func members(search: String, viewer: UUID) throws -> [Member] {
		let rows = try modelContext.fetch(FetchDescriptor<UserRow>(sortBy: [SortDescriptor(\UserRow.username)]))
		return try rows.filter { search.isEmpty || $0.username.contains(search.lowercased()) }
			.map { try memberValue($0, viewer: viewer) }
	}

	public func follow(_ id: UUID, viewer: UUID, enabled: Bool) throws -> Member {
		let target = try user(id)
		guard viewer != id else { throw ServerFailure(400, "self_follow", "Your own posts are already in your feed.") }
		let pair = "\(viewer):\(id)"
		let existing = try modelContext.fetch(FetchDescriptor<FollowRow>(predicate: #Predicate { $0.pair == pair }))
		if enabled && existing.isEmpty {
			modelContext.insert(FollowRow(source: viewer, target: id))
		}
		if !enabled {
			existing.forEach { modelContext.delete($0) }
		}
		try commit()
		return try memberValue(target, viewer: viewer)
	}

	public func like(_ id: UUID, viewer: UUID, enabled: Bool) throws -> Post {
		let post = try postRow(id), pair = "\(viewer):\(id)"
		let existing = try modelContext.fetch(FetchDescriptor<LikeRow>(predicate: #Predicate { $0.pair == pair }))
		if enabled && existing.isEmpty {
			modelContext.insert(LikeRow(userID: viewer, postID: id))
		}
		if !enabled {
			existing.forEach { modelContext.delete($0) }
		}
		try commit()
		return try postValue(post, viewer: viewer)
	}

	public func addUpload(_ upload: Upload, owner: UUID) throws {
		_ = try user(owner)
		modelContext.insert(
			UploadRow(
				id: upload.id, ownerID: owner, expiresAt: upload.expiresAt, width: upload.width, height: upload.height))
		try commit()
	}

	public func createPost(_ request: CreatePost, viewer: UUID, now: Date = Date()) throws -> Post {
		guard (request.caption?.count ?? 0) <= Limits.caption else {
			throw ServerFailure(400, "caption_too_long", "Captions can contain up to 2,200 characters.")
		}
		let id = request.id
		if let existing = try modelContext.fetch(FetchDescriptor<PostRow>(predicate: #Predicate { $0.id == id })).first
		{
			guard existing.authorID == viewer else {
				throw ServerFailure(409, "id_conflict", "That post ID is already in use.")
			}
			guard existing.imageID == request.uploadID, existing.caption == request.caption else {
				throw ServerFailure(409, "id_conflict", "A retry must contain the same upload and caption.")
			}
			return try postValue(existing, viewer: viewer)
		}
		let uploadID = request.uploadID
		guard
			let upload = try modelContext.fetch(FetchDescriptor<UploadRow>(predicate: #Predicate { $0.id == uploadID }))
				.first,
			upload.ownerID == viewer, upload.expiresAt > now
		else {
			throw ServerFailure(400, "invalid_upload", "The upload is missing, expired, or belongs to another account.")
		}
		let timestamp = Date(timeIntervalSince1970: floor(now.timeIntervalSince1970 * 1_000) / 1_000)
		let post = PostRow(
			id: id, authorID: viewer, imageID: upload.id, createdAt: timestamp, caption: request.caption,
			width: upload.width, height: upload.height)
		modelContext.insert(post)
		modelContext.delete(upload)
		try commit()
		return try postValue(post, viewer: viewer)
	}

	public func post(_ id: UUID, viewer: UUID) throws -> Post {
		try postValue(postRow(id), viewer: viewer)
	}

	public func imageID(for postID: UUID) throws -> UUID {
		try postRow(postID).imageID
	}

	@discardableResult
	public func deletePost(_ id: UUID, viewer: UUID) throws -> UUID? {
		guard let p = try modelContext.fetch(FetchDescriptor<PostRow>(predicate: #Predicate { $0.id == id })).first
		else { return nil }
		guard p.authorID == viewer else {
			throw ServerFailure(403, "forbidden", "Only the author can delete this post.")
		}
		let imageID = p.imageID
		let likes = try modelContext.fetch(FetchDescriptor<LikeRow>(predicate: #Predicate { $0.postID == id }))
		likes.forEach { modelContext.delete($0) }
		modelContext.delete(p)
		try commit()
		return imageID
	}

	public func posts(viewer: UUID, author: UUID? = nil, cursor: String? = nil, limit: Int = 20) throws -> Page<Post> {
		var ids: [UUID]
		if let author {
			_ = try user(author)
			ids = [author]
		} else {
			ids = try modelContext.fetch(FetchDescriptor<FollowRow>(predicate: #Predicate { $0.source == viewer }))
				.map(\.target)
			ids.append(viewer)
		}
		let c = try cursor.map { try FeedCursor.decode($0) }
		let before = c?.time ?? Date.distantFuture, beforeID = c?.id.uuidString ?? ""
		let count = max(1, min(50, limit))
		var descriptor = FetchDescriptor<PostRow>(
			predicate: #Predicate {
				ids.contains($0.authorID) && ($0.createdAt < before || ($0.createdAt == before && $0.sortID < beforeID))
			},
			sortBy: [
				SortDescriptor(\PostRow.createdAt, order: .reverse),
				SortDescriptor(\PostRow.sortID, comparator: .lexical, order: .reverse),
			])
		descriptor.fetchLimit = count + 1
		let rows = try modelContext.fetch(descriptor), selected = Array(rows.prefix(count))
		let next =
			rows.count > count ? try selected.last.map { try FeedCursor(time: $0.createdAt, id: $0.id).encoded() } : nil
		return Page(items: try selected.map { try postValue($0, viewer: viewer) }, nextCursor: next)
	}

	/// Called only while the image worker holds its serial executor, so no in-flight file can be removed.
	public func liveImageIDs(now: Date = Date()) throws -> Set<UUID> {
		let expired = try modelContext.fetch(FetchDescriptor<UploadRow>(predicate: #Predicate { $0.expiresAt <= now }))
		expired.forEach { modelContext.delete($0) }
		try commit()
		let posts = try modelContext.fetch(FetchDescriptor<PostRow>()).map(\.imageID)
		let pending = try modelContext.fetch(FetchDescriptor<UploadRow>()).map(\.id)
		return Set(posts + pending)
	}
}
