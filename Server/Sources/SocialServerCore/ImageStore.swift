import Foundation
import ImageIO
import UniformTypeIdentifiers
import SocialShared

public actor ImageStore {
	public let directory: URL
	private let database: SocialDatabase
	private let byteLimit: Int
	private var inFlight: Set<UUID> = []

	public init(directory: URL, database: SocialDatabase, byteLimit: Int = Limits.uploadBytes) throws {
		self.directory = directory.appendingPathComponent("images", isDirectory: true)
		self.database = database
		self.byteLimit = byteLimit
		try FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
	}

	public func upload(_ data: Data, owner: UUID, now: Date = Date()) async throws -> Upload {
		guard !data.isEmpty, data.count <= byteLimit else {
			throw ServerFailure(413, "upload_too_large", "The image exceeds the upload limit.")
		}
		let id = UUID()
		inFlight.insert(id)
		defer { inFlight.remove(id) }
		do {
			let size = try autoreleasepool { () throws -> (Int, Int) in
				guard
					let source = CGImageSourceCreateWithData(
						data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
					CGImageSourceGetType(source) as String? == UTType.jpeg.identifier,
					CGImageSourceGetCount(source) == 1,
					let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
					let w = props[kCGImagePropertyPixelWidth] as? Int,
					let h = props[kCGImagePropertyPixelHeight] as? Int,
					w > 0, h > 0, w <= 65_535, h <= 65_535,
					CGImageSourceGetStatus(source) == .statusComplete
				else {
					throw ServerFailure(400, "invalid_image", "Upload a complete, single-frame JPEG image.")
				}
				let orientation = props[kCGImagePropertyOrientation] as? Int ?? 1
				let swapped = (5...8).contains(orientation)
				let width = swapped ? h : w, height = swapped ? w : h
				let scale = min(
					1.0, Double(Limits.imageWidth) / Double(width), Double(Limits.imageHeight) / Double(height))
				let edge = max(1, Int(floor(Double(max(width, height)) * scale)))
				guard
					let image = CGImageSourceCreateThumbnailAtIndex(
						source, 0,
						[
							kCGImageSourceCreateThumbnailFromImageAlways: true,
							kCGImageSourceCreateThumbnailWithTransform: true,
							kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: edge,
						] as CFDictionary), image.width <= Limits.imageWidth, image.height <= Limits.imageHeight
				else {
					throw ServerFailure(400, "invalid_image", "The JPEG image could not be decoded.")
				}
				// No source properties are copied: the re-encoded image contains no EXIF/GPS metadata.
				try Self.write(image, to: url(id, thumbnail: false))
				guard let clean = CGImageSourceCreateWithURL(url(id, thumbnail: false) as CFURL, nil),
					let thumb = CGImageSourceCreateThumbnailAtIndex(
						clean, 0,
						[
							kCGImageSourceCreateThumbnailFromImageAlways: true,
							kCGImageSourceThumbnailMaxPixelSize: min(
								Limits.thumbnailEdge, max(image.width, image.height)),
						] as CFDictionary)
				else { throw ServerFailure(400, "invalid_image", "Could not create thumbnail.") }
				try Self.write(thumb, to: url(id, thumbnail: true))
				return (image.width, image.height)
			}
			let value = Upload(id: id, expiresAt: now.addingTimeInterval(3_600), width: size.0, height: size.1)
			try await database.addUpload(value, owner: owner)
			return value
		} catch {
			removeFiles(id)
			throw error
		}
	}

	private static func write(_ image: CGImage, to url: URL) throws {
		let temp = url.appendingPathExtension("partial")
		defer { try? FileManager.default.removeItem(at: temp) }
		guard let out = CGImageDestinationCreateWithURL(temp as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
		else {
			throw ServerFailure(500, "image_write", "Unable to save image.")
		}
		CGImageDestinationAddImage(out, image, [kCGImageDestinationLossyCompressionQuality: 0.88] as CFDictionary)
		guard CGImageDestinationFinalize(out) else { throw ServerFailure(500, "image_write", "Unable to save image.") }
		try FileManager.default.moveItem(at: temp, to: url)
	}

	private func url(_ id: UUID, thumbnail: Bool) -> URL {
		directory.appendingPathComponent("\(id.uuidString)\(thumbnail ? "-thumb" : "").jpg")
	}

	public func read(postID: UUID, thumbnail: Bool) async throws -> Data {
		let id = try await database.imageID(for: postID)
		do {
			return try Data(contentsOf: url(id, thumbnail: thumbnail))
		} catch {
			throw ServerFailure(404, "image_missing", "The image is unavailable.")
		}
	}

	private func removeFiles(_ id: UUID) {
		for thumb in [false, true] {
			try? FileManager.default.removeItem(at: url(id, thumbnail: thumb))
		}
	}

	public func remove(_ id: UUID) {
		removeFiles(id)
	}

	public func cleanup(now: Date = Date()) async throws {
		let live = try await database.liveImageIDs(now: now)
		for file in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
			let stem =
				file.lastPathComponent.replacingOccurrences(of: "-thumb", with: "").components(separatedBy: ".")[0]
			if let id = UUID(uuidString: stem), !live.contains(id), !inFlight.contains(id) {
				try FileManager.default.removeItem(at: file)
			}
		}
	}
}
