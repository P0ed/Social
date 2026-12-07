import Foundation
import CryptoKit
import Security
import SocialShared

public actor Authentication {
	private let server: String
	private let database: SocialDatabase
	private var challenges: [UUID: Challenge] = [:]

	private struct Token {
		let user: UUID
		let expires: Date
	}

	private var tokens: [String: Token] = [:]

	public init(server: String, database: SocialDatabase) {
		self.server = server
		self.database = database
	}

	public func challenge(_ request: ChallengeRequest, now: Date = Date()) throws -> Challenge {
		challenges = challenges.filter { $0.value.expiresAt > now }
		guard Limits.validUsername(request.username), request.publicKey.count == 32 else {
			throw ServerFailure(
				400, "invalid_account", "Use 3–30 lowercase letters, digits, or underscores and a valid public key.")
		}
		guard challenges.count < 2_048 else {
			throw ServerFailure(429, "busy", "Too many authentication attempts. Try again shortly.")
		}
		let challenge = Challenge(
			id: UUID(), nonce: try Self.random(32), operation: request.operation, server: server,
			username: request.username, publicKey: request.publicKey,
			expiresAt: Date(timeIntervalSince1970: floor(now.timeIntervalSince1970 + 60)))
		challenges[challenge.id] = challenge
		return challenge
	}

	public func prove(_ proof: AuthProof, operation: AuthOperation, now: Date = Date()) async throws -> Session {
		// Remove before verification and before any suspension: failed proofs are single-use too.
		guard let c = challenges.removeValue(forKey: proof.challengeID), c.expiresAt > now, c.operation == operation,
			let key = try? Curve25519.Signing.PublicKey(rawRepresentation: c.publicKey),
			key.isValidSignature(proof.signature, for: try c.signingBytes())
		else {
			throw ServerFailure(401, "invalid_proof", "The authentication proof is invalid, expired, or already used.")
		}
		let member: Member
		if operation == .register {
			member = try await database.register(username: c.username, publicKey: c.publicKey, now: now)
		} else {
			member = try await database.login(username: c.username, publicKey: c.publicKey)
		}
		tokens = tokens.filter { $0.value.expires > now }
		guard tokens.count < 4_096 else { throw ServerFailure(429, "busy", "Too many active sessions.") }
		let value = try Self.random(32).base64EncodedString(), expiry = now.addingTimeInterval(3_600)
		tokens[value] = Token(user: member.id, expires: expiry)
		return Session(token: value, expiresAt: expiry, member: member)
	}

	public func authenticate(_ bearer: String?, now: Date = Date()) throws -> UUID {
		guard let bearer, bearer.hasPrefix("Bearer "), let token = tokens[String(bearer.dropFirst(7))],
			token.expires > now
		else {
			throw ServerFailure(401, "unauthorized", "Please authenticate again.")
		}
		return token.user
	}

	public func logout(_ bearer: String?) {
		if let bearer, bearer.hasPrefix("Bearer ") {
			tokens.removeValue(forKey: String(bearer.dropFirst(7)))
		}
	}

	private static func random(_ count: Int) throws -> Data {
		var bytes = [UInt8](repeating: 0, count: count)
		guard SecRandomCopyBytes(kSecRandomDefault, count, &bytes) == errSecSuccess else {
			throw ServerFailure(500, "random_failed", "Unable to create authentication credentials.")
		}
		return Data(bytes)
	}
}
