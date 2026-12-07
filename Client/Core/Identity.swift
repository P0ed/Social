import Foundation
import CryptoKit
import Security
import SocialShared

public extension AccountExport {
	/// Correct an unfinished registration without generating a different signing key.
	func changingRegistrationServer(to server: String) throws -> AccountExport {
		guard accountID == nil else {
			throw APIError(
				"registered_identity", "A registered account's server cannot be changed during registration.")
		}
		return AccountExport(
			server: try Wire.origin(server), username: username,
			accountID: nil, privateKey: privateKey)
	}
}

public enum IdentityVault {
	private static let service = "app.social.identity.v1"

	private static func query(_ name: String) -> [String: Any] {
		[
			kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
			kSecAttrAccount as String: name, kSecAttrSynchronizable as String: false,
		]
	}

	public static func load(_ name: String = "active") throws -> AccountExport? {
		var q = query(name)
		q[kSecReturnData as String] = true
		q[kSecMatchLimit as String] = kSecMatchLimitOne
		var item: CFTypeRef?
		let result = SecItemCopyMatching(q as CFDictionary, &item)
		if result == errSecItemNotFound {
			return nil
		}
		guard result == errSecSuccess, let data = item as? Data else { throw VaultError.status(result) }
		return try Wire.decoder().decode(AccountExport.self, from: data)
	}

	public static func save(_ identity: AccountExport, name: String = "active") throws {
		let data = try Wire.encoder().encode(identity)
		let attrs: [String: Any] = [
			kSecValueData as String: data,
			kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
		]
		let update = SecItemUpdate(query(name) as CFDictionary, attrs as CFDictionary)
		if update == errSecItemNotFound {
			var q = query(name)
			attrs.forEach { q[$0.key] = $0.value }
			let result = SecItemAdd(q as CFDictionary, nil)
			guard result == errSecSuccess else { throw VaultError.status(result) }
		} else if update != errSecSuccess {
			throw VaultError.status(update)
		}
	}

	public static func generate(server: String, username: String, accountID: UUID? = nil) throws -> AccountExport {
		guard Limits.validUsername(username) else {
			throw APIError("invalid_username", "Use 3–30 lowercase letters, digits, or underscores.")
		}
		return AccountExport(
			server: try Wire.origin(server), username: username, accountID: accountID,
			privateKey: Curve25519.Signing.PrivateKey().rawRepresentation)
	}

	public static func removeAll() throws {
		var q = query("active")
		q.removeValue(forKey: kSecAttrAccount as String)
		let result = SecItemDelete(q as CFDictionary)
		guard result == errSecSuccess || result == errSecItemNotFound else {
			throw VaultError.status(result)
		}
	}

	public static func publicKey(_ identity: AccountExport) throws -> Data {
		try Curve25519.Signing.PrivateKey(rawRepresentation: identity.privateKey).publicKey.rawRepresentation
	}

	public enum VaultError: Error, LocalizedError {
		case status(OSStatus)

		public var errorDescription: String? {
			"Unable to access the account in Keychain. Unlock the device and try again."
		}
	}
}
