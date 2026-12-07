import Foundation
import NIOCore
import NIOPosix
import NIOHTTP1
import SocialShared

/// Bounds buffered uploads across connections, rather than allowing every socket to allocate 64 MiB.
private final class Admission: @unchecked Sendable {
	private let lock = NSLock()
	private var requests = 0
	private var uploading = false
	private var stopping = false
	private var activeWork = 0

	func acquire(upload: Bool) -> Bool {
		lock.lock()
		defer { lock.unlock() }
		guard !stopping, requests < 32, !upload || !uploading else { return false }
		requests += 1
		if upload {
			uploading = true
		}
		return true
	}

	func startWork() -> Bool {
		lock.lock()
		defer { lock.unlock() }
		guard !stopping else { return false }
		activeWork += 1
		return true
	}

	func finishWork() {
		lock.lock()
		defer { lock.unlock() }
		activeWork -= 1
	}

	func beginShutdown() {
		lock.lock()
		defer { lock.unlock() }
		stopping = true
	}

	var working: Bool {
		lock.lock()
		defer { lock.unlock() }
		return activeWork > 0
	}

	func release(upload: Bool) {
		lock.lock()
		defer { lock.unlock() }
		requests -= 1
		if upload {
			uploading = false
		}
	}
}

private final class RequestHandler: ChannelInboundHandler, @unchecked Sendable {
	typealias InboundIn = HTTPServerRequestPart
	typealias OutboundOut = HTTPServerResponsePart
	private let router: Router
	private let admission: Admission
	private let uploadLimit: Int
	private var head: HTTPRequestHead?
	private var body = Data()
	private var admitted = false
	private var upload = false
	private var finished = false
	private var deadline: Scheduled<Void>?
	private var work: Task<Void, Never>?

	init(router: Router, admission: Admission, uploadLimit: Int) {
		self.router = router
		self.admission = admission
		self.uploadLimit = uploadLimit
	}

	func handlerAdded(context: ChannelHandlerContext) {
		let bound = NIOLoopBound(context, eventLoop: context.eventLoop)
		deadline = context.eventLoop.scheduleTask(in: .seconds(120)) { [weak self] in
			guard let self else { return }
			self.finishError(bound.value, status: 408, code: "timeout", message: "Request timed out.")
		}
	}

	func channelRead(context: ChannelHandlerContext, data: NIOAny) {
		guard !finished else { return }
		switch unwrapInboundIn(data) {
		case .head(let h):
			guard head == nil, h.uri.utf8.count <= 4_096, h.headers.count <= 64 else {
				finishError(context, status: 400, code: "invalid_request", message: "Invalid request.")
				return
			}
			upload = h.method == .POST && h.uri.split(separator: "?", maxSplits: 1).first == "/v1/uploads"
			guard admission.acquire(upload: upload) else {
				finishError(context, status: 429, code: "busy", message: "Server is busy. Please retry.")
				return
			}
			admitted = true
			head = h
			let limit = upload ? uploadLimit : 16_384
			let lengths = h.headers["content-length"]
			if lengths.count > 1 || (lengths.first.map { Int($0) == nil || Int($0)! < 0 || Int($0)! > limit } ?? false)
			{
				finishError(context, status: 413, code: "body_too_large", message: "Request body is too large.")
				return
			}
			// HTTP/1.1 connections serve one request and close; pipelined requests cannot reorder mutations.
			if h.headers.contains(name: "expect") {
				finishError(context, status: 417, code: "expectation_failed", message: "Send the body without Expect.")
				return
			}
		case .body(let buffer):
			guard head != nil, buffer.readableBytes <= (upload ? uploadLimit : 16_384) - body.count else {
				finishError(context, status: 413, code: "body_too_large", message: "Request body is too large.")
				return
			}
			body.append(contentsOf: buffer.readableBytesView)
		case .end:
			guard let head else { return }
			guard admission.startWork() else {
				finishError(context, status: 503, code: "shutting_down", message: "Server is shutting down.")
				return
			}
			finished = true
			let request = HTTPRequest(
				method: head.method.rawValue, target: head.uri,
				authorization: head.headers.first(name: "authorization"),
				contentType: head.headers.first(name: "content-type"), body: body)
			body = Data()
			let channel = context.channel, bound = NIOLoopBound(context, eventLoop: context.eventLoop)
			work = Task { [weak self, router, admission] in
				defer { admission.finishWork() }
				let response = await router.respond(request)
				// Hop back before touching the handler or its channel pipeline context.
				channel.eventLoop.execute { [weak self] in
					guard let self, channel.isActive else { return }
					self.write(response, context: bound.value)
				}
			}
		}
	}

	private func finishError(_ context: ChannelHandlerContext, status: Int, code: String, message: String) {
		guard !finished else {
			context.close(promise: nil)
			return
		}
		finished = true
		deadline?.cancel()
		body = Data()
		let response =
			(try? HTTPResponse.json(APIError(code, message), status: status))
			?? HTTPResponse(status: status, contentType: "application/json", body: Data())
		write(response, context: context)
	}

	private func write(_ response: HTTPResponse, context: ChannelHandlerContext) {
		deadline?.cancel()
		deadline = nil
		var headers = HTTPHeaders()
		headers.add(name: "content-type", value: response.contentType)
		headers.add(name: "content-length", value: String(response.body.count))
		headers.add(name: "connection", value: "close")
		headers.add(name: "cache-control", value: "no-store")
		headers.add(name: "x-content-type-options", value: "nosniff")
		let head = HTTPResponseHead(
			version: .http1_1, status: HTTPResponseStatus(statusCode: response.status), headers: headers)
		context.write(wrapOutboundOut(.head(head)), promise: nil)
		context.write(
			wrapOutboundOut(.body(.byteBuffer(context.channel.allocator.buffer(bytes: response.body)))), promise: nil)
		let channel = context.channel
		context.writeAndFlush(wrapOutboundOut(.end(nil))).whenComplete { _ in channel.close(promise: nil) }
	}

	func channelInactive(context: ChannelHandlerContext) {
		deadline?.cancel()
		work?.cancel()
		if admitted {
			admission.release(upload: upload)
			admitted = false
		}
		context.fireChannelInactive()
	}

	func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
		if let idle = event as? IdleStateHandler.IdleStateEvent, idle == .read {
			finishError(context, status: 408, code: "timeout", message: "Request timed out.")
		} else {
			context.fireUserInboundEventTriggered(event)
		}
	}

	func errorCaught(context: ChannelHandlerContext, error: Error) {
		finishError(context, status: 400, code: "invalid_request", message: "Malformed HTTP request.")
	}
}

public final class HTTPServer: Sendable {
	private let group: MultiThreadedEventLoopGroup
	private let channel: Channel
	private let admission: Admission

	private init(group: MultiThreadedEventLoopGroup, channel: Channel, admission: Admission) {
		self.group = group
		self.channel = channel
		self.admission = admission
	}

	public var port: Int? { channel.localAddress?.port }

	public static func start(
		router: Router, host: String = ServerDefaults.host, port: Int = ServerDefaults.port,
		uploadLimit: Int = Limits.uploadBytes
	) async throws -> HTTPServer {
		let group = MultiThreadedEventLoopGroup(numberOfThreads: 2), admission = Admission()
		var decoderLimits = NIOHTTPDecoderLimitConfiguration()
		decoderLimits.maxHeaderFieldSize = 4_096
		decoderLimits.maxHeaderListSize = 8_192
		decoderLimits.maxHeaderFieldCount = 64
		let limits = decoderLimits
		do {
			let channel = try await ServerBootstrap(group: group)
				.serverChannelOption(ChannelOptions.backlog, value: 128)
				.serverChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
				.childChannelOption(ChannelOptions.socketOption(.tcp_nodelay), value: 1)
				.childChannelInitializer { channel in
					channel.pipeline
						.configureHTTPServerPipeline(withErrorHandling: false, withDecoderLimitConfiguration: limits)
						.flatMapThrowing {
							try channel.pipeline.syncOperations.addHandler(IdleStateHandler(readTimeout: .seconds(30)))
							try channel.pipeline.syncOperations.addHandler(
								RequestHandler(router: router, admission: admission, uploadLimit: uploadLimit))
						}
				}
				.bind(host: host, port: port).get()
			return HTTPServer(group: group, channel: channel, admission: admission)
		} catch {
			try? await group.shutdownGracefully()
			throw error
		}
	}

	public func stop() async throws {
		admission.beginShutdown()
		try await channel.close().get()
		while admission.working {
			try await Task.sleep(for: .milliseconds(20))
		}
		// Shutting down the group drains scheduled work and closes accepted sockets.
		try await group.shutdownGracefully()
	}
}
