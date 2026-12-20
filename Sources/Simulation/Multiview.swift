import Atem

/// Answers ATEM Software Control's multiview settings the way a switcher does: each change command is applied to the
/// multiview state and the resulting state message is sent to every connected controller.
///
/// The state starts as the model's recording, and replies keep the recorded message lengths, so each model answers
/// in its own layout. Byte layouts follow Sofie atem-connection (`src/commands/Settings/MultiViewer*.ts`).
func simulateMultiview(_ controllers: SwitcherConnections, recording: [[UInt8]], onChange: @escaping ([Multiview]) -> Void) {
	let state = MultiviewState(recording: recording)
	onChange(state.snapshot)
	func broadcast<T: Title>(_ message: Raw<T>) {
		controllers.send(message)
		onChange(state.snapshot)
	}

	/// Copies the first `bytes` bytes of the incoming command over the stored state message and broadcasts it.
	/// Byte 0 is the multiview; byte 1 is the window for per-window settings.
	func relay<In: Title, Out: Title>(_: In.Type, as _: Out.Type, perWindow: Bool, bytes: Int) {
		controllers.when { (command: Raw<In>, _) in
			let data = command.data
			guard data.count >= bytes else { return }
			let window = perWindow ? data[1] : nil
			broadcast(Raw<Out>(state.update(Out.self, multiview: data[0], window: window, fallback: Array(data.prefix(bytes))) {
				$0.overwrite(with: data.prefix(bytes))
			}))
		}
	}
	relay(Titles.CMvI.self, as: Titles.MvIn.self, perWindow: true, bytes: 4)   // window source: mv, window, source (UInt16)
	relay(Titles.VuMS.self, as: Titles.VuMC.self, perWindow: true, bytes: 3)   // window audio meter on/off
	relay(Titles.SaMw.self, as: Titles.SaMw.self, perWindow: true, bytes: 3)   // window safe area on/off
	relay(Titles.StMw.self, as: Titles.StMw.self, perWindow: true, bytes: 3)   // window safe area pattern
	relay(Titles.VuMo.self, as: Titles.VuMo.self, perWindow: false, bytes: 2)  // audio meter opacity
	relay(Titles.MvBC.self, as: Titles.MvBC.self, perWindow: false, bytes: 10) // border colour: mv, pad, RGBA (UInt16 each)

	// Layout and program/preview swap: mask, mv, layout, swapped → MvPr: mv, layout, swapped.
	controllers.when { (command: Raw<Titles.CMvP>, _) in
		let data = command.data
		guard data.count >= 4 else { return }
		let mask = data[0]
		broadcast(Raw<Titles.MvPr>(state.update(Titles.MvPr.self, multiview: data[1], fallback: [data[1], 0, 0, 0]) {
			if mask & 1 != 0 { $0[1] = data[2] }
			if mask & 2 != 0 { $0[2] = data[3] }
		}))
	}
	// Window label/border: mv, window, -, flags (bit 0 label, bit 1 border), -, mask → MvOv: mv, window, -, flags.
	controllers.when { (command: Raw<Titles.CMvO>, _) in
		let data = command.data
		guard data.count >= 6 else { return }
		let mask = data[5]
		broadcast(Raw<Titles.MvOv>(state.update(Titles.MvOv.self, multiview: data[0], window: data[1], fallback: [data[0], data[1], 0, 0]) {
			$0[3] = $0[3] & ~mask | data[3] & mask
		}))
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

	public var layoutName: String {
		[0: "Default", 3: "Program bottom", 5: "Program right", 10: "Program left", 12: "Program top", 15: "All small windows"][layout] ?? "Layout \(layout)"
	}
}

/// Multiview state messages, as the switcher sends them, keyed by title, multiview and window.
/// Only touched from the switcher's event loop.
final class MultiviewState {
	struct Key: Hashable {
		let title: String
		let multiview: UInt8
		let window: UInt8?
	}
	private var messages = [Key: [UInt8]]()

	init(recording packets: [[UInt8]]) {
		let perWindow: Set = ["MvIn", "MvOv", "VuMC", "SaMw", "StMw"], global: Set = ["MvPr", "VuMo", "MvBC"]
		for command in SwitcherModel.commands(in: packets) where perWindow.contains(command.title) || global.contains(command.title) {
			let data = Array(packets[command.packet][command.data])
			guard data.count >= 2 else { continue }
			messages[Key(title: command.title, multiview: data[0], window: perWindow.contains(command.title) ? data[1] : nil)] = data
		}
	}

	/// Applies `change` to the stored message (or to `fallback` when the recording has none) and returns the result.
	func update<T: Title>(_: T.Type, multiview: UInt8, window: UInt8? = nil, fallback: [UInt8], _ change: (inout [UInt8]) -> Void) -> [UInt8] {
		let key = Key(title: T.title.description, multiview: multiview, window: window)
		var data = messages[key] ?? fallback
		change(&data)
		messages[key] = data
		return data
	}

	var snapshot: [Multiview] {
		messages.filter { $0.key.title == "MvPr" && $0.value.count >= 3 }.map { key, properties in
			let windows = messages
				.filter { $0.key.title == "MvIn" && $0.key.multiview == key.multiview && $0.value.count >= 4 }
				.sorted { $0.key.window! < $1.key.window! }
				.map { UInt16($0.value[2]) << 8 | UInt16($0.value[3]) }
			return Multiview(id: Int(key.multiview), layout: properties[1], programPreviewSwapped: properties[2] != 0, windows: windows)
		}.sorted { $0.id < $1.id }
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
