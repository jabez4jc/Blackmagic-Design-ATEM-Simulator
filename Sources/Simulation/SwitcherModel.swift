import Foundation

/// A switcher the simulator can pretend to be: the initial state a real switcher sent when ATEM Software Control connected,
/// replayed to every controller that connects.
///
/// Recordings come from Sofie atem-connection's test fixtures (MIT, see Recordings/LICENSE-atem-connection.txt):
/// one hex-encoded packet payload per line, ending with the init-complete (`InCm`) message. Inputs and outputs their owners
/// had renamed have their factory names back (Scripts/restore-default-names.py).
public struct SwitcherModel: Identifiable, Hashable {
	/// Product name the switcher reports (`_pin`), e.g. "ATEM Mini Pro".
	public let name: String
	/// Firmware the recording was made with, from the file name (e.g. "8.2").
	public let firmware: String
	/// Protocol version the simulator reports (`_ver`), e.g. "2.30".
	public let protocolVersion: String
	/// `protocolVersion` as major << 16 | minor, the form atem-connection's version checks use.
	let protocolNumber: UInt32
	public let initialState: [[UInt8]]
	/// Long names of the video sources (`InPr`), by source ID.
	public let sourceNames: [UInt16: String]

	public var id: String { name }
	public static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
	public func hash(into hasher: inout Hasher) { hasher.combine(id) }

	/// The recordings' resource bundle. An app bundle keeps it in Contents/Resources, where SwiftPM's own `Bundle.module`
	/// doesn't look (it checks beside the app, then a path in the build folder), so look there first.
	static let resources = Bundle.main.url(forResource: "AtemSimulator_Simulation", withExtension: "bundle").flatMap(Bundle.init(url:)) ?? Bundle.module

	public static let all: [SwitcherModel] = {
		// Paths rather than URLs: off Apple platforms `urls(forResourcesWithExtension:subdirectory:)` returns NSURLs.
		let urls = resources.paths(forResourcesOfType: "data", inDirectory: "Recordings").map(URL.init(fileURLWithPath:))
		return urls.compactMap { try? SwitcherModel(recording: $0) }.sorted { $0.name < $1.name }
	}()

	public static let defaultName = "ATEM Television Studio HD"

	/// Blackmagic Design's photo of the switcher, on its own website: the app shows it from there rather than including a copy,
	/// as no licence to do that was found. Nil for the Television Studio HD, whose pictures are no longer on the website.
	public var photo: URL? {
		// The Mini's page is gone too, but a smaller photo of it is still there.
		if name == "ATEM Mini" { return Self.picture("atemmini/product-grid/atem-mini.jpg") }
		return Self.pictures[name].flatMap { Self.picture("\($0.family)/techspecs/hero/\($0.file)-xl.jpg") }
	}
	/// Blackmagic Design's labelled drawing of the switcher's connectors and buttons, from the same place. Nil for the Mini
	/// and the Television Studio HD.
	public var portsDrawing: URL? {
		Self.pictures[name].flatMap { Self.picture("\($0.family)/techspecs/connections/\($0.file).png") }
	}
	private static func picture(_ path: String) -> URL? { URL(string: "https://images.blackmagicdesign.com/images/products/" + path) }
	private static let pictures: [String: (family: String, file: String)] = [
		"ATEM Mini Pro ISO": ("atemmini", "atem-mini-pro-iso"),
		"ATEM Mini Extreme": ("atemmini", "atem-mini-extreme"),
		"ATEM Mini Extreme ISO": ("atemmini", "atem-mini-extreme-iso"),
		"ATEM Mini Extreme ISO G2": ("atemmini", "atem-mini-extreme-iso-g2"),
		"ATEM SDI Extreme ISO": ("atemsdi", "atem-sdi-extreme-iso"),
		"ATEM Television Studio HD8": ("atemtelevisionstudio", "atem-television-studio-hd8"),
		"ATEM Television Studio 4K8": ("atemtelevisionstudio", "atem-television-studio-4k8"),
		"ATEM 1 M/E Production Studio 4K": ("atem", "atem-1me-production-studio-4k"),
		"ATEM 2 M/E Production Studio 4K": ("atem", "atem-2me-production-studio-4k"),
		"ATEM 4 M/E Broadcast Studio 4K": ("atem", "atem-4me-broadcast-studio-4k"),
		"ATEM 2 M/E Constellation HD": ("atemconstellation", "atem-2me-constellation-hd"),
		"ATEM 4 M/E Constellation 4K": ("atemconstellation", "atem-4me-constellation-4k"),
		"ATEM Constellation 8K": ("atemconstellation8k", "atem-constellation-8k"),
	]

	/// The video inputs' connectors as the switcher reports them (`InPr` 28: which it has, 1 SDI and 2 HDMI), such as
	/// "1–4 HDMI, 5–8 SDI".
	public var inputConnectors: String {
		var connectors = [Int: UInt8]()
		for command in Self.commands(in: initialState) where command.title == "InPr" && command.data.count >= 30 {
			let data = Array(initialState[command.packet][command.data])
			let input = Int(data[0]) << 8 | Int(data[1])
			if (1 ... 999).contains(input) { connectors[input] = data[29] }
		}
		var groups = [(inputs: ClosedRange<Int>, connectors: UInt8)]()
		for (input, connector) in connectors.sorted(by: { $0.key < $1.key }) {
			if let last = groups.last, last.connectors == connector, last.inputs.upperBound + 1 == input {
				groups[groups.count - 1].inputs = last.inputs.lowerBound ... input
			} else {
				groups.append((input ... input, connector))
			}
		}
		return groups.map { inputs, connectors -> String in
			let numbers = inputs.count == 1 ? "\(inputs.lowerBound)" : "\(inputs.lowerBound)–\(inputs.upperBound)"
			let names = (connectors & 2 != 0 ? ["HDMI"] : []) + (connectors & 1 != 0 ? ["SDI"] : [])
			return numbers + " " + names.joined(separator: " or ")
		}.joined(separator: ", ")
	}

	/// ATEM Software Control 11 rejects some recordings with "Your switcher requires a software update" unless the
	/// switcher reports a newer protocol. Found by trying versions against ATEM Software Control 11.0.2.
	static let protocolMinorOverrides = ["constellation-v8.2.3": 32]

	init(recording url: URL) throws {
		var packets = try String(contentsOf: url, encoding: .utf8)
			.split(whereSeparator: \.isNewline)
			.map { line in try Self.bytes(hex: line) }
		guard let product = Self.command("_pin", in: packets), let version = Self.command("_ver", in: packets), version.data.count >= 4 else {
			throw CocoaError(.fileReadCorruptFile, userInfo: [NSURLErrorKey: url])
		}
		let file = url.deletingPathExtension().lastPathComponent
		let v = version.data.lowerBound
		if let minor = Self.protocolMinorOverrides[file] {
			packets[version.packet][v + 2] = UInt8(minor >> 8)
			packets[version.packet][v + 3] = UInt8(minor & 0xff)
		}
		let reported = packets[version.packet][v ..< v + 4].map(UInt16.init)
		name = String(decoding: packets[product.packet][product.data].prefix(44).prefix { $0 != 0 }, as: UTF8.self)
		protocolVersion = "\(reported[0] << 8 | reported[1]).\(reported[2] << 8 | reported[3])"
		protocolNumber = UInt32(reported[0] << 8 | reported[1]) << 16 | UInt32(reported[2] << 8 | reported[3])
		firmware = file.components(separatedBy: "-v").last ?? "?"
		initialState = packets
		var names = [UInt16: String]()
		for command in Self.commands(in: packets) where command.title == "InPr" && command.data.count >= 22 {
			let data = packets[command.packet][command.data]
			let start = data.startIndex
			names[UInt16(data[start]) << 8 | UInt16(data[start + 1])] = String(decoding: data[start + 2 ..< start + 22].prefix { $0 != 0 }, as: UTF8.self)
		}
		sourceNames = names
	}

	/// Every command in the packets, in order. A command is: length (UInt16, includes this 8-byte header), 2 unused bytes, title (4 ASCII), data.
	static func commands(in packets: [[UInt8]]) -> [(title: String, packet: Int, data: Range<Int>)] {
		var found = [(title: String, packet: Int, data: Range<Int>)]()
		for (index, packet) in packets.enumerated() {
			var offset = 0
			while offset + 8 <= packet.count {
				let length = Int(packet[offset]) << 8 | Int(packet[offset + 1])
				guard length >= 8, offset + length <= packet.count else { break }
				found.append((String(decoding: packet[offset + 4 ..< offset + 8], as: UTF8.self), index, offset + 8 ..< offset + length))
				offset += length
			}
		}
		return found
	}

	/// The video resolution, from the recording's `VidM` video mode (atem-connection's `VideoMode` numbering). Defaults to 1080.
	public var frameSize: (width: Int, height: Int) {
		guard let vidM = Self.command("VidM", in: initialState) else { return (1920, 1080) }
		switch initialState[vidM.packet][vidM.data.lowerBound] {
		case 0, 2: return (640, 480)
		case 1, 3: return (720, 576)
		case 4, 5: return (1280, 720)
		case 14...19: return (3840, 2160)
		case 20...25: return (7680, 4320)
		default: return (1920, 1080)
		}
	}

	/// Whether the simulator's state store gives back this recording byte for byte before anything changes, as it must
	/// for controllers to get the same initial state a real switcher of this model sent.
	public var stateReplaysRecording: Bool {
		SwitcherState(recording: initialState, protocolVersion: protocolNumber).packets == initialState
	}

	/// Frames per second, from the recording's `VidM` video mode (atem-connection's `VideoMode` numbering). Defaults to 25.
	var frameRate: Double {
		guard let vidM = Self.command("VidM", in: initialState) else { return 25 }
		switch initialState[vidM.packet][vidM.data.lowerBound] {
		case 8, 14, 20: return 24000 / 1001
		case 9, 15, 21: return 24
		case 1, 3, 6, 10, 16, 22: return 25
		case 0, 2, 7, 11, 17, 23: return 30000 / 1001
		case 26: return 30
		case 4, 12, 18, 24: return 50
		case 5, 13, 19, 25: return 60000 / 1001
		case 27: return 60
		default: return 25
		}
	}

	static func command(_ title: String, in packets: [[UInt8]]) -> (packet: Int, data: Range<Int>)? {
		commands(in: packets).first { $0.title == title }.map { ($0.packet, $0.data) }
	}

	static func bytes<S: StringProtocol>(hex: S) throws -> [UInt8] {
		let digits = Array(hex.utf8)
		guard digits.count.isMultiple(of: 2) else { throw CocoaError(.fileReadCorruptFile) }
		return try stride(from: 0, to: digits.count, by: 2).map { i in
			guard let byte = UInt8(String(decoding: digits[i ..< i + 2], as: UTF8.self), radix: 16) else { throw CocoaError(.fileReadCorruptFile) }
			return byte
		}
	}
}
