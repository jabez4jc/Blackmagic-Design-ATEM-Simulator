//
//  UDPEndpoint.swift
//  Atem
//

import NIO

/// A UDP socket bound to `port` on every interface, driving a ``HandlerWithTimer`` on `eventLoop`.
///
/// A NIO datagram channel, except on Windows: SwiftNIO's Windows sockets treat "would block" as an error and close
/// (apple/swift-nio#3708), so there it's a Winsock socket read on a thread of its own (``WinsockUDP``).
final class UDPEndpoint {
	let eventLoop: EventLoop
	/// Succeeds once the socket is bound.
	let started: EventLoopFuture<Void>
	/// Completes when the socket closes; fails if it closed on an error.
	let closed: EventLoopFuture<Void>
	private let close: () -> EventLoopFuture<Void>

	init(port: Int, eventLoop: EventLoop, handler: HandlerWithTimer) {
		self.eventLoop = eventLoop
		if UDPStats.enabled { handler.stats = UDPStats(name: port == 0 ? "controller" : "port \(port)") }
		#if os(Windows)
		let closedPromise = eventLoop.makePromise(of: Void.self)
		closed = closedPromise.futureResult
		do {
			let socket = try WinsockUDP(port: UInt16(port), eventLoop: eventLoop, received: { bytes, address, readAt in
				let start = UDPStats.now()
				handler.received(bytes, from: address)
				handler.stats?.received(handling: UDPStats.now() - start, waited: start - readAt)
			}, closed: { error in
				handler.stop()
				if let error { closedPromise.fail(error) } else { closedPromise.succeed(()) }
			})
			eventLoop.execute {
				handler.start(Datagrams(eventLoop: eventLoop, send: { bytes, address in
					if let error = socket.send(bytes, to: address) { handler.writeFailed(error) }
					handler.stats?.countSent()
				}, flush: {}))
			}
			started = eventLoop.makeSucceededVoidFuture()
			close = { eventLoop.submit { socket.close() }.flatMap { closedPromise.futureResult } }
		} catch {
			started = eventLoop.makeFailedFuture(error)
			closedPromise.fail(error)
			close = { closedPromise.futureResult }
		}
		#else
		let channel = DatagramBootstrap(group: eventLoop)
			.channelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
			.channelInitializer { $0.pipeline.addHandler(handler) }
			.bind(to: try! SocketAddress(ipAddress: "0.0.0.0", port: port))
		started = channel.map { _ in }
		closed = channel.flatMap { $0.closeFuture }
		close = { channel.flatMap { $0.close() } }
		#endif
	}

	/// Closes the socket; the future completes once it's closed.
	@discardableResult
	func shutDown() -> EventLoopFuture<Void> { close() }
}
