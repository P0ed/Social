import Foundation
import CryptoKit
import SocialShared

public actor APIClient {
	public let identity: AccountExport
	private let network: URLSession
	private var session: Session?
	private var renewal: Task<Session, Error>?
	private var invalidated = false

	public init(identity: AccountExport, session: Session? = nil, network: URLSession? = nil) {
		self.identity = identity
		self.session = session
		self.network = network ?? URLSession(configuration: .ephemeral)
	}

	public func authenticate(operation: AuthOperation = .login) async throws -> Session {
		try checkActive()
		if let renewal {
			let value = try await renewal.value
			try checkActive()
			return value
		}
		let identity = self.identity, network = self.network
		let task = Task { try await Self.prove(identity: identity, operation: operation, network: network) }
		renewal = task
		do {
			let value = try await task.value
			try checkActive()
			session = value
			renewal = nil
			return value
		} catch {
			renewal = nil
			throw error
		}
	}

	private static func prove(identity: AccountExport, operation: AuthOperation, network: URLSession) async throws
		-> Session
	{
		let key = try Curve25519.Signing.PrivateKey(rawRepresentation: identity.privateKey)
		let challengeBody = ChallengeRequest(
			operation: operation, username: identity.username, publicKey: key.publicKey.rawRepresentation)
		let c: Challenge = try await raw(
			origin: identity.server, path: "/v1/auth/challenge", method: "POST",
			body: Wire.encoder().encode(challengeBody), network: network)
		guard c.server == identity.server else {
			throw APIError(
				"server_address_mismatch",
				"This server is configured for \(c.server). Use that exact server address and retry.")
		}
		guard c.username == identity.username, c.publicKey == key.publicKey.rawRepresentation,
			c.operation == operation, c.nonce.count == 32, c.expiresAt > Date(), c.expiresAt.timeIntervalSinceNow <= 61
		else {
			throw APIError("invalid_challenge", "The server returned an invalid authentication challenge.")
		}
		let proof = AuthProof(challengeID: c.id, signature: try key.signature(for: c.signingBytes()))
		let value: Session = try await raw(
			origin: identity.server, path: operation == .register ? "/v1/auth/register" : "/v1/auth/session",
			method: "POST", body: Wire.encoder().encode(proof), network: network)
		if let expected = identity.accountID, value.member.id != expected {
			throw APIError("account_mismatch", "This key authenticated a different account.")
		}
		guard value.member.username == identity.username else {
			throw APIError("account_mismatch", "Unexpected account returned by the server.")
		}
		return value
	}

	private func bearer() async throws -> String {
		try checkActive()
		if let session, session.expiresAt.timeIntervalSinceNow > 15 {
			return session.token
		}
		return try await authenticate().token
	}

	public func request<T: Decodable & Sendable>(
		_ path: String, method: String = "GET", body: Data? = nil, contentType: String = "application/json"
	) async throws -> T {
		let token = try await bearer()
		do {
			return try await Self.raw(
				origin: identity.server, path: path, method: method, body: body, contentType: contentType, token: token,
				network: network)
		} catch let e as APIError where e.code == "unauthorized" {
			// A restart drops all server sessions. Reauthenticate once, retaining the exact request for idempotent retry.
			if session?.token == token {
				session = nil
			}
			let fresh = try await bearer()
			return try await Self.raw(
				origin: identity.server, path: path, method: method, body: body, contentType: contentType, token: fresh,
				network: network)
		}
	}

	public func jpeg(_ path: String) async throws -> Data {
		let token = try await bearer()
		do {
			return try await Self.bytes(
				origin: identity.server, path: path, method: "GET", token: token, network: network)
		} catch let e as APIError where e.code == "unauthorized" {
			if session?.token == token {
				session = nil
			}
			return try await Self.bytes(
				origin: identity.server, path: path, method: "GET", token: bearer(), network: network)
		}
	}

	public func logout() async {
		if let session {
			let _: Empty? = try? await Self.raw(
				origin: identity.server, path: "/v1/auth/session", method: "DELETE", token: session.token,
				network: network)
		}
		session = nil
	}

	/// Discard credentials and cancel requests without requiring a connection to the server.
	public func invalidate() {
		invalidated = true
		renewal?.cancel()
		renewal = nil
		session = nil
		network.invalidateAndCancel()
	}

	private func checkActive() throws {
		guard !invalidated else { throw CancellationError() }
	}

	private static func raw<T: Decodable & Sendable>(
		origin: String, path: String, method: String, body: Data? = nil, contentType: String = "application/json",
		token: String? = nil, network: URLSession
	) async throws -> T {
		let data = try await bytes(
			origin: origin, path: path, method: method, body: body, contentType: contentType, token: token,
			network: network)
		return try Wire.decoder().decode(T.self, from: data)
	}

	private static func bytes(
		origin: String, path: String, method: String, body: Data? = nil, contentType: String = "application/json",
		token: String? = nil, network: URLSession
	) async throws -> Data {
		guard path.hasPrefix("/v1/"), !path.contains("#"), let url = URL(string: origin + path) else {
			throw FormatError.invalidServer
		}
		var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 120)
		request.httpMethod = method
		request.httpBody = body
		request.setValue(contentType, forHTTPHeaderField: "Content-Type")
		if let token {
			request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
		}
		let data: Data, response: URLResponse
		do {
			(data, response) = try await network.data(for: request)
		} catch let error as URLError where error.code == .cannotConnectToHost {
			let address = URLComponents(string: origin)
			let help: String
			if address?.scheme == "http", address?.port == nil {
				help = "This URL uses port 80. If the server is listening on port 8080, enter \(origin):8080."
			} else {
				help = "Check that the server is listening on this address and port and that Tailscale is connected."
			}
			throw APIError("connection_failed", "Could not connect to \(origin). \(help)")
		} catch let error as URLError
			where [
				URLError.secureConnectionFailed, .serverCertificateHasBadDate,
				.serverCertificateUntrusted, .serverCertificateHasUnknownRoot,
				.serverCertificateNotYetValid, .clientCertificateRejected,
				.clientCertificateRequired,
			]
			.contains(error.code)
		{
			let host = URLComponents(string: origin)?.host?.lowercased()
			let help: String
			if let host, ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host) {
				help =
					"For local testing on the server Mac or a simulator, enter the HTTP address printed by the server (usually http://127.0.0.1:8080). For another device, use the server's HTTP address."
			} else {
				help =
					"Use the server's HTTP address if HTTPS has not been configured. The address must match the server's configured origin."
			}
			throw APIError("tls_failed", "Could not establish a trusted HTTPS connection to \(origin). \(help)")
		}
		guard let http = response as? HTTPURLResponse else {
			throw APIError("invalid_response", "Invalid server response.")
		}
		guard (200...299).contains(http.statusCode) else {
			throw (try? Wire.decoder().decode(APIError.self, from: data))
				?? APIError("http_\(http.statusCode)", "The server returned HTTP \(http.statusCode).")
		}
		return data
	}
}
