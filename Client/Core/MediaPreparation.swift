import Foundation
import ImageIO
import UniformTypeIdentifiers
import SocialShared

public enum MediaPreparation {
	public static func jpeg(from data: Data) throws -> Data {
		guard data.count <= 256 * 1_024 * 1_024,
			let source = CGImageSourceCreateWithData(
				data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
			let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
			let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int,
			w > 0, h > 0
		else { throw APIError("invalid_image", "Choose a readable photo or image file.") }
		let swapped = (5...8).contains(props[kCGImagePropertyOrientation] as? Int ?? 1)
		let width = swapped ? h : w, height = swapped ? w : h
		let scale = min(1.0, Double(Limits.imageWidth) / Double(width), Double(Limits.imageHeight) / Double(height))
		let edge = max(1, Int(floor(Double(max(width, height)) * scale)))
		guard
			let image = CGImageSourceCreateThumbnailAtIndex(
				source, 0,
				[
					kCGImageSourceCreateThumbnailFromImageAlways: true,
					kCGImageSourceCreateThumbnailWithTransform: true,
					kCGImageSourceThumbnailMaxPixelSize: edge, kCGImageSourceShouldCacheImmediately: true,
				] as CFDictionary)
		else { throw APIError("invalid_image", "The selected image could not be decoded.") }
		let data = NSMutableData()
		guard let out = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
			throw APIError("invalid_image", "Unable to prepare image.")
		}
		CGImageDestinationAddImage(out, image, [kCGImageDestinationLossyCompressionQuality: 0.88] as CFDictionary)
		guard CGImageDestinationFinalize(out), data.length <= Limits.uploadBytes else {
			throw APIError("image_too_large", "The prepared image is larger than 64 MiB.")
		}
		return data as Data
	}

	public static func downsample(_ data: Data, edge: Int) -> CGImage? {
		guard
			let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary)
		else { return nil }
		return CGImageSourceCreateThumbnailAtIndex(
			source, 0,
			[
				kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
				kCGImageSourceThumbnailMaxPixelSize: edge,
			] as CFDictionary)
	}
}
