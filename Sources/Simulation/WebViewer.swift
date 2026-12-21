import Foundation
import NIOCore
import NIOPosix
import NIOHTTP1

/// Serves the switcher's outputs to web browsers on TCP port 9910 (the switcher protocol is UDP 9910): a page that
/// draws any multiview, program, preview or aux the way the app does, from the switcher's picture as JSON, and the
/// uploaded stills and clip frames. Works wherever the simulator does, so it's the multiview on Linux and Windows.
///
/// Routes: `/` the page, `/viewer.js` its drawing code, `/picture` the picture, `/still/<slot>` and
/// `/clip/<clip>/<frame>` an image: width and height (UInt32, big endian) then RGBA, straight alpha.
public final class WebViewer {
	public static let port = 9910
	private let model: SwitcherModel
	private let lock = NSLock()
	private var picture = SwitcherPicture()
	private var stills = [UInt16: Image]()
	private var clips = [Int: [UInt16: Image]]()
	/// Goes up with every still or clip frame stored, so the page knows to fetch it again.
	private var version = 0
	private var channel: Channel?

	struct Image { var version: Int, bytes: [UInt8] }

	public init(model: SwitcherModel) { self.model = model }

	/// Starts serving on every network interface.
	public func start() throws {
		let bootstrap = ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
			.serverChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
			.childChannelInitializer { channel in
				channel.pipeline.configureHTTPServerPipeline().flatMap { channel.pipeline.addHandler(Handler(viewer: self)) }
			}
		channel = try bootstrap.bind(host: "0.0.0.0", port: Self.port).wait()
	}

	public func stop() {
		try? channel?.close().wait()
		channel = nil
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

	/// The answer to a GET of `path`: status, content type and body.
	func respond(to path: String) -> (HTTPResponseStatus, String, [UInt8]) {
		let parts = path.split(separator: "?").first.map { $0.split(separator: "/").map(String.init) } ?? []
		switch parts.first {
		case nil: return Self.page("index", "html", type: "text/html; charset=utf-8")
		case "viewer.js": return Self.page("viewer", "js", type: "text/javascript; charset=utf-8")
		case "picture":
			let picture = lock.withLock { self.picture }
			var object = picture.json
			object["model"] = model.name
			object["frameSize"] = [model.frameSize.width, model.frameSize.height]
			lock.withLock {
				object["stills"] = Dictionary(uniqueKeysWithValues: stills.map { ("\($0.key)", $0.value.version) })
				object["clips"] = Dictionary(uniqueKeysWithValues: clips.map { clip, frames in
					("\(clip)", Dictionary(uniqueKeysWithValues: frames.map { ("\($0.key)", $0.value.version) }))
				})
			}
			let json = (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8)
			return (.ok, "application/json", [UInt8](json))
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

	private static func page(_ name: String, _ ext: String, type: String) -> (HTTPResponseStatus, String, [UInt8]) {
		guard let url = SwitcherModel.resources.url(forResource: name, withExtension: ext, subdirectory: "Web"),
		      let data = try? Data(contentsOf: url) else { return (.notFound, "text/plain", Array("Not found".utf8)) }
		return (.ok, type, [UInt8](data))
	}

	/// Answers each request in turn, keeping the connection open when the browser asks to.
	private final class Handler: ChannelInboundHandler {
		typealias InboundIn = HTTPServerRequestPart
		typealias OutboundOut = HTTPServerResponsePart
		let viewer: WebViewer
		var head: HTTPRequestHead?

		init(viewer: WebViewer) { self.viewer = viewer }

		func channelRead(context: ChannelHandlerContext, data: NIOAny) {
			switch unwrapInboundIn(data) {
			case .head(let head): self.head = head
			case .body: break
			case .end:
				guard let head else { return }
				let (status, type, body) = head.method == .GET ? viewer.respond(to: head.uri) : (.methodNotAllowed, "text/plain", [])
				var headers = HTTPHeaders([("Content-Type", type), ("Content-Length", "\(body.count)"), ("Cache-Control", "no-store")])
				if !head.isKeepAlive { headers.add(name: "Connection", value: "close") }
				context.write(wrapOutboundOut(.head(HTTPResponseHead(version: head.version, status: status, headers: headers))), promise: nil)
				context.write(wrapOutboundOut(.body(.byteBuffer(context.channel.allocator.buffer(bytes: body)))), promise: nil)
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
						["window": window, "source": Int(multiview.windows[window]), "rect": [rect.minX, rect.minY, rect.width, rect.height]] as [String: Any]
					},
				] as [String: Any]
			},
			"names": Dictionary(uniqueKeysWithValues: names.map { ("\($0.key)", [$0.value.long, $0.value.short]) }),
			"program": keyed(program) { Int($0) },
			"preview": keyed(preview) { Int($0) },
			"transitions": keyed(transitions) { $0.json },
			"fadeToBlack": keyed(fadeToBlack) { $0 },
			"aux": keyed(aux) { Int($0) },
			"mediaPlayerStills": keyed(mediaPlayerStills) { $0 },
			"mediaPlayerClips": keyed(mediaPlayerClips) { ["clip": $0.clip, "playing": $0.playing, "frame": $0.frame] },
			"colours": keyed(colours) { [$0.hue, $0.saturation, $0.luma] },
			"overlays": keyed(overlays) { keyed($0) { ["label": $0.label, "border": $0.border] } },
			"keys": keyed(keys) { $0.map(\.json) },
			"nextKeys": keyed(nextKeys) { Int($0) },
			"downstreamKeys": downstreamKeys.map { key -> [String: Any] in
				var object: [String: Any] = ["fill": Int(key.fill), "cut": Int(key.cut), "amount": key.amount, "luma": key.luma.json]
				object["mask"] = key.mask?.json
				return object
			},
			"superSources": keyed(superSources) { source -> [String: Any] in
				var object: [String: Any] = ["art": Int(source.art), "artCut": Int(source.artCut), "artInFront": source.artInFront, "artKey": source.artKey.json]
				object["boxes"] = source.boxes.map { box -> [String: Any] in
					var object: [String: Any] = ["source": Int(box.source), "x": box.x, "y": box.y, "size": box.size]
					object["crop"] = box.crop?.json
					return object
				}
				object["border"] = source.border?.json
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
	var json: [String: Any] { ["outer": outer, "inner": inner, "hue": hue, "saturation": saturation, "luma": luma, "opacity": opacity] }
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
			            "mixRate": stinger.mixRate],
		]
	}
}

extension ChromaKey {
	var json: [String: Any] {
		["cb": cb, "cr": cr, "foreground": foreground, "background": background, "edge": edge, "spill": spill, "flare": flare,
		 "brightness": brightness, "contrast": contrast, "saturation": saturation, "red": red, "green": green, "blue": blue]
	}
}
