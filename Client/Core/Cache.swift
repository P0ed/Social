import Foundation
import SwiftData
import CryptoKit
import SocialShared

public enum ClientSchemaV1: VersionedSchema {
	public static let versionIdentifier = Schema.Version(1, 0, 0)
	public static var models: [any PersistentModel.Type] { [FeedRow.self] }

	@Model public final class FeedRow {
		@Attribute(.unique) public var key: String
		public var namespace: String
		public var rank: Int
		public var loadedAt: Date
		public var json: Data

		public init(key: String, namespace: String, rank: Int, loadedAt: Date, json: Data) {
			self.key = key
			self.namespace = namespace
			self.rank = rank
			self.loadedAt = loadedAt
			self.json = json
		}
	}
}
public enum ClientMigrations: SchemaMigrationPlan {
	public static var schemas: [any VersionedSchema.Type] { [ClientSchemaV1.self] }
	public static var stages: [MigrationStage] { [] }
}
public struct CachedFeed: Sendable {
	public let posts: [Post]
	public let loadedAt: Date?
}

@ModelActor public actor FeedCache {
	public init(directory: URL) throws {
		try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
		let schema = Schema(versionedSchema: ClientSchemaV1.self)
		let config = ModelConfiguration(
			"FeedCache", schema: schema, url: directory.appendingPathComponent("FeedCache.store"),
			cloudKitDatabase: .none)
		let container = try ModelContainer(for: schema, migrationPlan: ClientMigrations.self, configurations: [config])
		modelContainer = container
		let context = ModelContext(container)
		context.autosaveEnabled = false
		modelExecutor = DefaultSerialModelExecutor(modelContext: context)
	}

	public static func namespace(server: String, account: UUID) -> String {
		server + "|" + account.uuidString
	}

	public func load(namespace: String) throws -> CachedFeed {
		let rows = try modelContext.fetch(
			FetchDescriptor<ClientSchemaV1.FeedRow>(
				predicate: #Predicate { $0.namespace == namespace },
				sortBy: [SortDescriptor(\ClientSchemaV1.FeedRow.rank)]))
		return CachedFeed(
			posts: try rows.map { try Wire.decoder().decode(Post.self, from: $0.json) }, loadedAt: rows.first?.loadedAt)
	}

	public func save(_ posts: [Post], namespace: String, now: Date = Date()) throws {
		do {
			let rows = try modelContext.fetch(
				FetchDescriptor<ClientSchemaV1.FeedRow>(predicate: #Predicate { $0.namespace == namespace }))
			var byKey = Dictionary(uniqueKeysWithValues: rows.map { ($0.key, $0) })
			var seen: Set<UUID> = []
			for (rank, p) in posts.filter({ seen.insert($0.id).inserted }).prefix(Limits.feedCacheCount).enumerated() {
				let key = namespace + "|" + p.id.uuidString, json = try Wire.encoder().encode(p)
				if let row = byKey.removeValue(forKey: key) {
					row.rank = rank
					row.loadedAt = now
					row.json = json
				} else {
					modelContext.insert(
						ClientSchemaV1.FeedRow(key: key, namespace: namespace, rank: rank, loadedAt: now, json: json))
				}
			}
			byKey.values.forEach { modelContext.delete($0) }
			try modelContext.save()
		} catch {
			modelContext.rollback()
			throw error
		}
	}

	public func removeAll() throws {
		do {
			let rows = try modelContext.fetch(FetchDescriptor<ClientSchemaV1.FeedRow>())
			rows.forEach { modelContext.delete($0) }
			try modelContext.save()
		} catch {
			modelContext.rollback()
			throw error
		}
	}
}

public actor ImageCache {
	private let directory: URL
	private let limit: Int

	public init(directory: URL, limit: Int = Limits.imageCacheBytes) throws {
		self.directory = directory
		self.limit = limit
		try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
	}

	private func url(namespace: String, path: String) -> URL {
		let name = SHA256.hash(data: Data((namespace + "|" + path).utf8)).map { String(format: "%02x", $0) }.joined()
		return directory.appendingPathComponent(name + ".jpg")
	}

	public func read(namespace: String, path: String) throws -> Data? {
		let file = url(namespace: namespace, path: path)
		guard FileManager.default.fileExists(atPath: file.path) else { return nil }
		let data = try Data(contentsOf: file)
		try FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
		return data
	}

	public func save(_ data: Data, namespace: String, path: String) throws {
		guard data.count <= limit else { return }
		try data.write(to: url(namespace: namespace, path: path), options: .atomic)
		try prune()
	}

	public func prune() throws {
		let files = try FileManager.default
			.contentsOfDirectory(
				at: directory, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]
			)
			.filter { $0.pathExtension == "jpg" }
		let entries =
			try files.map { file in
				(file, try file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]))
			}
			.sorted { ($0.1.contentModificationDate ?? .distantPast) < ($1.1.contentModificationDate ?? .distantPast) }
		var total = entries.reduce(0) { $0 + ($1.1.fileSize ?? 0) }
		for (file, values) in entries where total > limit {
			try FileManager.default.removeItem(at: file)
			total -= values.fileSize ?? 0
		}
	}

	public func removeAll() throws {
		for file in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
			try FileManager.default.removeItem(at: file)
		}
	}
}
