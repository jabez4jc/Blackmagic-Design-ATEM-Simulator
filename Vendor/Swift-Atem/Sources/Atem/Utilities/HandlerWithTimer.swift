//
//  HandlerWithTimer.swift
//  Atem
//
//  Created by Damiaan on 20/05/18.
//

import NIO

/// Where a handler's datagrams go, and the event loop it runs on: a NIO channel, or a Winsock socket on Windows
/// (see ``UDPEndpoint``). Handlers send only through this, so they work over either.
struct Datagrams {
	let eventLoop: EventLoop
	let send: (_ bytes: [UInt8], _ to: SocketAddress) -> Void
	let flush: () -> Void
}

class HandlerWithTimer: ChannelInboundHandler {
	static let sendInterval = TimeAmount.milliseconds(30)

	typealias InboundIn = AddressedEnvelope<ByteBuffer>
	typealias OutboundOut = AddressedEnvelope<ByteBuffer>

	var nextKeepAliveTask: Scheduled<Void>?
	var active = false
	/// Set while active.
	private(set) var output: Datagrams?
	/// Set by ``UDPEndpoint`` when `ATEM_UDP_STATS` is.
	var stats: UDPStats?

	func channelActive(context: ChannelHandlerContext) {
		start(Datagrams(
			eventLoop: context.eventLoop,
			send: { [weak self] bytes, address in
				let envelope = AddressedEnvelope(remoteAddress: address, data: context.channel.allocator.buffer(bytes: bytes))
				context.write(NIOAny(envelope)).whenFailure { self?.writeFailed($0) }
				self?.stats?.countSent()
			},
			flush: { context.flush() }
		))
	}

	func channelRead(context: ChannelHandlerContext, data: NIOAny) {
		var envelope = unwrapInboundIn(data)
		let start = UDPStats.now()
		received(envelope.data.readBytes(length: envelope.data.readableBytes) ?? [], from: envelope.remoteAddress)
		stats?.received(handling: UDPStats.now() - start, waited: nil)
	}

	func errorCaught(context: ChannelHandlerContext, error: Error) {
		print("channel error:", error)
		context.fireErrorCaught(error)
	}

	func channelInactive(context: ChannelHandlerContext) {
		stop()
	}

	/// Starts sending through `output` every `sendInterval`. Call on its event loop.
	func start(_ output: Datagrams) {
		self.output = output
		active = true
		print("channel active")
		startLoop()
	}

	/// Stops sending. Call on the event loop.
	func stop() {
		nextKeepAliveTask?.cancel()
		active = false
		output = nil
		print("channel inactive")
	}

	final func startLoop() {
		guard active, let output else { return }
		let due = UDPStats.now() + Self.sendInterval.nanoseconds
		nextKeepAliveTask = output.eventLoop.scheduleTask(in: Self.sendInterval) { [weak self] in
			if let handler = self, let output = handler.output {
				let start = UDPStats.now()
				handler.executeTimerTask(output)
				handler.stats?.tick(lateness: start - due, duration: UDPStats.now() - start)
				handler.startLoop()
			}
		}
	}

	/// A datagram came in. Called on the event loop.
	func received(_ bytes: [UInt8], from address: SocketAddress) {}

	/// Sends what's due. Called on the event loop every `sendInterval`.
	func executeTimerTask(_ output: Datagrams) {}

	func writeFailed(_ error: Error) { print(error) }
}
