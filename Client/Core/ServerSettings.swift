import Foundation
import SocialShared

public enum ServerSettings {
	private static let key = "serverURL"

	public static func load(defaults: UserDefaults = .standard) -> String {
		guard let saved = defaults.string(forKey: key), !saved.isEmpty else { return ServerDefaults.url }
		return saved
	}

	@discardableResult
	public static func save(_ address: String, defaults: UserDefaults = .standard) throws -> String {
		let server = try Wire.origin(address)
		defaults.set(server, forKey: key)
		return server
	}

	public static func remove(defaults: UserDefaults = .standard) {
		defaults.removeObject(forKey: key)
	}
}
