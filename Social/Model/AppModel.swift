import Foundation
import Observation
import CryptoKit
import SocialShared
import SocialClientCore

@MainActor @Observable
final class AppModel {
	var identity: AccountExport?
	private(set) var serverURL = ServerSettings.load()
	var me: Member?
	var feed: [Post] = []
	var people: [Member] = []
	var stale = true
	var status = "Loading saved posts…"
	var error: String?
	var busy = false
	var removingAccount = false
	var loadingFeed = false
	var pendingNameConflict = false
	var hasMore = false
	var api: APIClient?
	var feedCache: FeedCache?
	var imageCache: ImageCache?
	var draft = Draft()

	private var cursor: String?
	private var generation = UUID()
	private var mutations: Set<String> = []
	private let files: URL

	struct Draft: Codable {
		var id = UUID()
		var jpeg: Data?
		var caption = ""
		var upload: Upload?
		var submitted: CreatePost?
	}

	init() {
		files = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
			.appendingPathComponent("Social", isDirectory: true)
		do {
			feedCache = try FeedCache(directory: files.appendingPathComponent("feed"))
			imageCache = try ImageCache(directory: files.appendingPathComponent("images"))
			identity = try IdentityVault.load()
			if let identity {
				api = serverURL.isEmpty ? nil : try APIClient(server: serverURL, identity: identity)
				if let id = identity.accountID {
					me = Member(id: id, username: identity.username)
				}
				loadDraft()
			}
		} catch {
			self.error = error.localizedDescription
		}
	}

	var namespace: String? {
		guard !serverURL.isEmpty, let id = identity?.accountID else { return nil }
		return FeedCache.namespace(server: serverURL, account: id)
	}

	var draftURL: URL? {
		guard let namespace else { return nil }
		let safe = SHA256.hash(data: Data(namespace.utf8)).map { String(format: "%02x", $0) }.joined()
		return files.appendingPathComponent("draft-\(safe).json")
	}

	func saveDraft() {
		guard !removingAccount, let draftURL else { return }
		do {
			try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
			try Wire.encoder().encode(draft).write(to: draftURL, options: [.atomic, .completeFileProtectionUnlessOpen])
		} catch {
			self.error = "Could not save your draft: \(error.localizedDescription)"
		}
	}

	private func loadDraft() {
		if let draftURL, let data = try? Data(contentsOf: draftURL),
			let saved = try? Wire.decoder().decode(Draft.self, from: data)
		{
			draft = saved
		} else {
			draft = Draft()
		}
	}

	func start() async {
		let generation = self.generation
		if let namespace, let cached = try? await feedCache?.load(namespace: namespace), generation == self.generation {
			feed = cached.posts
			stale = true
			status =
				cached.loadedAt.map { "Saved \($0.formatted(date: .abbreviated, time: .shortened)) · refreshing…" }
				?? "Refreshing…"
		}
		guard api != nil else { return }
		await refresh()
	}

	func register(username: String) async {
		guard !busy else { return }
		busy = true
		error = nil
		defer { busy = false }
		do {
			_ = try Wire.origin(serverURL)
			let new = try IdentityVault.generate(username: username)
			// Commit the key before the first registration request. A lost response must never lose an account.
			try IdentityVault.save(new)
			try await install(new, session: nil)
			try await finishRegistration()
		} catch {
			self.error = error.localizedDescription
		}
	}

	func retryRegistration() async {
		guard !busy else { return }
		busy = true
		error = nil
		defer { busy = false }
		do {
			try await finishRegistration()
		} catch {
			self.error = error.localizedDescription
		}
	}

	func changeServerURL(_ address: String) async {
		guard !busy else { return }
		busy = true
		error = nil
		defer { busy = false }
		do {
			let server = try Wire.origin(address)
			guard server != serverURL else { return }
			saveDraft()
			let previousAPI = api
			generation = UUID()
			serverURL = try ServerSettings.save(server)
			api = try identity.map { try APIClient(server: server, identity: $0) }
			me = identity.flatMap { value in value.accountID.map { Member(id: $0, username: value.username) } }
			feed = []
			people = []
			cursor = nil
			hasMore = false
			mutations = []
			loadingFeed = false
			stale = true
			status = "Connecting…"
			loadDraft()
			await previousAPI?.invalidate()
			if identity?.accountID != nil {
				Task { await start() }
			}
		} catch {
			self.error = error.localizedDescription
		}
	}

	private func finishRegistration() async throws {
		guard let identity, let api else { throw FormatError.invalidServer }
		let session: Session
		do {
			session = try await api.authenticate(operation: .register)
		} catch let e as APIError where e.code == "username_taken" {
			// Also covers a successfully registered account whose first response was lost.
			do {
				session = try await api.authenticate()
			} catch let loginError as APIError where loginError.code == "invalid_identity" {
				pendingNameConflict = true
				throw APIError(
					"username_taken", "That username belongs to another account. Choose a different username below.")
			}
		}
		pendingNameConflict = false
		let ready = AccountExport(
			username: identity.username, accountID: session.member.id,
			privateKey: identity.privateKey)
		try IdentityVault.save(ready)
		try await install(ready, session: session)
		await start()
	}

	func changePendingUsername(_ username: String) async {
		guard pendingNameConflict, let identity, identity.accountID == nil, !busy else { return }
		busy = true
		error = nil
		defer { busy = false }
		do {
			guard Limits.validUsername(username) else {
				throw APIError("invalid_username", "Use 3–30 lowercase letters, digits, or underscores.")
			}
			let updated = AccountExport(
				username: username, accountID: nil, privateKey: identity.privateKey)
			try IdentityVault.save(updated)
			try await install(updated, session: nil)
			try await finishRegistration()
		} catch {
			self.error = error.localizedDescription
		}
	}

	func importKey(_ text: String) async {
		guard !busy else { return }
		busy = true
		error = nil
		defer { busy = false }
		do {
			let incoming = try AccountExport.parse(text)
			let candidate = try APIClient(server: serverURL, identity: incoming)
			let session = try await candidate.authenticate()
			let ready = AccountExport(
				username: incoming.username, accountID: session.member.id,
				privateKey: incoming.privateKey)
			// Authentication and account ID validation have succeeded; only now replace the active key.
			try IdentityVault.save(ready)
			try await install(ready, session: session)
			await start()
		} catch {
			self.error = error.localizedDescription
		}
	}

	private func install(_ identity: AccountExport, session: Session?) async throws {
		saveDraft()
		generation = UUID()
		let previousAPI = api
		self.identity = identity
		api = try APIClient(server: serverURL, identity: identity, session: session)
		me = session?.member ?? identity.accountID.map { Member(id: $0, username: identity.username) }
		feed = []
		people = []
		cursor = nil
		hasMore = false
		mutations = []
		stale = true
		loadingFeed = false
		loadDraft()
		await previousAPI?.invalidate()
	}

	func removeAccount() async -> Bool {
		guard !busy, identity != nil else { return false }
		busy = true
		removingAccount = true
		error = nil
		defer {
			busy = false
			removingAccount = false
		}

		// Invalidate outstanding work before clearing storage so it cannot repopulate the caches.
		generation = UUID()
		loadingFeed = false
		let previousAPI = api
		api = nil
		await previousAPI?.invalidate()
		do {
			if feedCache == nil {
				feedCache = try FeedCache(directory: files.appendingPathComponent("feed"))
			}
			if imageCache == nil {
				imageCache = try ImageCache(directory: files.appendingPathComponent("images"))
			}
			try await feedCache?.removeAll()
			try await imageCache?.removeAll()
			for file in try FileManager.default.contentsOfDirectory(at: files, includingPropertiesForKeys: nil)
			where file.lastPathComponent.hasPrefix("draft-") && file.pathExtension == "json" {
				try FileManager.default.removeItem(at: file)
			}
			// Clear both active and replacement keys after the disk cleanup succeeds.
			try IdentityVault.removeAll()
			ServerSettings.remove()
			serverURL = ServerSettings.load()
			identity = nil
			me = nil
			feed = []
			people = []
			draft = Draft()
			cursor = nil
			hasMore = false
			mutations = []
			pendingNameConflict = false
			stale = true
			status = "Loading saved posts…"
			return true
		} catch {
			if let identity {
				api = try? APIClient(server: serverURL, identity: identity)
			}
			self.error =
				"Could not clear all data from this device. Try removing the account again. \(error.localizedDescription)"
			return false
		}
	}

	func refresh() async {
		guard let api, identity?.accountID != nil, !loadingFeed else { return }
		let generation = self.generation
		loadingFeed = true
		defer {
			if generation == self.generation {
				loadingFeed = false
			}
		}
		do {
			async let member: Member = api.request("/v1/me")
			async let page: Page<Post> = api.request("/v1/feed")
			let (newMe, result) = try await (member, page)
			guard generation == self.generation else { return }
			me = newMe
			feed = result.items
			cursor = result.nextCursor
			hasMore = cursor != nil
			stale = false
			status = "Up to date"
			if let namespace {
				try? await feedCache?.save(feed, namespace: namespace)
			}
		} catch {
			guard generation == self.generation else { return }
			stale = true
			status = "Offline or unavailable · showing saved posts"
		}
	}

	func more() async {
		guard let api, let cursor, !loadingFeed else { return }
		let generation = self.generation
		loadingFeed = true
		defer {
			if generation == self.generation {
				loadingFeed = false
			}
		}
		do {
			let escaped =
				cursor.addingPercentEncoding(
					withAllowedCharacters: .urlQueryAllowed.subtracting(CharacterSet(charactersIn: "+&="))) ?? ""
			let result: Page<Post> = try await api.request("/v1/feed?cursor=\(escaped)")
			guard generation == self.generation else { return }
			let existing = Set(feed.map(\.id))
			feed += result.items.filter { !existing.contains($0.id) }
			self.cursor = result.nextCursor
			hasMore = self.cursor != nil
			stale = false
			if let namespace {
				try? await feedCache?.save(feed, namespace: namespace)
			}
		} catch {
			if generation == self.generation {
				self.error = error.localizedDescription
			}
		}
	}

	func search(_ query: String) async {
		guard let api else { return }
		let generation = self.generation
		do {
			let q =
				query.addingPercentEncoding(
					withAllowedCharacters: .urlQueryAllowed.subtracting(CharacterSet(charactersIn: "+&="))) ?? ""
			let result: [Member] = try await api.request("/v1/users?search=\(q)")
			guard generation == self.generation, !Task.isCancelled else { return }
			people = result
		} catch {
			if generation == self.generation, !Task.isCancelled {
				self.error = error.localizedDescription
			}
		}
	}

	func follow(_ member: Member) async {
		let key = "follow:\(member.id)"
		guard let api, mutations.insert(key).inserted else { return }
		let generation = self.generation
		defer {
			if generation == self.generation {
				mutations.remove(key)
			}
		}
		var optimistic = member
		optimistic.isFollowing.toggle()
		optimistic.followers += optimistic.isFollowing ? 1 : -1
		updateMember(optimistic)
		do {
			let updated: Member = try await api.request(
				"/v1/users/\(member.id)/follow", method: optimistic.isFollowing ? "PUT" : "DELETE")
			guard generation == self.generation else { return }
			updateMember(updated)
			await refresh()
		} catch {
			guard generation == self.generation else { return }
			updateMember(member)
			self.error = error.localizedDescription
		}
	}

	private func updateMember(_ member: Member) {
		if let i = people.firstIndex(where: { $0.id == member.id }) {
			people[i] = member
		}
		for i in feed.indices where feed[i].author.id == member.id {
			feed[i].author = member
		}
	}

	func like(_ post: Post) async -> Post {
		let key = "like:\(post.id)"
		guard let api, mutations.insert(key).inserted else { return post }
		let generation = self.generation
		defer {
			if generation == self.generation {
				mutations.remove(key)
			}
		}
		var optimistic = post
		optimistic.isLiked.toggle()
		optimistic.likeCount += optimistic.isLiked ? 1 : -1
		updatePost(optimistic)
		do {
			let updated: Post = try await api.request(
				"/v1/posts/\(post.id)/like", method: optimistic.isLiked ? "PUT" : "DELETE")
			guard generation == self.generation else { return post }
			updatePost(updated)
			if let namespace {
				try? await feedCache?.save(feed, namespace: namespace)
			}
			return updated
		} catch {
			guard generation == self.generation else { return post }
			updatePost(post)
			self.error = error.localizedDescription
			return post
		}
	}

	private func updatePost(_ post: Post) {
		if let i = feed.firstIndex(where: { $0.id == post.id }) {
			feed[i] = post
		}
	}

	func delete(_ post: Post) async -> Bool {
		guard let api else { return false }
		let generation = self.generation
		do {
			let _: Empty = try await api.request("/v1/posts/\(post.id)", method: "DELETE")
			guard generation == self.generation else { return false }
			feed.removeAll { $0.id == post.id }
			if let namespace {
				try? await feedCache?.save(feed, namespace: namespace)
			}
			return true
		} catch {
			guard generation == self.generation else { return false }
			self.error = error.localizedDescription
			return false
		}
	}

	func publish() async -> Bool {
		guard let api, let jpeg = draft.jpeg, !busy else { return false }
		busy = true
		defer { busy = false }
		do {
			if draft.submitted == nil {
				if draft.upload == nil || draft.upload!.expiresAt <= Date() {
					draft.upload = try await api.request(
						"/v1/uploads", method: "POST", body: jpeg, contentType: "image/jpeg")
					saveDraft()
				}
				guard let upload = draft.upload else { return false }
				draft.submitted = CreatePost(
					id: draft.id, uploadID: upload.id, caption: draft.caption.isEmpty ? nil : draft.caption)
				saveDraft()
			}
			let _: Post = try await api.request(
				"/v1/posts", method: "POST", body: Wire.encoder().encode(draft.submitted!))
			draft = Draft()
			saveDraft()
			await refresh()
			return true
		} catch let e as APIError where e.code == "invalid_upload" {
			// A failed request may be retried after the pending upload expires; retain the image and caption.
			draft.upload = nil
			draft.submitted = nil
			saveDraft()
			self.error = e.localizedDescription
			return false
		} catch {
			saveDraft()
			self.error = error.localizedDescription
			return false
		}
	}

	func image(_ post: Post, thumbnail: Bool) async -> Data? {
		guard let namespace, let api else { return nil }
		let generation = self.generation
		let path = "/v1/posts/\(post.id)/\(thumbnail ? "thumbnail" : "image")"
		if let data = try? await imageCache?.read(namespace: namespace, path: path) {
			guard generation == self.generation else { return nil }
			return data
		}
		do {
			let data = try await api.jpeg(path)
			guard generation == self.generation else { return nil }
			try? await imageCache?.save(data, namespace: namespace, path: path)
			guard generation == self.generation else { return nil }
			return data
		} catch {
			return nil
		}
	}
}
