/// Blackmagic's macro file format, for the common steps: switching, transitions, keys, downstream keys, fade to black, aux
/// outputs, classic audio, pauses and user waits. A file is steps back to back, each a length (UInt16, counting the whole step),
/// an operation id (UInt16), then the operation's fields, all little-endian. Ids and field offsets were read from ATEM Software
/// Control's macro operation classes. Each step maps to the protocol command that does the same thing (layouts from Sofie
/// atem-connection). Steps of any other kind are skipped and reported as unsupported, the way a switcher reports operations
/// it can't run.
enum MacroFormat {
	typealias Step = Macros.Step

	/// The steps a macro file holds, and whether any were skipped.
	static func decode(_ bytes: [UInt8], protocolVersion: UInt32) -> (steps: [Step], unsupported: Bool) {
		var (steps, unsupported, at) = ([Step](), false, 0)
		while at + 4 <= bytes.count {
			let length = Int(le(bytes, at))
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
			for (id, fields) in ops { bytes += leBytes(4 + fields.count) + leBytes(id) + fields }
		}
		return (bytes, unsupported)
	}

	// MARK: Steps from operations

	private static func step(_ op: [UInt8], protocolVersion: UInt32) -> Step? {
		func byte(_ at: Int) -> UInt8 { at < op.count ? op[at] : 0 }
		func be(_ at: Int) -> [UInt8] { let v = le(op, at); return [UInt8(v >> 8), UInt8(v & 0xff)] }
		let command: (String, [UInt8])
		switch le(op, 2) {
		case 0x02: command = ("CPgI", [byte(4), 0] + be(6))
		case 0x03: command = ("CPvI", [byte(4), 0] + be(6))
		case 0x04: command = ("DCut", [byte(4), 0, 0, 0])
		case 0x05: command = ("DAut", [byte(4), 0, 0, 0])
		case 0x06: return .userWait
		case 0x07: return .pause(frames: Int(le(op, 4)) | Int(le(op, 6)) << 16)
		case 0x1f: command = ("CAuS", [1, UInt8(le(op, 4) & 0xff)] + be(6))
		case 0x27: command = ("CKOn", [byte(4), byte(5), byte(6), 0])
		case 0x83: command = ("CTTp", [1, byte(4), byte(5), 0])
		case 0x87: command = ("CTMx", [byte(4), UInt8(min(le(op, 6), 0xff)), 0, 0])
		case 0x99: command = ("DDsA", protocolVersion >= newDownstreamAuto ? [0, byte(4), 0, 0] : [byte(4), 0, 0, 0])
		case 0x9a: command = ("CDsL", [byte(4), byte(5), 0, 0])
		case 0xa7: command = ("FtbA", [byte(4), 0, 0, 0])
		case 0xc6: command = ("CAMI", [1, 0] + be(4) + [byte(6), 0, 0, 0, 0, 0, 0, 0])
		case 0xc7: command = ("CAMI", [2, 0] + be(4) + [0, 0] + be(6) + [0, 0, 0, 0])
		case 0xc9: command = ("CAMM", [1, 0] + be(4) + [0, 0, 0, 0])
		default: return nil
		}
		return .command(command.0, command.1)
	}

	// MARK: Operations from steps

	private static func ops(_ step: Step, protocolVersion: UInt32) -> [(UInt16, [UInt8])] {
		let title: String, data: [UInt8]
		switch step {
		case .userWait: return [(0x06, [])]
		case let .pause(frames): return [(0x07, leBytes(frames & 0xffff) + leBytes(frames >> 16 & 0xffff))]
		case let .command(name, bytes): (title, data) = (name, bytes + [UInt8](repeating: 0, count: 12))
		}
		func source(_ at: Int) -> [UInt8] { leBytes(Int(data[at]) << 8 | Int(data[at + 1])) }
		switch title {
		case "CPgI": return [(0x02, [data[0], 0] + source(2))]
		case "CPvI": return [(0x03, [data[0], 0] + source(2))]
		case "DCut": return [(0x04, [data[0], 0, 0, 0])]
		case "DAut": return [(0x05, [data[0], 0, 0, 0])]
		case "CAuS" where data[0] & 1 != 0: return [(0x1f, leBytes(Int(data[1])) + source(2))]
		case "CKOn": return [(0x27, [data[0], data[1], data[2], 0])]
		case "CTTp" where data[0] & 1 != 0: return [(0x83, [data[1], data[2], 0, 0])]
		case "CTMx": return [(0x87, [data[0], 0] + leBytes(Int(data[1])))]
		case "DDsA": return [(0x99, [protocolVersion >= newDownstreamAuto ? data[1] : data[0], 0, 0, 0])]
		case "CDsL": return [(0x9a, [data[0], data[1], 0, 0])]
		case "FtbA": return [(0xa7, [data[0], 0, 0, 0])]
		case "CAMI":
			var ops = [(UInt16, [UInt8])]()
			if data[0] & 1 != 0 { ops.append((0xc6, source(2) + [data[4], 0])) }
			if data[0] & 2 != 0 { ops.append((0xc7, source(2) + source(6))) }
			return ops
		case "CAMM" where data[0] & 1 != 0: return [(0xc9, source(2) + [0, 0])]
		default: return []
		}
	}

	// MARK: Bytes

	/// From protocol 2.29, DDsA carries a flag byte before the keyer.
	private static let newDownstreamAuto: UInt32 = 0x0002_001d

	private static func le(_ bytes: [UInt8], _ at: Int) -> Int {
		(at < bytes.count ? Int(bytes[at]) : 0) | (at + 1 < bytes.count ? Int(bytes[at + 1]) << 8 : 0)
	}

	private static func leBytes(_ value: Int) -> [UInt8] { [UInt8(value & 0xff), UInt8(value >> 8 & 0xff)] }
	private static func leBytes(_ value: UInt16) -> [UInt8] { leBytes(Int(value)) }
}
