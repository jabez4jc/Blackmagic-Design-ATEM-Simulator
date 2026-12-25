import Atem

/// Answers ATEM Software Control's multiview settings the way a switcher does: each change command is applied to the
/// multiview state and the resulting state message is sent to every connected controller.
///
/// The state starts as the model's recording, and replies keep the recorded message lengths, so each model answers
/// in its own layout. Byte layouts follow Sofie atem-connection (`src/commands/Settings/MultiViewer*.ts`).
func simulateMultiview(_ controllers: SwitcherConnections, state: SwitcherState, onChange: @escaping () -> Void) {
	/// Changes a state message and broadcasts it, unless the switcher doesn't have it (a third multiview, …).
	func change(_ title: String, _ index: [UInt64], _ change: (inout [UInt8]) -> Void) {
		guard let current = state[title, index] else { return }
		controllers.send(title: title, data: state.update(title, index: index, length: current.count, change))
		onChange()
	}

	/// Copies the first `bytes` bytes of the incoming command over the stored state message and broadcasts it.
	/// Byte 0 is the multiview; byte 1 is the window for per-window settings.
	func relay(_ command: String, as title: String, perWindow: Bool, bytes: Int) {
		controllers.when(title: command) { data, _ in
			let data = Array(data)
			guard data.count >= bytes else { return }
			let index = perWindow ? [UInt64(data[0]), UInt64(data[1])] : [UInt64(data[0])]
			change(title, index) { $0.overwrite(with: data.prefix(bytes)) }
		}
	}
	relay("CMvI", as: "MvIn", perWindow: true, bytes: 4)   // window source: mv, window, source (UInt16)
	relay("VuMS", as: "VuMC", perWindow: true, bytes: 3)   // window audio meter on/off
	relay("SaMw", as: "SaMw", perWindow: true, bytes: 3)   // window safe area on/off
	relay("StMw", as: "StMw", perWindow: true, bytes: 3)   // window safe area pattern
	relay("VuMo", as: "VuMo", perWindow: false, bytes: 2)  // audio meter opacity
	relay("MvBC", as: "MvBC", perWindow: false, bytes: 10) // border colour: mv, pad, RGBA (UInt16 each)

	// Layout and program/preview swap: mask, mv, layout, swapped → MvPr: mv, layout, swapped.
	controllers.when(title: "CMvP") { data, _ in
		let data = Array(data)
		guard data.count >= 4 else { return }
		let mask = data[0]
		change("MvPr", [UInt64(data[1])]) {
			if mask & 1 != 0 { $0[1] = data[2] }
			if mask & 2 != 0 { $0[2] = data[3] }
		}
	}
	// Window label/border: mv, window, -, flags (bit 0 label, bit 1 border), -, mask → MvOv: mv, window, -, flags.
	controllers.when(title: "CMvO") { data, _ in
		let data = Array(data)
		guard data.count >= 6 else { return }
		let mask = data[5]
		change("MvOv", [UInt64(data[0]), UInt64(data[1])]) { $0[3] = $0[3] & ~mask | data[3] & mask }
	}
}

/// One multiview output as the simulator currently has it.
public struct Multiview: Identifiable {
	public let id: Int
	/// `MvPr` layout bits: which quadrants are split into four small windows (1 top left, 2 top right, 4 bottom left, 8 bottom right).
	public let layout: UInt8
	public let programPreviewSwapped: Bool
	/// Source ID shown in each window, by window index.
	public let windows: [UInt16]

	public init(id: Int, layout: UInt8, programPreviewSwapped: Bool, windows: [UInt16]) {
		(self.id, self.layout, self.programPreviewSwapped, self.windows) = (id, layout, programPreviewSwapped, windows)
	}

	public var layoutName: String {
		[0: "Default", 3: "Program bottom", 5: "Program right", 10: "Program left", 12: "Program top", 15: "All small windows"][layout] ?? "Layout \(layout)"
	}

	static func all(in state: SwitcherState) -> [Multiview] {
		let sources = state.all("MvIn").filter { $0.count >= 4 }
		return state.all("MvPr").filter { $0.count >= 3 }.map { properties in
			let windows = sources.filter { $0[0] == properties[0] }.map { UInt16($0[2]) << 8 | UInt16($0[3]) }
			return Multiview(id: Int(properties[0]), layout: properties[1], programPreviewSwapped: properties[2] != 0, windows: windows)
		}
	}
}

/// A message kept as raw data bytes, for commands Swift-Atem has no type for. `T` names its 4-letter title.
public struct Raw<T: Title>: SerializableMessage {
	public static var title: Message.Title { T.title }
	public let data: [UInt8]

	public init(_ data: [UInt8]) { self.data = data }
	public init(with bytes: ArraySlice<UInt8>) { data = Array(bytes) }
	public var dataBytes: [UInt8] { data }
	public var debugDescription: String { "\(Self.title) \(data)" }
}

/// A message title, as a type, so `Raw<T>` gets its own message handler per title.
public protocol Title { static var title: Message.Title { get } }

/// Message titles Swift-Atem has no type for: multiview, and media pool downloads.
public enum Titles {
	public enum FTSU: Title { public static let title = Message.Title(string: "FTSU") }
	public enum FTAD: Title { public static let title = Message.Title(string: "FTAD") }
	public enum FTUA: Title { public static let title = Message.Title(string: "FTUA") }
	public enum CMvI: Title { public static let title = Message.Title(string: "CMvI") }
	public enum MvIn: Title { public static let title = Message.Title(string: "MvIn") }
	public enum CMvP: Title { public static let title = Message.Title(string: "CMvP") }
	public enum MvPr: Title { public static let title = Message.Title(string: "MvPr") }
	public enum CMvO: Title { public static let title = Message.Title(string: "CMvO") }
	public enum MvOv: Title { public static let title = Message.Title(string: "MvOv") }
	public enum VuMS: Title { public static let title = Message.Title(string: "VuMS") }
	public enum VuMC: Title { public static let title = Message.Title(string: "VuMC") }
	public enum SaMw: Title { public static let title = Message.Title(string: "SaMw") }
	public enum StMw: Title { public static let title = Message.Title(string: "StMw") }
	public enum VuMo: Title { public static let title = Message.Title(string: "VuMo") }
	public enum MvBC: Title { public static let title = Message.Title(string: "MvBC") }
}

extension Array where Element == UInt8 {
	/// Replaces the leading bytes with `bytes`, without growing the array.
	mutating func overwrite(with bytes: ArraySlice<UInt8>) {
		for (index, byte) in zip(indices, bytes) { self[index] = byte }
	}
}
