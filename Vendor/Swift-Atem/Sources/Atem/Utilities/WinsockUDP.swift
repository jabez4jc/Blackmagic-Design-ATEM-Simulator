//
//  WinsockUDP.swift
//  Atem
//

#if os(Windows)
import Foundation
import NIOCore
import WinSDK

/// A failed Winsock call: which, and `WSAGetLastError()`.
public struct WinsockError: Error, CustomStringConvertible {
	public let call: String, code: Int32
	public init(_ call: String, code: Int32 = WSAGetLastError()) { self.call = call; self.code = code }
	public var description: String { "\(call) failed with Winsock error \(code)" }

	/// Starts Winsock 2.2 for this process (counted by Windows, so it's fine to call for every socket).
	public static func startUp() throws {
		var data = WSADATA()
		let result = WSAStartup(0x0202, &data)
		if result != 0 { throw WinsockError("WSAStartup", code: result) }
	}
}

/// A blocking UDP socket with a thread that reads it, handing datagrams to `eventLoop`. See ``UDPEndpoint``.
final class WinsockUDP: @unchecked Sendable {  // `closing` is only used on the event loop
	private let socket: SOCKET
	private let eventLoop: EventLoop
	/// Set on the event loop by `close()`, so the read thread's error on a closed socket isn't reported as one.
	private var closing = false

	/// - Parameters:
	///   - received: called on `eventLoop` with each datagram.
	///   - closed: called on `eventLoop` once the socket is closed, with an error if reading it failed.
	init(port: UInt16, eventLoop: EventLoop, received: @escaping ([UInt8], SocketAddress) -> Void, closed: @escaping (Error?) -> Void) throws {
		try WinsockError.startUp()
		let socket = WinSDK.socket(AF_INET, SOCK_DGRAM, CInt(IPPROTO_UDP.rawValue))
		if socket == INVALID_SOCKET { throw WinsockError("socket") }
		self.socket = socket
		self.eventLoop = eventLoop

		// Without this, a datagram to a port nobody listens on (a controller that went away) makes the next read fail.
		var off: DWORD = 0, returned: DWORD = 0
		let SIO_UDP_CONNRESET = DWORD(0x9800_000C)
		_ = WSAIoctl(socket, SIO_UDP_CONNRESET, &off, DWORD(MemoryLayout<DWORD>.size), nil, 0, &returned, nil, nil)

		// A switcher sends a new controller its whole state at once (~140 datagrams for a large model), and retries
		// all of it every 30 ms until acknowledged: Windows' default 64 KB receive buffer drops most of that.
		var bufferSize: Int32 = 8 << 20
		_ = withUnsafePointer(to: &bufferSize) {
			$0.withMemoryRebound(to: CChar.self, capacity: 4) { setsockopt(socket, SOL_SOCKET, SO_RCVBUF, $0, 4) }
		}

		var address = sockaddr_in()
		address.sin_family = ADDRESS_FAMILY(AF_INET)
		address.sin_port = port.bigEndian
		let bound = withUnsafePointer(to: &address) {
			$0.withMemoryRebound(to: sockaddr.self, capacity: 1) { WinSDK.bind(socket, $0, Int32(MemoryLayout<sockaddr_in>.size)) }
		}
		if bound != 0 {
			let error = WinsockError("bind")
			closesocket(socket)
			throw error
		}

		let inbox = Inbox()
		let thread = Thread { [eventLoop] in
			var buffer = [UInt8](repeating: 0, count: 65536)
			while true {
				var from = sockaddr_in()
				var fromLength = Int32(MemoryLayout<sockaddr_in>.size)
				let count = buffer.withUnsafeMutableBytes { bytes in
					withUnsafeMutablePointer(to: &from) {
						$0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
							recvfrom(socket, bytes.baseAddress!.assumingMemoryBound(to: CChar.self), Int32(bytes.count), 0, $0, &fromLength)
						}
					}
				}
				if count >= 0 {
					// Waking the event loop costs a round trip through a socket pair, so datagrams queue up and the
					// loop is woken only when the queue was empty: a switcher resending its state stays in step.
					let datagram = (Array(buffer[0..<Int(count)]), SocketAddress(from))
					let wake = inbox.withLock { inbox.datagrams.append(datagram); return inbox.datagrams.count == 1 }
					if wake {
						eventLoop.execute {
							let datagrams = inbox.withLock { defer { inbox.datagrams.removeAll() }; return inbox.datagrams }
							for (bytes, sender) in datagrams { received(bytes, sender) }
						}
					}
					continue
				}
				let code = WSAGetLastError()
				// A reset from an earlier send, or a datagram larger than the buffer: carry on.
				if code == WSAECONNRESET || code == WSAEMSGSIZE { continue }
				let error = WinsockError("recvfrom", code: code)
				eventLoop.execute { [weak self] in
					if let self, !self.closing {
						print("channel error:", error)
						self.closing = true
						closesocket(socket)
						closed(error)
					} else {
						closed(nil)
					}
				}
				return
			}
		}
		thread.name = "UDP \(port)"
		thread.start()
	}

	/// Datagrams read but not yet handed to the event loop.
	private final class Inbox: @unchecked Sendable {
		let lock = NSLock()
		var datagrams = [([UInt8], SocketAddress)]()
		func withLock<T>(_ body: () -> T) -> T { lock.withLock(body) }
	}

	/// Sends a datagram; returns the error if it couldn't. Call on the event loop.
	func send(_ bytes: [UInt8], to address: SocketAddress) -> Error? {
		let sent = bytes.withUnsafeBytes { bytes in
			address.withSockAddr { pointer, length in
				sendto(socket, bytes.baseAddress?.assumingMemoryBound(to: CChar.self), Int32(bytes.count), 0, pointer, Int32(length))
			}
		}
		return sent < 0 ? WinsockError("sendto") : nil
	}

	/// Closes the socket, which ends the read thread. Call on the event loop.
	func close() {
		guard !closing else { return }
		closing = true
		closesocket(socket)
	}
}
#endif
