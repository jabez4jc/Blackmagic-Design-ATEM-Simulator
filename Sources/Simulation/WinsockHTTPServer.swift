#if os(Windows)
import Foundation
import NIOCore
import NIOHTTP1
import WinSDK
import Atem

/// The browser view's HTTP/1.1 server on Windows, on blocking Winsock sockets: a thread accepts, and a thread per
/// connection reads requests (with a `Content-Length` body) and writes the answers, keeping the connection open when
/// the browser asks to. See ``WebViewer``.
final class WinsockHTTPServer {
	/// The largest request body taken: an 8K program capture.
	static let maxBody = 7680 * 4320 * 4
	private let listener: SOCKET
	private let lock = NSLock()
	private var clients = Set<SOCKET>()
	private var stopped = false

	typealias Receive = (_ head: HTTPRequestHead, _ peer: String?) -> WebViewer.Body
	typealias Respond = (_ head: HTTPRequestHead, _ body: [UInt8], _ peer: String?, _ file: URL?) -> WebViewer.Response

	/// - Parameters:
	///   - receive: where a request's body goes, from its head and the client's IP address.
	///   - respond: the answer, given the body (or the file it was written to).
	init(port: UInt16, receive: @escaping Receive, respond: @escaping Respond) throws {
		try WinsockError.startUp()
		let listener = WinSDK.socket(AF_INET, SOCK_STREAM, CInt(IPPROTO_TCP.rawValue))
		if listener == INVALID_SOCKET { throw WinsockError("socket") }
		self.listener = listener
		var address = sockaddr_in()
		address.sin_family = ADDRESS_FAMILY(AF_INET)
		address.sin_port = port.bigEndian
		let bound = withUnsafePointer(to: &address) {
			$0.withMemoryRebound(to: sockaddr.self, capacity: 1) { WinSDK.bind(listener, $0, Int32(MemoryLayout<sockaddr_in>.size)) }
		}
		if bound != 0 || listen(listener, SOMAXCONN) != 0 {
			let error = WinsockError(bound != 0 ? "bind" : "listen")
			closesocket(listener)
			throw error
		}
		let thread = Thread { [weak self] in
			while true {
				var from = sockaddr_in()
				var fromLength = Int32(MemoryLayout<sockaddr_in>.size)
				let client = withUnsafeMutablePointer(to: &from) {
					$0.withMemoryRebound(to: sockaddr.self, capacity: 1) { accept(listener, $0, &fromLength) }
				}
				guard client != INVALID_SOCKET else { return }  // stopped
				let peer = SocketAddress(from).ipAddress
				guard let self, self.lock.withLock({ self.stopped ? false : self.clients.insert(client).inserted }) else {
					closesocket(client)
					return
				}
				let connection = Thread { [weak self] in
					Self.serve(client, peer: peer, receive, respond)
					self?.lock.withLock { _ = self?.clients.remove(client) }
					closesocket(client)
				}
				connection.name = "HTTP connection"
				connection.start()
			}
		}
		thread.name = "HTTP \(port)"
		thread.start()
	}

	/// Stops listening and closes the open connections.
	func stop() {
		let open: Set<SOCKET> = lock.withLock {
			stopped = true
			return clients
		}
		closesocket(listener)
		for client in open { shutdown(client, SD_BOTH) }
	}

	private static func serve(_ client: SOCKET, peer: String?, _ receive: Receive, _ respond: Respond) {
		var buffer = [UInt8]()
		var chunk = [UInt8](repeating: 0, count: 65536)
		func read() -> Bool {
			let count = chunk.withUnsafeMutableBytes { recv(client, $0.baseAddress!.assumingMemoryBound(to: CChar.self), Int32($0.count), 0) }
			guard count > 0 else { return false }
			buffer += chunk[0..<Int(count)]
			return true
		}
		/// Hands the next `length` bytes of the connection to `take`, a piece at a time, leaving what follows in `buffer`.
		func consume(_ length: Int, _ take: (ArraySlice<UInt8>) -> Void) -> Bool {
			var left = length
			while left > 0 {
				if buffer.isEmpty { guard read() else { return false } }
				let piece = min(left, buffer.count)
				take(buffer[..<piece])
				buffer.removeFirst(piece)
				left -= piece
			}
			return true
		}
		let headerEnd = Array("\r\n\r\n".utf8)
		while true {
			var end: Int?
			while end == nil {
				end = buffer.count < 4 ? nil : (0...buffer.count - 4).first { buffer[$0..<$0 + 4].elementsEqual(headerEnd) }
				if end == nil { guard buffer.count < 65536, read() else { return } }
			}
			let lines = String(decoding: buffer[..<end!], as: UTF8.self).components(separatedBy: "\r\n")
			buffer.removeFirst(end! + 4)
			let request = lines[0].split(separator: " ")
			guard request.count == 3, request[2].hasPrefix("HTTP/1.") else { return }
			let headers = lines.dropFirst().compactMap { line -> (String, String)? in
				guard let colon = line.firstIndex(of: ":") else { return nil }
				return (String(line[..<colon]), line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces))
			}
			let head = HTTPRequestHead(version: .init(major: 1, minor: request[2] == "HTTP/1.0" ? 0 : 1),
			                           method: HTTPMethod(rawValue: String(request[0])), uri: String(request[1]), headers: HTTPHeaders(headers))
			guard let length = Int(headers.first { $0.0.lowercased() == "content-length" }?.1 ?? "0"), length >= 0 else { return }

			let response: WebViewer.Response
			switch receive(head, peer) {
			case .memory:
				guard length <= maxBody else { return }
				var body = [UInt8]()
				body.reserveCapacity(length)
				guard consume(length, { body += $0 }) else { return }
				response = respond(head, body, peer, nil)
			case .file(let url):
				FileManager.default.createFile(atPath: url.path, contents: nil)
				let file = try? FileHandle(forWritingTo: url)
				guard consume(length, { try? file?.write(contentsOf: $0) }) else {
					try? file?.close()
					try? FileManager.default.removeItem(at: url)
					return
				}
				try? file?.close()
				response = respond(head, [], peer, url)
			case .refused(let refusal):
				guard consume(length, { _ in }) else { return }
				response = refusal
			}
			var reply = "HTTP/1.1 \(response.status.code) \(response.status.reasonPhrase)\r\n"
			for (name, value) in WebViewer.headers(for: response, keepAlive: head.isKeepAlive) { reply += "\(name): \(value)\r\n" }
			guard send(Array((reply + "\r\n").utf8) + response.body, to: client), head.isKeepAlive else { return }
		}
	}

	private static func send(_ bytes: [UInt8], to client: SOCKET) -> Bool {
		var offset = 0
		while offset < bytes.count {
			let sent = bytes.withUnsafeBytes {
				WinSDK.send(client, $0.baseAddress!.advanced(by: offset).assumingMemoryBound(to: CChar.self), Int32(bytes.count - offset), 0)
			}
			guard sent > 0 else { return false }
			offset += Int(sent)
		}
		return true
	}
}
#endif
