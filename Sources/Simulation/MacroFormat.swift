/// Blackmagic's macro file format, for the common steps: switching, transitions and their rates, upstream and downstream keys,
/// fade to black, aux outputs, SuperSource boxes, media players, classic and Fairlight audio levels, running another macro,
/// pauses and user waits. A file is steps back to back, each a length (UInt16, counting the whole step), an operation id
/// (UInt16), then the operation's fields, all little-endian. Ids, sizes and field offsets were read from ATEM Software Control's macro operation
/// classes and checked against the steps it shows when it saves a switcher's settings. Each step maps to the protocol command
/// that does the same thing (layouts from Sofie atem-connection). Steps of any other kind are skipped and reported as
/// unsupported, the way a switcher reports operations it can't run.
enum MacroFormat {
	typealias Step = Macros.Step

	/// The steps a macro file holds, and whether any were skipped.
	static func decode(_ bytes: [UInt8], protocolVersion: UInt32) -> (steps: [Step], unsupported: Bool) {
		var (steps, unsupported, at) = ([Step](), false, 0)
		while at + 4 <= bytes.count {
			let length = int(bytes, at, 2)
			guard length >= 4, at + length <= bytes.count else { return (steps, true) }
			let op = Array(bytes[at ..< at + length])
			at += length
			if let step = step(op, protocolVersion: protocolVersion) { steps.append(step) } else { unsupported = true }
		}
		return (steps, unsupported || at != bytes.count)
	}

	/// A macro file of the steps, and whether any were left out.
	static func encode(_ steps: [Step], protocolVersion: UInt32) -> (bytes: [UInt8], unsupported: Bool) {
		var (bytes, unsupported) = ([UInt8](), false)
		for step in steps {
			let ops = self.ops(step, protocolVersion: protocolVersion)
			if ops.isEmpty { unsupported = true }
			for (id, fields) in ops { bytes += le(4 + fields.count, 2) + le(id, 2) + fields }
		}
		return (bytes, unsupported)
	}

	// MARK: Steps from operations

	private static func step(_ op: [UInt8], protocolVersion: UInt32) -> Step? {
		func u8(_ at: Int) -> UInt8 { UInt8(truncatingIfNeeded: int(op, at, 1)) }
		func u16(_ at: Int) -> Int { int(op, at, 2) }
		/// A Fairlight gain: dB × 65536 in a macro, dB × 100 in the protocol.
		func gain(_ at: Int) -> [UInt8] { be(Int((Double(int(op, at, 4, signed: true)) * 100 / 65536).rounded()), 4) }
		/// Fairlight input source commands (CFSP): mask (UInt16), input (UInt16), -, source (Int64) at 8, then the fields.
		func fairlight(_ mask: Int, _ field: (at: Int, bytes: [UInt8])) -> (String, [UInt8]) {
			var data = be(mask, 2) + be(u16(4), 2) + [0, 0, 0, 0] + Array(op[8 ..< 16]).reversed() + [UInt8](repeating: 0, count: 32)
			data.replaceSubrange(field.at ..< field.at + field.bytes.count, with: field.bytes)
			return ("CFSP", data)
		}
		guard op.count >= 4 + size(int(op, 2, 2)) else { return nil }
		let command: (String, [UInt8])
		switch int(op, 2, 2) {
		case 0x02: command = ("CPgI", [u8(4), 0] + be(u16(6), 2))
		case 0x03: command = ("CPvI", [u8(4), 0] + be(u16(6), 2))
		case 0x04: command = ("DCut", [u8(4), 0, 0, 0])
		case 0x05: command = ("DAut", [u8(4), 0, 0, 0])
		case 0x06: return .userWait
		case 0x07: return .pause(frames: int(op, 4, 4))
		case 0x08: command = ("MAct", be(u16(4), 2) + [0, 0])
		case 0x1f: command = ("CAuS", [1, u8(4)] + be(u16(6), 2))
		case 0x25: command = ("CKeC", [u8(4), u8(5)] + be(u16(6), 2))
		case 0x26: command = ("CKeF", [u8(4), u8(5)] + be(u16(6), 2))
		case 0x27: command = ("CKOn", [u8(4), u8(5), u8(6), 0])
		case 0x28: command = ("CKTp", [1, u8(4), u8(5), u8(6), 0, 0, 0, 0])
		case 0x3a: command = ("CTDv", [0, 1, u8(4), rate(u16(6))] + [UInt8](repeating: 0, count: 16))
		case 0x7c: command = ("CTWp", [0, 1, u8(4), rate(u16(6))] + [UInt8](repeating: 0, count: 16))
		case 0x83: command = ("CTTp", [1, u8(4), u8(5), 0])
		case 0x87: command = ("CTMx", [u8(4), rate(u16(6)), 0, 0])
		case 0x88: command = ("CTDp", [1, u8(4), rate(u16(6)), 0, 0, 0, 0, 0])
		case 0x96: command = ("CDsF", [u8(4), 0] + be(u16(6), 2))
		case 0x97: command = ("CDsC", [u8(4), 0] + be(u16(6), 2))
		case 0x98: command = ("CDsR", [u8(4), rate(u16(6)), 0, 0])
		case 0x99: command = ("DDsA", protocolVersion >= newDownstreamAuto ? [0, u8(4), 0, 0] : [u8(4), 0, 0, 0])
		case 0x9a: command = ("CDsL", [u8(4), u8(5), 0, 0])
		case 0x9b: command = ("CDsT", [u8(4), u8(5), 0, 0])
		case 0xa5: command = ("FtbC", [1, u8(4), rate(u16(6)), 0])
		case 0xa7: command = ("FtbA", [u8(4), 0, 0, 0])
		// SuperSource 1's boxes: CSBP mask (UInt16), SuperSource, box, enabled, -, source (UInt16) …
		case 0xbc: command = ("CSBP", [0, 1, 0, u8(4), u8(5), 0, 0, 0] + [UInt8](repeating: 0, count: 16))
		case 0xbd: command = ("CSBP", [0, 2, 0, u8(4), 0, 0] + be(u16(6), 2) + [UInt8](repeating: 0, count: 16))
		case 0xc6: command = ("CAMI", [1, 0] + be(u16(4), 2) + [u8(6), 0, 0, 0, 0, 0, 0, 0])
		case 0xc7: command = ("CAMI", [2, 0] + be(u16(4), 2) + [0, 0] + be(u16(6), 2) + [0, 0, 0, 0])
		case 0xc9: command = ("CAMM", [1, 0] + be(u16(4), 2) + [0, 0, 0, 0])
		// Media players: MPSS mask, player, source type (1 still, 2 clip), still, clip; SCPS mask, player, playing, loop,
		// at beginning.
		case 0x49: command = ("MPSS", [1, u8(4), 2, 0, 0, 0, 0, 0])
		case 0xe1: command = ("MPSS", [1, u8(4), 1, 0, 0, 0, 0, 0])
		case 0xda: command = ("MPSS", [2, u8(4), 0, u8(6), 0, 0, 0, 0])
		case 0xdb: command = ("MPSS", [4, u8(4), 0, 0, u8(6), 0, 0, 0])
		case 0xdc: command = ("SCPS", [4, u8(4), 0, 0, 1, 0, 0, 0])
		case 0xde: command = ("SCPS", [1, u8(4), 1, 0, 0, 0, 0, 0])
		case 0xdf: command = ("SCPS", [1, u8(4), 0, 0, 0, 0, 0, 0])
		case 0xe0: command = ("SCPS", [2, u8(4), 0, u8(6), 0, 0, 0, 0])
		case 0xec: command = ("SCPS", [5, u8(4), 1, 0, 1, 0, 0, 0])
		case 0x147: command = fairlight(0x02, (20, gain(16)))
		case 0x14a: command = fairlight(0x100, (44, [u8(16)]))
		case 0x14b: command = fairlight(0x80, (40, gain(16)))
		case 0x16b: command = ("CFMP", [8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0] + gain(4) + [0, 0, 0, 0])
		default: return nil
		}
		return .command(command.0, command.1)
	}

	/// Field bytes after the header, as ATEM Software Control creates each operation.
	private static func size(_ id: Int) -> Int {
		switch id {
		case 0x06: 0
		case 0x147, 0x14a, 0x14b: 16
		default: 4
		}
	}

	/// Rates are frames, UInt16 in a macro but a byte in the protocol.
	private static func rate(_ frames: Int) -> UInt8 { UInt8(min(frames, 0xff)) }

	// MARK: Operations from steps

	private static func ops(_ step: Step, protocolVersion: UInt32) -> [(Int, [UInt8])] {
		let title: String, data: [UInt8]
		switch step {
		case .userWait: return [(0x06, [])]
		case let .pause(frames): return [(0x07, le(frames, 4))]
		case let .command(name, bytes): (title, data) = (name, bytes + [UInt8](repeating: 0, count: 48))
		}
		func be16(_ at: Int) -> [UInt8] { le(int(data, at, 2, bigEndian: true), 2) }
		func gain(_ at: Int) -> [UInt8] { le(Int((Double(int(data, at, 4, signed: true, bigEndian: true)) * 65536 / 100).rounded()), 4) }
		func mask(_ bit: Int, _ size: Int = 1) -> Bool { int(data, 0, size, bigEndian: true) & bit != 0 }
		var ops = [(Int, [UInt8])]()
		func add(_ when: Bool, _ id: Int, _ fields: [UInt8]) { if when { ops.append((id, fields)) } }
		switch title {
		case "CPgI": add(true, 0x02, [data[0], 0] + be16(2))
		case "CPvI": add(true, 0x03, [data[0], 0] + be16(2))
		case "DCut": add(true, 0x04, [data[0], 0, 0, 0])
		case "DAut": add(true, 0x05, [data[0], 0, 0, 0])
		case "CAuS": add(mask(1), 0x1f, le(Int(data[1]), 2) + be16(2))
		case "CKeC": add(true, 0x25, [data[0], data[1]] + be16(2))
		case "CKeF": add(true, 0x26, [data[0], data[1]] + be16(2))
		case "CKOn": add(true, 0x27, [data[0], data[1], data[2], 0])
		case "CKTp": add(mask(1), 0x28, [data[1], data[2], data[3], 0])
		case "CTDv": add(mask(1, 2), 0x3a, [data[2], 0] + le(Int(data[3]), 2))
		case "CTWp": add(mask(1, 2), 0x7c, [data[2], 0] + le(Int(data[3]), 2))
		case "CTTp": add(mask(1), 0x83, [data[1], data[2], 0, 0])
		case "CTMx": add(true, 0x87, [data[0], 0] + le(Int(data[1]), 2))
		case "CTDp": add(mask(1), 0x88, [data[1], 0] + le(Int(data[2]), 2))
		case "CDsF": add(true, 0x96, [data[0], 0] + be16(2))
		case "CDsC": add(true, 0x97, [data[0], 0] + be16(2))
		case "CDsR": add(true, 0x98, [data[0], 0] + le(Int(data[1]), 2))
		case "DDsA": add(true, 0x99, [protocolVersion >= newDownstreamAuto ? data[1] : data[0], 0, 0, 0])
		case "CDsL": add(true, 0x9a, [data[0], data[1], 0, 0])
		case "CDsT": add(true, 0x9b, [data[0], data[1], 0, 0])
		case "FtbC": add(true, 0xa5, [data[1], 0] + le(Int(data[2]), 2))
		case "FtbA": add(true, 0xa7, [data[0], 0, 0, 0])
		case "CSBP" where data[2] == 0:
			add(mask(1, 2), 0xbc, [data[3], data[4], 0, 0])
			add(mask(2, 2), 0xbd, [data[3], 0] + be16(6))
		case "CAMI":
			add(mask(1), 0xc6, be16(2) + [data[4], 0])
			add(mask(2), 0xc7, be16(2) + be16(6))
		case "CAMM": add(mask(1), 0xc9, be16(2) + [0, 0])
		case "MPSS":
			let player = le(Int(data[1]), 2)
			add(mask(1) && data[2] == 1, 0xe1, player + [0, 0])
			add(mask(1) && data[2] == 2, 0x49, player + [0, 0])
			add(mask(2), 0xda, player + le(Int(data[3]), 2))
			add(mask(4), 0xdb, player + le(Int(data[4]), 2))
		case "SCPS":
			let player = le(Int(data[1]), 2)
			let fromBeginning = mask(1) && data[2] != 0 && mask(4) && data[4] != 0
			add(fromBeginning, 0xec, player + [0, 0])
			add(!fromBeginning && mask(4) && data[4] != 0, 0xdc, player + [0, 0])
			add(!fromBeginning && mask(1), data[2] != 0 ? 0xde : 0xdf, player + [0, 0])
			add(mask(2), 0xe0, player + [data[3], 0])
		case "CFSP":
			// input (UInt16), 2 bytes of padding, source (Int64), then the field.
			let head = be16(2) + [0, 0] + data[8 ..< 16].reversed()
			add(mask(0x02, 2), 0x147, head + gain(20))
			add(mask(0x100, 2), 0x14a, head + [data[44], 0, 0, 0])
			add(mask(0x80, 2), 0x14b, head + gain(40))
		case "CFMP": add(mask(8), 0x16b, gain(12))
		default: break
		}
		return ops
	}

	// MARK: Bytes

	/// From protocol 2.29, DDsA carries a flag byte before the keyer.
	private static let newDownstreamAuto: UInt32 = 0x0002_001d

	private static func int(_ bytes: [UInt8], _ at: Int, _ count: Int, signed: Bool = false, bigEndian: Bool = false) -> Int {
		var value = 0
		for i in 0 ..< count {
			let byte = at + (bigEndian ? i : count - 1 - i)
			value = value << 8 | (byte < bytes.count ? Int(bytes[byte]) : 0)
		}
		return signed && count < 8 && value >= 1 << (count * 8 - 1) ? value - 1 << (count * 8) : value
	}

	private static func le(_ value: Int, _ count: Int) -> [UInt8] { (0 ..< count).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) } }
	private static func be(_ value: Int, _ count: Int) -> [UInt8] { le(value, count).reversed() }
}
