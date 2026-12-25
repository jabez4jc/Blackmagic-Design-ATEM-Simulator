import Foundation
import NIOCore
import NIOPosix
import NIOHTTP1

/// Serves the switcher's outputs to web browsers on TCP port 9910 (the switcher protocol is UDP 9910): a page that
/// draws any multiview, program, preview or aux the way the app does, from the switcher's picture as JSON, and the
/// uploaded stills and clip frames. Works wherever the simulator does, so it's the multiview on Linux and Windows.
///
/// A page that's open also does the simulator's media work where there's no app to do it: it plays video and image
/// files given to inputs, renders program for still capture and measures the colour under a chroma key's sample box.
///
/// Routes: `/` the page, `/viewer.js` its drawing code, `/picture` the picture, `/still/<slot>` and
/// `/clip/<clip>/<frame>` an image: width and height (UInt32, big endian) then RGBA, straight alpha. `/input/<input>`
/// an input's file (byte ranges, for video). POST `/capture/<id>` program as RGBA at the model's frame size, and
/// `/sample/<id>` a sampled colour as JSON `[red, green, blue]` (0 … 1), answering the picture's `requests`.
public final class WebViewer {
	public static let port = 9910
	private var model: SwitcherModel
	/// Where there's no app window, the control page's owner (see `SimulatorControl`): `/control` and `/api/…`.
	weak var control: SimulatorControl?
	private let lock = NSLock()
	private var picture = SwitcherPicture()
	private var stills = [UInt16: Image]()
	private var clips = [Int: [UInt16: Image]]()
	/// Goes up with every still, clip frame or input file stored, so the page knows to fetch it again.
	private var version = 0
	private var inputs = [UInt16: (url: URL, version: Int)]()
	/// When a page last asked for the picture, by `ProcessInfo.systemUptime`.
	private var lastPoll = -Double.infinity
	private var nextRequest = 0
	private var captures = [Int: (Data?) -> Void]()
	private var samples = [Int: (fill: UInt16, box: SwitcherPicture.Sample, done: ((red: Double, green: Double, blue: Double)?) -> Void)]()
	#if os(Windows)
	private var server: WinsockHTTPServer?
	#else
	private var channel: Channel?
	/// Open connections, closed with the server: browsers keep theirs open, and would go on talking to a stopped one.
	private var connections = [ObjectIdentifier: Channel]()
	#endif

	struct Image { var version: Int, bytes: [UInt8] }
	/// Where a request's body goes: kept in memory, written to a file as it arrives (input uploads), or ignored, with
	/// the answer already decided.
	enum Body { case memory, file(URL), refused(Response) }
	struct Response {
		var status: HTTPResponseStatus, type: String, body: [UInt8], headers = [(String, String)]()
	}

	public init(model: SwitcherModel) { self.model = model }

	/// Starts serving on every network interface.
	public func start() throws {
		#if os(Windows)
		// SwiftNIO's Windows sockets fail on "would block" (apple/swift-nio#3708), so there it's a server of our own.
		server = try WinsockHTTPServer(port: UInt16(Self.port), receive: { [unowned self] in receive($0, peer: $1) },
		                               respond: { [unowned self] in respond(to: $0, body: $1, peer: $2, file: $3) })
		#else
		let bootstrap = ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
			.serverChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
			.childChannelInitializer { [weak self] channel in
				guard let self else { return channel.close() }
				let id = ObjectIdentifier(channel)
				lock.withLock { self.connections[id] = channel }
				channel.closeFuture.whenComplete { [weak self] _ in self?.lock.withLock { _ = self?.connections.removeValue(forKey: id) } }
				return channel.pipeline.configureHTTPServerPipeline().flatMap { channel.pipeline.addHandler(Handler(viewer: self)) }
			}
		channel = try bootstrap.bind(host: "0.0.0.0", port: Self.port).wait()
		#endif
	}

	public func stop() {
		#if os(Windows)
		server?.stop()
		server = nil
		#else
		try? channel?.close().wait()
		channel = nil
		for connection in lock.withLock({ connections.values }) { try? connection.close().wait() }
		#endif
	}

	/// The headers to send with `response`.
	static func headers(for response: Response, keepAlive: Bool) -> [(String, String)] {
		[("Content-Type", response.type), ("Content-Length", "\(response.body.count)"), ("Cache-Control", "no-store")]
			+ response.headers + (keepAlive ? [] : [("Connection", "close")])
	}

	var modelName: String { lock.withLock { model.name } }

	/// The source names in the picture, long ones, by source ID.
	var sourceNames: [UInt16: String] { lock.withLock { picture.names.mapValues(\.long) } }

	/// Starts over as `model`: no picture, stills or clips until the new switcher sends them.
	func reset(model: SwitcherModel) {
		lock.withLock {
			self.model = model
			picture = SwitcherPicture()
			stills = [:]
			clips = [:]
			version += 1
		}
	}

	/// What the switcher shows now; call with every picture the simulator makes.
	public func show(_ picture: SwitcherPicture) {
		lock.withLock { self.picture = picture }
	}

	/// An uploaded still or clip frame, or a cleared slot or clip. Kept at most 960 pixels wide (clip frames 640): enough
	/// for a browser window, and a stinger's frames stay a manageable download.
	public func store(_ still: Still) {
		let image = still.isCleared ? nil : Self.encode(still, maxWidth: still.clip == nil ? 960 : 640)
		lock.withLock {
			version += 1
			let image = image.map { Image(version: version, bytes: $0) }
			if let clip = still.clip {
				if let image { clips[clip, default: [:]][still.slot] = image } else { clips[clip] = nil }
			} else {
				stills[still.slot] = image
			}
		}
	}

	/// Video or image files the page shows on inputs (by source ID) instead of their test pictures.
	public func setInputs(_ files: [UInt16: URL]) {
		lock.withLock {
			for (input, url) in files where inputs[input]?.url != url {
				version += 1
				inputs[input] = (url, version)
			}
			for input in inputs.keys where files[input] == nil { inputs[input] = nil }
		}
	}

	/// Asks an open page to render program; `done` gets RGBA at the model's frame size, or nil when no page has asked for
	/// the picture in the last 2 seconds or none answers within 3. `done` may be called on any thread.
	public func capture(_ done: @escaping (Data?) -> Void) {
		guard let id = request({ captures[$0] = done }) else { return done(nil) }
		DispatchQueue.global().asyncAfter(deadline: .now() + 3) { [weak self] in
			if let done = self?.lock.withLock({ self?.captures.removeValue(forKey: id) }) { done(nil) }
		}
	}

	/// Asks an open page for the average colour of `fill` under `box`, as `capture` does.
	public func sample(_ fill: UInt16, in box: SwitcherPicture.Sample, _ done: @escaping ((red: Double, green: Double, blue: Double)?) -> Void) {
		guard let id = request({ samples[$0] = (fill, box, done) }) else { return done(nil) }
		DispatchQueue.global().asyncAfter(deadline: .now() + 3) { [weak self] in
			if let pending = self?.lock.withLock({ self?.samples.removeValue(forKey: id) }) { pending.done(nil) }
		}
	}

	/// A new request ID, kept by `keep`, or nil when no page is open.
	private func request(_ keep: (Int) -> Void) -> Int? {
		lock.withLock {
			guard ProcessInfo.processInfo.systemUptime - lastPoll < 2 else { return nil }
			nextRequest += 1
			keep(nextRequest)
			return nextRequest
		}
	}

	/// Width and height (UInt32, big endian), then RGBA shrunk to `maxWidth` by taking the nearest pixel.
	static func encode(_ still: Still, maxWidth: Int) -> [UInt8] {
		let (width, height) = (still.width, still.height)
		let w = min(width, maxWidth), h = max(1, height * w / max(1, width))
		var bytes = [UInt8]()
		bytes.reserveCapacity(8 + w * h * 4)
		for value in [w, h] { bytes += [UInt8(value >> 24 & 0xff), UInt8(value >> 16 & 0xff), UInt8(value >> 8 & 0xff), UInt8(value & 0xff)] }
		still.rgba.withUnsafeBytes { (rgba: UnsafeRawBufferPointer) in
			guard rgba.count >= width * height * 4 else { return }
			for y in 0 ..< h {
				let row = y * height / h * width
				for x in 0 ..< w {
					let at = (row + x * width / w) * 4
					bytes.append(rgba[at]); bytes.append(rgba[at + 1]); bytes.append(rgba[at + 2]); bytes.append(rgba[at + 3])
				}
			}
		}
		return bytes
	}

	/// Where a request's body should go, from its head, before the body arrives.
	func receive(_ head: HTTPRequestHead, peer: String?) -> Body {
		head.uri.hasPrefix("/api/") ? control?.receive(head, peer: peer) ?? .memory : .memory
	}

	/// The answer to a request from `peer` (its IP address). `file` holds the body when `receive` said so.
	func respond(to head: HTTPRequestHead, body: [UInt8], peer: String? = "127.0.0.1", file: URL? = nil) -> Response {
		let parts = head.uri.split(separator: "?").first.map { $0.split(separator: "/").map(String.init) } ?? []
		if parts.first == "api" {
			guard let control else { return Self.notFound }
			return control.respond(to: head, body: body, peer: peer, file: file)
		}
		if head.method == .GET, parts == ["control"], control != nil {
			let (status, type, body) = Self.page("control", "html", type: "text/html; charset=utf-8")
			return Response(status: status, type: type, body: body)
		}
		if head.method == .POST {
			guard parts.count == 2, let id = Int(parts[1]) else { return Self.notFound }
			switch parts[0] {
			case "capture":
				let (width, height) = lock.withLock { picture.frameSize }
				guard body.count == width * height * 4 else { return Response(status: .badRequest, type: "text/plain", body: Array("Wrong size".utf8)) }
				guard let done = lock.withLock({ captures.removeValue(forKey: id) }) else { return Self.notFound }
				done(Data(body))
			case "sample":
				guard let colour = (try? JSONSerialization.jsonObject(with: Data(body))) as? [Double], colour.count == 3 else {
					return Response(status: .badRequest, type: "text/plain", body: Array("Wrong colour".utf8))
				}
				guard let pending = lock.withLock({ samples.removeValue(forKey: id) }) else { return Self.notFound }
				pending.done((colour[0], colour[1], colour[2]))
			default: return Self.notFound
			}
			return Response(status: .noContent, type: "text/plain", body: [])
		}
		guard head.method == .GET else { return Response(status: .methodNotAllowed, type: "text/plain", body: []) }
		if parts.first == "input", parts.count == 2, let input = UInt16(parts[1]), let file = lock.withLock({ inputs[input] }) {
			return Self.file(file.url, range: head.headers.first(name: "Range"))
		}
		let (status, type, body) = respond(to: head.uri)
		return Response(status: status, type: type, body: body)
	}

	/// The answer to a GET of `path`: status, content type and body.
	func respond(to path: String) -> (HTTPResponseStatus, String, [UInt8]) {
		let parts = path.split(separator: "?").first.map { $0.split(separator: "/").map(String.init) } ?? []
		switch parts.first {
		case nil: return Self.page("index", "html", type: "text/html; charset=utf-8")
		case "viewer.js": return Self.page("viewer", "js", type: "text/javascript; charset=utf-8")
		case "picture":
			let (picture, model) = lock.withLock { (self.picture, self.model) }
			var object = picture.json
			object["model"] = model.name
			object["frameSize"] = [picture.frameSize.width, picture.frameSize.height]
			object["control"] = control != nil
			lock.withLock {
				// The control page reads the picture too (`?control`), but can't render captures or samples.
				if !path.hasSuffix("?control") { lastPoll = ProcessInfo.processInfo.systemUptime }
				object["stills"] = Dictionary(uniqueKeysWithValues: stills.map { ("\($0.key)", $0.value.version) })
				object["clips"] = Dictionary(uniqueKeysWithValues: clips.map { clip, frames in
					("\(clip)", Dictionary(uniqueKeysWithValues: frames.map { ("\($0.key)", $0.value.version) }))
				})
				object["inputs"] = Dictionary(uniqueKeysWithValues: inputs.map { input, file in
					("\(input)", ["kind": Self.isImage(file.url) ? "image" : "video", "version": file.version] as [String: Any])
				})
				object["requests"] = [
					"captures": Array(captures.keys),
					"samples": samples.map { id, sample in
						["id": id, "fill": Int(sample.fill), "box": ["x": sample.box.x, "y": sample.box.y, "size": sample.box.size]] as [String: Any]
					},
				]
			}
			do {
				return (.ok, "application/json", [UInt8](try JSONSerialization.data(withJSONObject: object)))
			} catch {
				return (.internalServerError, "text/plain", Array("The picture couldn't be encoded: \(error)".utf8))
			}
		case "still" where parts.count == 2:
			if let slot = UInt16(parts[1]), let image = lock.withLock({ stills[slot] }) { return (.ok, "application/octet-stream", image.bytes) }
		case "clip" where parts.count == 3:
			if let clip = Int(parts[1]), let frame = UInt16(parts[2]), let image = lock.withLock({ clips[clip]?[frame] }) {
				return (.ok, "application/octet-stream", image.bytes)
			}
		default: break
		}
		return (.notFound, "text/plain", Array("Not found".utf8))
	}

	private static let notFound = Response(status: .notFound, type: "text/plain", body: Array("Not found".utf8))

	private static func page(_ name: String, _ ext: String, type: String) -> (HTTPResponseStatus, String, [UInt8]) {
		guard let url = SwitcherModel.resources.url(forResource: name, withExtension: ext, subdirectory: "Web"),
		      let data = try? Data(contentsOf: url) else { return (.notFound, "text/plain", Array("Not found".utf8)) }
		return (.ok, type, [UInt8](data))
	}

	static func isImage(_ url: URL) -> Bool { ["png", "jpg", "jpeg", "gif", "webp", "bmp"].contains(url.pathExtension.lowercased()) }

	/// Part of a file: what `range` (`bytes=start-end`, end optional) asks for, at most 4 MB of it, or its start.
	/// Browsers fetch video in ranges, and Safari won't play it without them.
	static func file(_ url: URL, range: String?) -> Response {
		guard let handle = try? FileHandle(forReadingFrom: url) else { return notFound }
		defer { try? handle.close() }
		let size = (try? handle.seekToEnd()).map(Int.init) ?? 0
		var start = 0, end = size - 1
		if let range, range.hasPrefix("bytes=") {
			let bounds = range.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false)
			start = bounds.first.flatMap { Int($0) } ?? 0
			if bounds.count > 1, let last = Int(bounds[1]) { end = min(last, size - 1) }
		}
		end = min(end, start + 4 * 1024 * 1024 - 1)
		guard start >= 0, start < size || size == 0, end >= start || size == 0 else {
			return Response(status: .init(statusCode: 416), type: "text/plain", body: [], headers: [("Content-Range", "bytes */\(size)")])
		}
		try? handle.seek(toOffset: UInt64(start))
		let body = size == 0 ? [] : [UInt8]((try? handle.read(upToCount: end - start + 1)) ?? Data())
		let types = ["mp4": "video/mp4", "m4v": "video/mp4", "mov": "video/quicktime", "webm": "video/webm", "png": "image/png",
		             "jpg": "image/jpeg", "jpeg": "image/jpeg", "gif": "image/gif", "webp": "image/webp", "bmp": "image/bmp"]
		let type = types[url.pathExtension.lowercased()] ?? "application/octet-stream"
		let partial = range != nil
		return Response(status: partial ? .partialContent : .ok, type: type, body: body,
		                headers: [("Accept-Ranges", "bytes")] + (partial ? [("Content-Range", "bytes \(start)-\(start + body.count - 1)/\(size)")] : []))
	}

	/// Answers each request in turn, keeping the connection open when the browser asks to.
	private final class Handler: ChannelInboundHandler {
		typealias InboundIn = HTTPServerRequestPart
		typealias OutboundOut = HTTPServerResponsePart
		/// The largest body taken: a 8K program capture.
		static let maxBody = 7680 * 4320 * 4
		let viewer: WebViewer
		var head: HTTPRequestHead?
		var body = [UInt8]()
		/// Where this request's body goes (see `WebViewer.receive`), and the file being written for `.file`.
		var destination = Body.memory
		var upload: FileHandle?

		init(viewer: WebViewer) { self.viewer = viewer }

		func channelRead(context: ChannelHandlerContext, data: NIOAny) {
			switch unwrapInboundIn(data) {
			case .head(let head):
				self.head = head
				body.removeAll(keepingCapacity: false)
				// ponytail: uploads are written on the event loop; fine for one person dropping files on a page.
				destination = viewer.receive(head, peer: context.remoteAddress?.ipAddress)
				if case .file(let url) = destination {
					FileManager.default.createFile(atPath: url.path, contents: nil)
					upload = try? FileHandle(forWritingTo: url)
					if upload == nil { destination = .refused(Response(status: .internalServerError, type: "text/plain", body: Array("Can't write the file".utf8))) }
				}
			case .body(var buffer):
				switch destination {
				case .memory: if body.count + buffer.readableBytes <= Self.maxBody { body += buffer.readBytes(length: buffer.readableBytes) ?? [] }
				case .file: try? upload?.write(contentsOf: buffer.readBytes(length: buffer.readableBytes) ?? [])
				case .refused: break
				}
			case .end:
				guard let head else { return }
				let response: Response
				switch destination {
				case .memory: response = viewer.respond(to: head, body: body, peer: context.remoteAddress?.ipAddress)
				case .file(let url):
					try? upload?.close()
					upload = nil
					response = viewer.respond(to: head, body: [], peer: context.remoteAddress?.ipAddress, file: url)
				case .refused(let refusal): response = refusal
				}
				body.removeAll(keepingCapacity: false)
				destination = .memory
				let headers = HTTPHeaders(WebViewer.headers(for: response, keepAlive: head.isKeepAlive))
				context.write(wrapOutboundOut(.head(HTTPResponseHead(version: head.version, status: response.status, headers: headers))), promise: nil)
				context.write(wrapOutboundOut(.body(.byteBuffer(context.channel.allocator.buffer(bytes: response.body)))), promise: nil)
				let keepAlive = head.isKeepAlive
				context.writeAndFlush(wrapOutboundOut(.end(nil))).whenComplete { _ in
					if !keepAlive { context.close(promise: nil) }
				}
				self.head = nil
			}
		}
	}
}

// MARK: JSON

/// The picture as JSON objects with the same field names, for the page's port of the painter. Dictionaries keyed by
/// number get string keys.
extension SwitcherPicture {
	var json: [String: Any] {
		func keyed<V>(_ values: [Int: V], _ transform: (V) -> Any) -> [String: Any] {
			Dictionary(uniqueKeysWithValues: values.map { ("\($0.key)", transform($0.value)) })
		}
		return [
			"multiviews": multiviews.map { multiview in
				[
					"id": multiview.id,
					"windows": multiview.windowRects(in: CGSize(width: 1, height: 1)).map { window, rect in
						["window": window, "source": Int(multiview.windows[window]), "rect": [rect.minX, rect.minY, rect.width, rect.height].map { Double($0) }] as [String: Any]
					},
				] as [String: Any]
			},
			"names": Dictionary(uniqueKeysWithValues: names.map { ("\($0.key)", [$0.value.long, $0.value.short]) }),
			"program": keyed(program) { Int($0) },
			"preview": keyed(preview) { Int($0) },
			"transitions": keyed(transitions) { $0.json },
			"fadeToBlack": keyed(fadeToBlack) { $0 },
			"aux": Dictionary(uniqueKeysWithValues: aux.map { ("\($0.key)", Int($0.value)) }),
			"previewTransition": previewTransition.sorted(),
			"onProgram": onProgram.map { Int($0) },
			"onPreview": onPreview.map { Int($0) },
			"cleanFeedKeys": (1 ... 4).map { downstreamKeys(inCleanFeed: $0) },
			"mediaPlayerStills": keyed(mediaPlayerStills) { $0 },
			"mediaPlayerClips": keyed(mediaPlayerClips) { ["clip": $0.clip, "playing": $0.playing, "frame": $0.frame] },
			"colours": keyed(colours) { [$0.hue, $0.saturation, $0.luma] },
			"overlays": keyed(overlays) { keyed($0) { ["label": $0.label, "border": $0.border] } },
			"keys": keyed(keys) { $0.map(\.json) },
			"nextKeys": keyed(nextKeys) { Int($0) },
			"downstreamKeys": downstreamKeys.map { key -> [String: Any] in
				var object: [String: Any] = ["fill": Int(key.fill), "cut": Int(key.cut), "amount": key.amount, "onPreview": key.onPreview, "luma": key.luma.json]
				object["mask"] = key.mask?.json
				return object
			},
			"superSources": keyed(superSources) { source -> [String: Any] in
				var object: [String: Any] = ["art": Int(source.art), "artCut": Int(source.artCut), "artInFront": source.artInFront, "artKey": source.artKey.json]
				object["boxes"] = source.boxes.map { box -> [String: Any] in
					var object: [String: Any] = ["source": Int(box.source), "x": box.x, "y": box.y, "size": box.size]
					object["crop"] = box.crop?.json
					object["border"] = box.border?.json
					return object
				}
				return object
			},
		]
	}
}

extension SwitcherPicture.Key {
	var json: [String: Any] {
		var object: [String: Any] = ["type": Int(type), "fill": Int(fill), "cut": Int(cut), "onAir": onAir, "x": x, "y": y,
		                             "width": width, "height": height, "luma": luma.json, "previewed": previewed]
		object["pattern"] = pattern?.json
		object["mask"] = mask?.json
		object["crop"] = crop?.json
		object["border"] = border?.json
		object["chroma"] = chroma?.json
		object["sample"] = sample.map { ["x": $0.x, "y": $0.y, "size": $0.size] }
		return object
	}
}

extension SwitcherPicture.Mask {
	var json: [String: Any] { ["top": top, "bottom": bottom, "left": left, "right": right] }
}

extension SwitcherPicture.Crop {
	var json: [String: Any] { ["top": top, "bottom": bottom, "left": left, "right": right] }
}

extension SwitcherPicture.Border {
	var json: [String: Any] { ["outer": [outer.sides, outer.ends], "inner": inner.json, "hue": hue, "saturation": saturation, "luma": luma, "opacity": opacity] }
}

extension SwitcherPicture.LumaKey {
	var json: [String: Any] { ["preMultiplied": preMultiplied, "clip": clip, "gain": gain, "invert": invert] }
}

extension SwitcherPicture.Pattern {
	var json: [String: Any] {
		["style": Int(style), "size": size, "symmetry": symmetry, "softness": softness, "x": x, "y": y, "invert": invert]
	}
}

extension SwitcherPicture.Transition {
	var json: [String: Any] {
		[
			"position": position, "style": Int(style), "selection": Int(selection), "previewOnly": previewOnly, "dip": Int(dip),
			"wipe": wipe.json, "border": border, "borderSource": Int(borderSource), "effect": Int(effect),
			"graphic": ["fill": Int(graphic.fill), "cut": Int(graphic.cut), "keyed": graphic.keyed], "graphicKey": graphicKey.json,
			"reverse": reverse,
			"stinger": ["player": stinger.player, "preroll": stinger.preroll, "duration": stinger.duration, "trigger": stinger.trigger,
			            "mixRate": stinger.mixRate], "stingerKey": stingerKey.json,
		]
	}
}

extension ChromaKey {
	var json: [String: Any] {
		["cb": cb, "cr": cr, "foreground": foreground, "background": background, "edge": edge, "spill": spill, "flare": flare,
		 "brightness": brightness, "contrast": contrast, "saturation": saturation, "red": red, "green": green, "blue": blue]
	}
}
