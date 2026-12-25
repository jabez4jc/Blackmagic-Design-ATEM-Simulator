import Atem
import NIOCore

/// A byte range in a message's data (the bytes after its title).
struct Slot {
	let offset: Int, size: Int
	init(_ offset: Int, _ size: Int) { (self.offset, self.size) = (offset, size) }
	var end: Int { offset + size }
}

/// An index field (mix effect, keyer, input …) at `set` in a settings command and at `state` in its state message.
struct Pair { let set: Int, state: Int, size: Int }

/// A field a settings command changes. `bit` is its mask value, or nil when the command has no mask for it.
struct Field { let bit: UInt64?, set: Slot, state: Slot }

/// A settings command and how it changes its state message, for the protocol versions in `protocols`.
/// The table is generated from Sofie atem-connection by Scripts/generate-commands.py (Generated/Commands.swift).
struct SettingCommand {
	let title: String, state: String
	let protocols: Range<UInt32>
	let mask: Slot?
	let index: [Pair]
	let fields: [Field]

	init(_ title: String, state: String, protocols: Range<UInt32>, mask: Slot?, index: [Pair], fields: [Field]) {
		(self.title, self.state, self.protocols, self.mask, self.index, self.fields) = (title, state, protocols, mask, index, fields)
	}
}

/// Every state message the switcher has, keyed by title and index fields, starting as the model's recording.
/// Settings commands and behaviours (cuts, transitions …) change it; new controllers get it as their initial state.
/// Only touched from the switcher's event loop.
final class SwitcherState {
	struct Key: Hashable {
		let title: String
		let index: [UInt64]
	}

	let protocolVersion: UInt32
	private let recording: [[UInt8]]
	private var messages = [Key: [UInt8]]()
	/// The messages as the recording has them, for resets.
	private var recorded = [Key: [UInt8]]()
	/// Messages that weren't in the recording, in the order they were first made.
	private var added = [Key]()
	/// Recorded messages removed since (a remote source …): left out for controllers that connect later.
	private var removed = Set<Key>()

	/// Titles whose index fields don't tell their recorded messages apart: these stay exactly as recorded.
	private var ambiguous = Set<String>()

	/// Whether one DVE serves every mix effect, instead of one each.
	let hasOneDVE: Bool

	/// The size of a picture and how long it lasts, in the video standard the switcher is set to (VidM: video mode).
	var frameSize: (width: Int, height: Int) { SwitcherModel.frameSize(videoMode: self["VidM"]?.first ?? 10) }
	var frameRate: Double { SwitcherModel.frameRate(videoMode: self["VidM"]?.first ?? 10) }
	var frame: TimeAmount { .nanoseconds(Int64(1_000_000_000 / frameRate)) }

	init(recording: [[UInt8]], protocolVersion: UInt32, hasOneDVE: Bool = false) {
		(self.recording, self.protocolVersion, self.hasOneDVE) = (recording, protocolVersion, hasOneDVE)
		for command in SwitcherModel.commands(in: recording) {
			let data = Array(recording[command.packet][command.data])
			guard let key = key(command.title, data) else { continue }
			if let earlier = messages[key], earlier != data, !Self.laterWins.contains(command.title) { ambiguous.insert(command.title) }
			messages[key] = data
		}
		messages = messages.filter { !ambiguous.contains($0.key.title) }
		recorded = messages
	}

	/// Puts back the recorded `slots` (the whole message when nil) of every message of `title` whose index starts with
	/// `prefix`, and returns the changed messages. Resets use it: the recording stands in for the switcher's defaults.
	func restore(_ title: String, prefix: [UInt64] = [], slots: [Slot]? = nil) -> [[UInt8]] {
		recorded.filter { $0.key.title == title && $0.key.index.starts(with: prefix) }
			.sorted { $0.key.index.lexicographicallyPrecedes($1.key.index) }
			.map { key, original in
				update(title, index: key.index, length: original.count) { message in
					for slot in slots ?? [Slot(0, original.count)] where slot.end <= min(message.count, original.count) {
						message.replaceSubrange(slot.offset ..< slot.end, with: original[slot.offset ..< slot.end])
					}
				}
			}
	}

	/// Index fields of state messages atem-connection doesn't describe, read from BMDSwitcherAPI: mix-minus outputs,
	/// talkback (mixer, and an input in it), loudness, the Fairlight talkback microphone gain and an M/E's tally config.
	static let handWrittenIndex: [String: [UInt32: [Slot]]] = [
		"MMOP": [0: [Slot(0, 1)]], "ATMP": [0: [Slot(0, 1)]], "TMIP": [0: [Slot(0, 1), Slot(2, 2)]],
		"LdPr": [0: []], "FMMT": [0: []], "TlMe": [0: [Slot(0, 1)]],
		"RMRD": [0: []], "SRSD": [0: []], "AiVM": [0: []], "ClrM": [0: []], "DTOE": [0: []], "SSCs": [0: []], "SSDC": [0: []], "SLow": [0: []], "SPtM": [0: []],
		"FEna": [0: []], "SAth": [0: []], "SRES": [0: []], "auSE": [0: [Slot(2, 2)]], "auSS": [0: [Slot(2, 2)]],
		"V3sl": [0: []], "SPZS": [0: []], "vsDp": [0: [Slot(0, 4)]], "vscp": [0: []],
		"CCst": [0: []], "FIEP": [0: [Slot(0, 2)]], "FI2P": [0: [Slot(0, 2)]], "FMAI": [0: [Slot(0, 1), Slot(2, 2)]],
		"KBfT": [0: [Slot(0, 1), Slot(1, 1), Slot(2, 1)]],
		"FMTl": [0: []], "AMTl": [0: []], "FASG": [0: [Slot(0, 2), Slot(8, 8)]],
		"FMAO": [0: [Slot(0, 1)]], "DHVm": [0: [Slot(0, 1)]], "MvVM": [0: [Slot(0, 1)]],
		"RXMS": [0: [Slot(0, 2)]], "RXSS": [0: [Slot(0, 2)]], "RXCP": [0: [Slot(0, 2)]], "RXCC": [0: [Slot(0, 2)]],
		"RXCS": [0: [Slot(0, 2), Slot(2, 2)]], "RILo": [0: [Slot(0, 4)]], "RIMs": [0: [Slot(0, 4)]], "RSDs": [0: []],
		"RSis": [0: []], "RSpr": [0: []], "RSca": [0: []], "MPAS": [0: [Slot(0, 1)]], "InMp": [0: [Slot(0, 2)]], "InVs": [0: [Slot(0, 2)]],
	]
	/// Titles recorded more than once whose copies differ only in uninitialised bytes past their fields: the later copy
	/// is what the switcher holds.
	static let laterWins: Set<String> = ["RSis"]
	static let index = generatedIndex.merging(handWrittenIndex) { generated, _ in generated }

	/// The index fields of a state message for this protocol version.
	func indexSlots(_ title: String) -> [Slot] {
		Self.index[title]?.filter { $0.key <= protocolVersion }.max { $0.key < $1.key }?.value ?? []
	}

	/// Nil for titles atem-connection doesn't describe: without their index fields, repeated messages would collide.
	func key(_ title: String, _ data: [UInt8]) -> Key? {
		guard Self.index[title] != nil, !ambiguous.contains(title) else { return nil }
		let slots = indexSlots(title)
		guard slots.allSatisfy({ $0.end <= data.count }) else { return nil }
		return Key(title: title, index: slots.map { data.integer(at: $0) })
	}

	subscript(title: String, index: UInt64...) -> [UInt8]? { self[title, index] }
	subscript(title: String, index: [UInt64]) -> [UInt8]? { messages[Key(title: title, index: index)] }

	/// All stored messages with this title, ordered by index.
	func all(_ title: String) -> [[UInt8]] {
		messages.filter { $0.key.title == title }.sorted { $0.key.index.lexicographicallyPrecedes($1.key.index) }.map(\.value)
	}

	/// Changes the stored message (or a new one of `length` zero bytes with the index written in) and returns it.
	@discardableResult
	func update(_ title: String, index: [UInt64], length: Int, _ change: (inout [UInt8]) -> Void) -> [UInt8] {
		let key = Key(title: title, index: index)
		var data: [UInt8]
		if let stored = messages[key] {
			data = stored
		} else {
			data = [UInt8](repeating: 0, count: max(length, indexSlots(title).map(\.end).max() ?? 0))
			for (slot, value) in zip(indexSlots(title), index) { data.write(value, at: slot) }
			if recorded[key] == nil { added.append(key) }
			removed.remove(key)
		}
		change(&data)
		messages[key] = data
		return data
	}

	/// Drops a message: it's no longer sent to controllers that connect later.
	func remove(_ title: String, index: [UInt64]) {
		let key = Key(title: title, index: index)
		messages[key] = nil
		added.removeAll { $0 == key }
		removed.insert(key)
	}

	/// Applies a settings command to its state message and returns the new message. Nil if the command is too short, or
	/// for something the switcher doesn't have (a fifth keyer, a clip on a Mini …): like a switcher, that's ignored.
	/// Blackmagic's software refuses to connect to a switcher with state its model can't have.
	func apply(_ command: SettingCommand, _ data: [UInt8]) -> [UInt8]? {
		let needed = ([command.mask].compactMap { $0 } + command.fields.map(\.set)).map(\.end).max() ?? 0
		guard data.count >= needed, command.index.allSatisfy({ $0.set + $0.size <= data.count }) else { return nil }
		let mask = command.mask.map { data.integer(at: $0) } ?? .max
		// The state's index, in its own order, from the command's index fields.
		var index = [UInt64]()
		for slot in indexSlots(command.state) {
			guard let pair = command.index.first(where: { $0.state == slot.offset }) else { return nil }
			index.append(data.integer(at: Slot(pair.set, pair.size)))
		}
		guard let stored = messages[Key(title: command.state, index: index)] else { return nil }
		return update(command.state, index: index, length: stored.count) { message in
			for field in command.fields where (field.bit.map { mask & $0 != 0 } ?? true) && field.state.end <= message.count {
				if field.set.size == field.state.size {
					message.replaceSubrange(field.state.offset ..< field.state.end, with: data[field.set.offset ..< field.set.end])
				} else {
					message.write(data.integer(at: field.set), at: field.state)
				}
			}
		}
	}

	/// The recording with every stored message in place of its recorded version, and new messages before `InCm`.
	/// A message whose length changed (a macro's name …) moves there too, so recorded packets never grow.
	var packets: [[UInt8]] { packets(keepingRecorded: []) }

	/// `packets`, but with messages of the `recorded` titles as the recording has them, and none of theirs added since.
	func packets(keepingRecorded recorded: Set<String>) -> [[UInt8]] {
		var packets = [[UInt8]](), moved = [[UInt8]]()
		for packet in recording {
			var rebuilt = [UInt8](), offset = 0
			while offset + 8 <= packet.count {
				let length = Int(packet[offset]) << 8 | Int(packet[offset + 1])
				guard length >= 8, offset + length <= packet.count else { break }
				let title = String(decoding: packet[offset + 4 ..< offset + 8], as: UTF8.self)
				let data = Array(packet[offset + 8 ..< offset + length])
				let stored = key(title, data)
				if !recorded.contains(title), let stored, removed.contains(stored) { offset += length; continue }
				let current = recorded.contains(title) ? data : stored.flatMap { messages[$0] } ?? data
				if current.count == data.count {
					rebuilt += packet[offset ..< offset + 8] + current
				} else {
					moved.append(Self.message(title, current))
				}
				offset += length
			}
			packets.append(rebuilt + packet[offset...])
		}
		let new = added.filter { !recorded.contains($0.title) }.map { Self.message($0.title, messages[$0]!) }
		// Added ones first: a list that grew can name them (FMTl, the new sources of an input set to dual mono), and
		// Blackmagic's software refuses to connect to a switcher that names a source it hasn't sent yet.
		packets.insert(contentsOf: new + moved, at: max(0, packets.count - 1))
		return packets
	}

	/// A message: length (UInt16, with this 8-byte header), 2 unused bytes, title, data.
	static func message(_ title: String, _ data: [UInt8]) -> [UInt8] {
		[UInt8((data.count + 8) >> 8), UInt8((data.count + 8) & 0xff), 0, 0] + Array(title.utf8) + data
	}
}

extension SettingCommand {
	/// Settings commands the generator leaves out: atem-connection lays them out by protocol version, or doesn't pair them
	/// with their state message. Every recording here is protocol 2.30 or later.
	static let handWritten = [
		// CSBP: mask (UInt16), SuperSource, box, enabled, -, source, x, y, size, cropped, -, crop top, bottom, left, right;
		// SSBP has the same fields two bytes earlier (SuperSource, box, enabled, -, source …).
		SettingCommand("CSBP", state: "SSBP", protocols: 0x0002_001c ..< 0xffff_ffff, mask: Slot(0, 2),
		               index: [Pair(set: 2, state: 0, size: 1), Pair(set: 3, state: 1, size: 1)],
		               fields: [(2, 1), (4, 2), (6, 2), (8, 2), (10, 2), (12, 1), (14, 2), (16, 2), (18, 2), (20, 2)].enumerated().map {
		               	Field(bit: 1 << UInt64($0.offset), set: Slot($0.element.0 + 2, $0.element.1), state: Slot($0.element.0, $0.element.1))
		               }),
		// Commands atem-connection doesn't pair with a state message: audio follow video, classic (CAMP → AMPP) and
		// Fairlight (CMPP → FMPP): mask, value → value.
		SettingCommand("CAMP", state: "AMPP", protocols: 0 ..< 0xffff_ffff, mask: Slot(0, 1), index: [],
		               fields: [Field(bit: 1, set: Slot(1, 1), state: Slot(0, 1))]),
		SettingCommand("CMPP", state: "FMPP", protocols: 0 ..< 0xffff_ffff, mask: Slot(0, 1), index: [],
		               fields: [Field(bit: 1, set: Slot(1, 1), state: Slot(0, 1))]),
		// CFIP (from protocol 2.30): mask, -, input (UInt16), configuration, input level → FAIP: input (UInt16) …,
		// configuration at 10, input level at 12.
		SettingCommand("CFIP", state: "FAIP", protocols: 0x0002_001e ..< 0xffff_ffff, mask: Slot(0, 1),
		               index: [Pair(set: 2, state: 0, size: 2)],
		               fields: [Field(bit: 1, set: Slot(4, 1), state: Slot(10, 1)), Field(bit: 2, set: Slot(5, 1), state: Slot(12, 1))]),
		// Not in atem-connection; masks and fields from BMDSwitcherAPI's atoms (each Change atom's Coalesce copies the
		// fields its mask bits select), checked against the recordings.
		// CMMP: mask, output, audio mode → MMOP: output, audio mode, available modes, …, minus input (UInt16) at 6.
		SettingCommand("CMMP", state: "MMOP", protocols: 0 ..< 0xffff_ffff, mask: Slot(0, 1), index: [Pair(set: 1, state: 0, size: 1)],
		               fields: [Field(bit: 1, set: Slot(2, 1), state: Slot(1, 1))]),
		// CATM: mask, talkback, mute SDI, microphone muted → ATMP: talkback, mute SDI, microphone muted.
		SettingCommand("CATM", state: "ATMP", protocols: 0 ..< 0xffff_ffff, mask: Slot(0, 1), index: [Pair(set: 1, state: 0, size: 1)],
		               fields: [Field(bit: 1, set: Slot(2, 1), state: Slot(1, 1)), Field(bit: 2, set: Slot(3, 1), state: Slot(2, 1))]),
		// CTIP: mask, talkback, input (UInt16), mute SDI → TMIP: talkback, -, input (UInt16), can mute, -, mute SDI.
		SettingCommand("CTIP", state: "TMIP", protocols: 0 ..< 0xffff_ffff, mask: Slot(0, 1),
		               index: [Pair(set: 1, state: 0, size: 1), Pair(set: 2, state: 2, size: 2)],
		               fields: [Field(bit: 1, set: Slot(4, 1), state: Slot(6, 1))]),
		// CLdP: mask, -, then LdPr's fields two bytes later: a UInt16, two bytes, a UInt16.
		SettingCommand("CLdP", state: "LdPr", protocols: 0 ..< 0xffff_ffff, mask: Slot(0, 1), index: [],
		               fields: [(0, 2), (2, 1), (3, 1), (4, 2)].enumerated().map {
		               	Field(bit: 1 << UInt64($0.offset), set: Slot($0.element.0 + 2, $0.element.1), state: Slot($0.element.0, $0.element.1))
		               }),
		// Sent with their own titles: FMMT, the talkback microphone gain (Int32); TlMe: mix effect, tally flags.
		SettingCommand("FMMT", state: "FMMT", protocols: 0 ..< 0xffff_ffff, mask: nil, index: [],
		               fields: [Field(bit: nil, set: Slot(0, 4), state: Slot(0, 4))]),
		SettingCommand("TlMe", state: "TlMe", protocols: 0 ..< 0xffff_ffff, mask: nil, index: [Pair(set: 0, state: 0, size: 1)],
		               fields: [Field(bit: nil, set: Slot(1, 1), state: Slot(1, 1))]),
		// Remote sources, from BMDSwitcherAPI's CBMDSwitcherRemoteSource and …Configuration. Sent with their own titles:
		// RSDs, discoverable; RSis, internet address (256) and port (UInt16); RIMs, an external source's ID (UInt32), key
		// (64) and name (64). RISs: source ID (UInt32), enabled, -, linked input (UInt16, ffff: none) → RILo: ID, name
		// (64), model (64), connected, enabled, linked input.
		SettingCommand("RSDs", state: "RSDs", protocols: 0 ..< 0xffff_ffff, mask: nil, index: [],
		               fields: [Field(bit: nil, set: Slot(0, 1), state: Slot(0, 1))]),
		SettingCommand("RSis", state: "RSis", protocols: 0 ..< 0xffff_ffff, mask: nil, index: [],
		               fields: [Field(bit: nil, set: Slot(0, 258), state: Slot(0, 258))]),
		SettingCommand("RIMs", state: "RIMs", protocols: 0 ..< 0xffff_ffff, mask: nil, index: [Pair(set: 0, state: 0, size: 4)],
		               fields: [Field(bit: nil, set: Slot(4, 128), state: Slot(4, 128))]),
		SettingCommand("RISs", state: "RILo", protocols: 0 ..< 0xffff_ffff, mask: nil, index: [Pair(set: 0, state: 0, size: 4)],
		               fields: [Field(bit: nil, set: Slot(4, 1), state: Slot(133, 1)), Field(bit: nil, set: Slot(6, 2), state: Slot(134, 2))]),
		// Per input, sent with their own titles: InMp, camera model; InVs, VISCA device (ffffffff: none). Input (UInt16),
		// -, -, the value (UInt32). From BMDSwitcherAPI's SetCameraModel and SetViscaDeviceId.
		SettingCommand("InMp", state: "InMp", protocols: 0 ..< 0xffff_ffff, mask: nil, index: [Pair(set: 0, state: 0, size: 2)],
		               fields: [Field(bit: nil, set: Slot(4, 4), state: Slot(4, 4))]),
		SettingCommand("InVs", state: "InVs", protocols: 0 ..< 0xffff_ffff, mask: nil, index: [Pair(set: 0, state: 0, size: 2)],
		               fields: [Field(bit: nil, set: Slot(4, 4), state: Slot(4, 4))]),
		// An upstream key's type and fill together. CKfT: mix effect, keyer, type, -, fill (UInt16) → KeBP (type at 2, fill
		// at 6), and KBfT where the switcher has it (see `keySources`).
		keyed("CKfT", "KeBP", mask: nil, [Field(bit: nil, set: Slot(2, 1), state: Slot(2, 1)), Field(bit: nil, set: Slot(4, 2), state: Slot(6, 2))]),
		// CCcs: mask, -, -, -, periodic flush interval (UInt32) → CCst: the interval.
		SettingCommand("CCcs", state: "CCst", protocols: 0 ..< 0xffff_ffff, mask: Slot(0, 1), index: [],
		               fields: [Field(bit: 1, set: Slot(4, 4), state: Slot(0, 4))]),
		// A Fairlight analog input's mic pad. CF2P: mask, -, input (UInt16), pad on → FI2P: input (UInt16), -, -, pad
		// (Int32, dB × 100), pad on. From BMDSwitcherAPI's CBMDSwitcherFairlightAnalogAudioInput.
		SettingCommand("CF2P", state: "FI2P", protocols: 0 ..< 0xffff_ffff, mask: Slot(0, 1), index: [Pair(set: 2, state: 0, size: 2)],
		               fields: [Field(bit: 1, set: Slot(4, 1), state: Slot(8, 1))]),
		// Fairlight analog inputs. CFEP: mask, -, input (UInt16), mic power, input level → FIEP: input (UInt16), the mic
		// powers it can have, mic power; and FAIP: input (UInt16) …, input level at 12.
		SettingCommand("CFEP", state: "FIEP", protocols: 0 ..< 0xffff_ffff, mask: Slot(0, 1), index: [Pair(set: 2, state: 0, size: 2)],
		               fields: [Field(bit: 1, set: Slot(4, 1), state: Slot(3, 1))]),
		SettingCommand("CFEP", state: "FAIP", protocols: 0 ..< 0xffff_ffff, mask: Slot(0, 1), index: [Pair(set: 2, state: 0, size: 2)],
		               fields: [Field(bit: 2, set: Slot(5, 1), state: Slot(12, 1))]),
		// Classic audio's program out following fade to black, a flag the generator leaves out: CAMM: mask, … flag at 6 →
		// AMMO: gain, balance (UInt16), the flag.
		SettingCommand("CAMM", state: "AMMO", protocols: 0 ..< 0xffff_ffff, mask: Slot(0, 1), index: [],
		               fields: [Field(bit: 4, set: Slot(6, 1), state: Slot(4, 1))]),
		// Fairlight aux outputs. CFAI: mask, aux, input (UInt16), gain (Int32), mute, two settings, a UInt16 → FMAI: aux, -,
		// input, then the same fields at the same places. CFAO: mask, aux, -, -, then FMAO's gain (Int32), mute, two
		// settings and dim level (UInt16), at the same places (FMAO: aux …).
		SettingCommand("CFAI", state: "FMAI", protocols: 0 ..< 0xffff_ffff, mask: Slot(0, 1),
		               index: [Pair(set: 1, state: 0, size: 1), Pair(set: 2, state: 2, size: 2)],
		               fields: [Slot(4, 4), Slot(8, 1), Slot(9, 1), Slot(10, 2)].enumerated().map { Field(bit: 1 << UInt64($0.offset), set: $0.element, state: $0.element) }),
		SettingCommand("CFAO", state: "FMAO", protocols: 0 ..< 0xffff_ffff, mask: Slot(0, 1), index: [Pair(set: 1, state: 0, size: 1)],
		               fields: [Slot(4, 4), Slot(8, 1), Slot(9, 1), Slot(10, 2)].enumerated().map { Field(bit: 1 << UInt64($0.offset), set: $0.element, state: $0.element) }),
		// The down-converted HD and multiview video modes for a core video mode: CDHV and CMVM: core mode, mode → DHVm
		// and MvVM: the same.
		SettingCommand("CDHV", state: "DHVm", protocols: 0 ..< 0xffff_ffff, mask: nil, index: [Pair(set: 0, state: 0, size: 1)],
		               fields: [Field(bit: nil, set: Slot(1, 1), state: Slot(1, 1))]),
		SettingCommand("CMVM", state: "MvVM", protocols: 0 ..< 0xffff_ffff, mask: nil, index: [Pair(set: 0, state: 0, size: 1)],
		               fields: [Field(bit: nil, set: Slot(1, 1), state: Slot(1, 1))]),
		// HyperDeck setup. CXMS: mask, -, deck (UInt16), IP address (UInt32), input (UInt16), auto roll, -, auto roll frame
		// delay (UInt16) → RXMS: deck, -, then the same fields at the same places.
		SettingCommand("CXMS", state: "RXMS", protocols: 0 ..< 0xffff_ffff, mask: Slot(0, 1), index: [Pair(set: 2, state: 0, size: 2)],
		               fields: [Slot(4, 4), Slot(8, 2), Slot(10, 1), Slot(12, 2)].enumerated().map { Field(bit: 1 << UInt64($0.offset), set: $0.element, state: $0.element) }),
		// Also sent with their own titles, a setting at 0: auto video mode, colorimetry, DSK tally override, SuperSource
		// cascade, streaming down-conversion, low latency streaming and the serial port's function. Fade to black enabled
		// is at 1. RTMP authentication: user name (64), password (64). SRT extensions: -, the extensions (515).
		// Aux shadow enabled: -, -, aux output's input (UInt16), enabled. The recordings have rubbish in the first two bytes
		// (the API fills only the first, with its own aux number), so the input tells aux outputs apart.
	] + ["AiVM", "ClrM", "DTOE", "SSCs", "SSDC", "SLow", "SPtM"].map { echo($0, Slot(0, 1)) }
	  + [echo("FEna", Slot(1, 1)), echo("SAth", Slot(0, 128)), echo("SRES", Slot(1, 515)),
	     SettingCommand("auSE", state: "auSE", protocols: 0 ..< 0xffff_ffff, mask: nil,
	                    index: [Pair(set: 2, state: 2, size: 2)], fields: [Field(bit: nil, set: Slot(4, 1), state: Slot(4, 1))]),
	     // C3sl: 3G-SDI output level → V3sl. CPZS: mask, -, -, -, baud rate (UInt32) → SPZS: baud rate (serial PTZ).
	     SettingCommand("C3sl", state: "V3sl", protocols: 0 ..< 0xffff_ffff, mask: nil, index: [],
	                    fields: [Field(bit: nil, set: Slot(0, 1), state: Slot(0, 1))]),
	     SettingCommand("CPZS", state: "SPZS", protocols: 0 ..< 0xffff_ffff, mask: Slot(0, 1), index: [],
	                    fields: [Field(bit: 1, set: Slot(4, 4), state: Slot(0, 4))]),
	     // vsDP: mask, -, -, -, VISCA device (UInt32), enabled, name (64), URL (64) → vsDp: device (UInt32), enabled,
	     // connection (0 IP, 1 serial), state (0 disconnected, 1 connecting, 2 connected), name (64), URL (64), serial
	     // address. From BMDSwitcherAPI's CBMDSwitcherViscaDevice constructor and getters.
	     SettingCommand("vsDP", state: "vsDp", protocols: 0 ..< 0xffff_ffff, mask: Slot(0, 1), index: [Pair(set: 4, state: 0, size: 4)],
	                    fields: [Field(bit: 1, set: Slot(8, 1), state: Slot(4, 1)), Field(bit: 2, set: Slot(9, 64), state: Slot(7, 64)),
	                             Field(bit: 4, set: Slot(73, 64), state: Slot(71, 64))])]

	/// A keyer setting: mix effect, keyer, then `fields`.
	private static func keyed(_ title: String, _ state: String, mask: Slot?, _ fields: [Field]) -> SettingCommand {
		SettingCommand(title, state: state, protocols: 0 ..< 0xffff_ffff, mask: mask,
		               index: [Pair(set: 0, state: 0, size: 1), Pair(set: 1, state: 1, size: 1)], fields: fields)
	}

	/// A setting a controller sends with its state message's own title, unindexed: `field` is copied.
	private static func echo(_ title: String, _ field: Slot) -> SettingCommand {
		SettingCommand(title, state: title, protocols: 0 ..< 0xffff_ffff, mask: nil, index: [], fields: [Field(bit: nil, set: field, state: field)])
	}
}

/// Answers every settings command in the generated and hand-written tables: the fields its mask selects are copied into
/// its state message, which is then sent to every connected controller.
func simulateSettings(_ controllers: SwitcherConnections, state: SwitcherState, onChange: @escaping () -> Void) {
	let commands = (SettingCommand.generated + SettingCommand.handWritten).filter { $0.protocols.contains(state.protocolVersion) }
	for (title, group) in Dictionary(grouping: commands, by: \.title) {
		controllers.when(title: title) { data, _ in
			guard let data = state.withoutBusyDVE(title, Array(data)) else { return }
			for command in group {
				guard var message = state.apply(command, data) else { continue }
				// TrSS: mix effect, style, selection, next style, next selection. Out of a transition, the next transition's
				// style and selection are the current ones too, as every recording shows.
				if command.state == "TrSS", message.count >= 5, state["TrPs", UInt64(message[0])].map({ $0.count > 1 && $0[1] == 0 }) ?? true {
					message = state.update("TrSS", index: [UInt64(message[0])], length: message.count) { $0[1] = $0[3]; $0[2] = $0[4] }
				}
				// InPr byte 26: the names are the defaults. Renaming clears it.
				if command.title == "CInL", data[0] & 3 != 0, message.count > 26 {
					message = state.update("InPr", index: [message.integer(at: Slot(0, 2))], length: message.count) { $0[26] = 0 }
				}
				// RCPS: player, playing, loop, at beginning, clip frame (UInt16). Cueing to the beginning sets the frame to 0,
				// and only frame 0 is the beginning.
				if command.title == "SCPS", data[0] & 12 != 0, message.count >= 6 {
					message = state.update("RCPS", index: [UInt64(message[0])], length: message.count) {
						if data[0] & 4 != 0 && data[4] != 0 { $0.write(0, at: Slot(4, 2)) }
						$0[3] = $0.integer(at: Slot(4, 2)) == 0 ? 1 : 0
					}
				}
				if command.state == "KeBP" { message = keySources(controllers, state: state, after: title, message) }
				controllers.send(title: command.state, data: message)
				if command.title == "CFIP" { updateAudioSources(controllers, state: state, input: message.integer(at: Slot(0, 2))) }
			}
			onChange()
		}
	}
	// auSS: -, -, aux output's input (UInt16), count (UInt16), then that many pairs of source and substitute (UInt16 each).
	// A controller sends the pairs it changes; each replaces the pair for its source in the stored list.
	controllers.when(title: "auSS") { data, _ in
		let data = Array(data)
		guard data.count >= 6 else { return }
		let input = data.integer(at: Slot(2, 2)), sent = Int(data.integer(at: Slot(4, 2)))
		guard let stored = state["auSS", input], stored.count >= 6, data.count >= 6 + sent * 4 else { return }
		let message = state.update("auSS", index: [input], length: stored.count) { list in
			let count = Int(list.integer(at: Slot(4, 2)))
			for pair in 0 ..< sent {
				let source = data.integer(at: Slot(6 + pair * 4, 2))
				if let at = (0 ..< count).first(where: { 6 + $0 * 4 + 4 <= list.count && list.integer(at: Slot(6 + $0 * 4, 2)) == source }) {
					list.write(data.integer(at: Slot(8 + pair * 4, 2)), at: Slot(8 + at * 4, 2))
				}
			}
		}
		controllers.send(title: "auSS", data: message)
		onChange()
	}
}

/// Newer switchers' keys remember their sources for each key type, in KBfT: mix effect, keyer, key type, -, fill (UInt16)
/// and, for luma keys, cut (UInt16). Changing a key's type (CKTp) brings that type's sources back into KeBP (type at 2,
/// fill at 6, cut at 8); changing a source changes it for the key's type. Only messages the switcher has are changed:
/// ATEM Software Control disconnects on made-up ones. Returns the key's KeBP.
private func keySources(_ controllers: SwitcherConnections, state: SwitcherState, after command: String, _ key: [UInt8]) -> [UInt8] {
	let index = key[0 ..< 3].map { UInt64($0) }, isLuma = key[2] == 0
	guard let remembered = state["KBfT", index], remembered.count >= 8 else { return key }
	if command == "CKTp" {
		return state.update("KeBP", index: Array(index[0 ..< 2]), length: key.count) { $0.replaceSubrange(6 ..< (isLuma ? 10 : 8), with: remembered[4 ..< (isLuma ? 8 : 6)]) }
	}
	let sources = state.update("KBfT", index: index, length: 8) { $0.replaceSubrange(4 ..< (isLuma ? 8 : 6), with: key[6 ..< (isLuma ? 10 : 8)]) }
	if sources != remembered { controllers.send(title: "KBfT", data: sources) }
	return key
}

extension Array where Element == UInt8 {
	/// The big-endian unsigned integer in `slot` (at most 8 bytes).
	func integer(at slot: Slot) -> UInt64 {
		self[slot.offset ..< slot.end].suffix(8).reduce(0) { $0 << 8 | UInt64($1) }
	}

	/// Writes `value` big-endian into `slot`, keeping its low bytes.
	mutating func write(_ value: UInt64, at slot: Slot) {
		for i in 0 ..< slot.size {
			let shift = (slot.size - 1 - i) * 8
			self[slot.offset + i] = shift < 64 ? UInt8(truncatingIfNeeded: value >> shift) : 0
		}
	}
}
