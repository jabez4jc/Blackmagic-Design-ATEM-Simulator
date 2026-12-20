import Foundation
import CoreGraphics

/// What the switcher would show, as far as drawing its multiviews needs: the multiview configuration and what each
/// source carries right now. Made on the switcher's event loop after every change; immutable, so the app can draw it.
public struct SwitcherPicture {
	public var multiviews = [Multiview]()
	/// Long name and short name of every source, by source ID.
	public var names = [UInt16: (long: String, short: String)]()
	/// Program and preview sources by mix effect.
	public var program = [Int: UInt16](), preview = [Int: UInt16]()
	/// Mix effects in a transition: how far it has gone (0 … 1) and its style (0 mix, 1 dip, 2 wipe, 3 DVE, 4 stinger).
	public var transitions = [Int: (position: Double, style: UInt8)]()
	/// How black each mix effect's program is (0 … 1) from fade to black.
	public var fadeToBlack = [Int: Double]()
	/// The source each aux output shows, by aux index.
	public var aux = [Int: UInt16]()
	/// The media pool still each media player plays, by player, when it plays a still.
	public var mediaPlayerStills = [Int: Int]()
	/// The clip each media player plays, by player, when it plays a clip: whether it's playing, and its current frame.
	public var mediaPlayerClips = [Int: (clip: Int, playing: Bool, frame: Int)]()
	/// Colour generator colours by generator index: hue (degrees), saturation and luma (0 … 1).
	public var colours = [Int: (hue: Double, saturation: Double, luma: Double)]()
	/// Multiview window overlays by multiview and window: label on, border on.
	public var overlays = [Int: [Int: (label: Bool, border: Bool)]]()

	/// An upstream keyer: type (0 luma, 1 chroma, 2 pattern, 3 DVE), fill and key sources, whether it's on air, and where
	/// a DVE or pattern key sits: centre in screen units (x ±16, y ±9, up positive) and size (1 is full screen).
	public struct Key {
		public var type: UInt8, fill: UInt16, cut: UInt16, onAir: Bool
		public var x = 0.0, y = 0.0, width = 1.0, height = 1.0
	}
	/// Upstream keyers by mix effect, in keyer order.
	public var keys = [Int: [Key]]()
	/// The keyers the next transition takes on or off (bit n is keyer n), by mix effect, for what preview shows.
	public var nextKeys = [Int: UInt8]()
	/// A downstream keyer: fill and key sources and how much it's on (0 … 1, part way during its transition).
	public struct DownstreamKey { public var fill: UInt16, cut: UInt16, amount: Double }
	public var downstreamKeys = [DownstreamKey]()
	/// A SuperSource box: source, centre in screen units (x ±16, y ±9, up positive) and size (1 is full screen).
	public struct Box { public var source: UInt16, x: Double, y: Double, size: Double }
	/// SuperSources by index: art fill, whether art is in front of the boxes, and the enabled boxes in order.
	public var superSources = [Int: (art: UInt16, artInFront: Bool, boxes: [Box])]()

	public init() {}

	static func of(_ state: SwitcherState) -> SwitcherPicture {
		var picture = SwitcherPicture()
		picture.multiviews = Multiview.all(in: state)
		// InPr: source (UInt16), long name (20), short name (4).
		for input in state.all("InPr") where input.count >= 26 {
			func text(_ range: Range<Int>) -> String { String(decoding: input[range].prefix { $0 != 0 }, as: UTF8.self) }
			picture.names[UInt16(input.integer(at: Slot(0, 2)))] = (text(2 ..< 22), text(22 ..< 26))
		}
		// PrgI, PrvI: mix effect, -, source (UInt16).
		for message in state.all("PrgI") where message.count >= 4 { picture.program[Int(message[0])] = UInt16(message.integer(at: Slot(2, 2))) }
		for message in state.all("PrvI") where message.count >= 4 { picture.preview[Int(message[0])] = UInt16(message.integer(at: Slot(2, 2))) }
		// TrPs: mix effect, in transition, remaining, -, position (UInt16, 0 … 10000). TrSS: mix effect, style.
		for message in state.all("TrPs") where message.count >= 6 && message[1] != 0 {
			let me = message[0]
			picture.transitions[Int(me)] = (Double(message.integer(at: Slot(4, 2))) / 10000, state["TrSS", UInt64(me)]?[1] ?? 0)
		}
		// FtbS: mix effect, fully black, in transition, remaining frames. FtbP: mix effect, rate.
		for message in state.all("FtbS") where message.count >= 4 {
			let me = message[0]
			let rate = max(1, Double(state["FtbP", UInt64(me)].map { $0.count > 1 ? $0[1] : 25 } ?? 25))
			let remaining = min(1, Double(message[3]) / rate)
			picture.fadeToBlack[Int(me)] = message[2] != 0 ? (message[1] != 0 ? remaining : 1 - remaining) : (message[1] != 0 ? 1 : 0)
		}
		// AuxS: aux, -, source (UInt16).
		for message in state.all("AuxS") where message.count >= 4 { picture.aux[Int(message[0])] = UInt16(message.integer(at: Slot(2, 2))) }
		// MPCE: player, type (1 still, 2 clip), still, clip.
		// RCPS: player, playing, loop, at beginning, clip frame (UInt16).
		for message in state.all("MPCE") where message.count >= 4 {
			let player = Int(message[0])
			if message[1] == 1 { picture.mediaPlayerStills[player] = Int(message[2]) }
			if message[1] == 2 {
				let status = state["RCPS", UInt64(player)] ?? []
				picture.mediaPlayerClips[player] = (Int(message[3]), status.count > 1 && status[1] != 0, status.count >= 6 ? Int(status.integer(at: Slot(4, 2))) : 0)
			}
		}
		// ColV: generator, -, hue (0.1°), saturation (0.1 %), luma (0.1 %).
		for message in state.all("ColV") where message.count >= 8 {
			picture.colours[Int(message[0])] = (Double(message.integer(at: Slot(2, 2))) / 10,
			                                    Double(message.integer(at: Slot(4, 2))) / 1000,
			                                    Double(message.integer(at: Slot(6, 2))) / 1000)
		}
		// MvOv: multiview, window, -, flags (bit 0 label, bit 1 border).
		for message in state.all("MvOv") where message.count >= 4 {
			picture.overlays[Int(message[0]), default: [:]][Int(message[1])] = (message[3] & 1 != 0, message[3] & 2 != 0)
		}
		picture.addKeys(state)
		return picture
	}

	private mutating func addKeys(_ state: SwitcherState) {
		// KeBP: mix effect, keyer, type, -, can fly, fly enabled, fill (UInt16), key (UInt16). KeOn: mix effect, keyer, on air.
		for properties in state.all("KeBP") where properties.count >= 10 {
			let (me, keyer) = (properties[0], properties[1])
			var key = Key(type: properties[2], fill: UInt16(properties.integer(at: Slot(6, 2))), cut: UInt16(properties.integer(at: Slot(8, 2))),
			              onAir: state["KeOn", UInt64(me), UInt64(keyer)].map { $0.count > 2 && $0[2] != 0 } ?? false)
			// KeDV: mix effect, keyer, -, -, size x, size y (UInt32, 1000 is full), position x, y (Int32, 1000 is one unit).
			if key.type == 3, let dve = state["KeDV", UInt64(me), UInt64(keyer)], dve.count >= 20 {
				key.width = Double(dve.integer(at: Slot(4, 4))) / 1000
				key.height = Double(dve.integer(at: Slot(8, 4))) / 1000
				key.x = Double(dve.signed(at: Slot(12, 4))) / 1000
				key.y = Double(dve.signed(at: Slot(16, 4))) / 1000
			}
			// KePt: mix effect, keyer, style, -, size, symmetry, softness, position x, y (UInt16, 0 … 10000).
			if key.type == 2, let pattern = state["KePt", UInt64(me), UInt64(keyer)], pattern.count >= 14 {
				key.width = Double(pattern.integer(at: Slot(4, 2))) / 10000
				key.height = key.width
				key.x = (Double(pattern.integer(at: Slot(10, 2))) / 10000 - 0.5) * 32
				key.y = (0.5 - Double(pattern.integer(at: Slot(12, 2))) / 10000) * 18
			}
			keys[Int(me), default: []].append(key)
		}
		// TrSS: mix effect, style, selection, next style, next selection (bit 0 background, bits 1 … keyers).
		for styles in state.all("TrSS") where styles.count >= 5 { nextKeys[Int(styles[0])] = styles[4] >> 1 }
		// DskB: keyer, -, fill, key (UInt16). DskS: keyer, on air, in transition, auto, towards on air, remaining frames.
		for sources in state.all("DskB") where sources.count >= 6 {
			let keyer = UInt64(sources[0])
			let status = state["DskS", keyer] ?? []
			let rate = max(1, Double(state["DskP", keyer].map { $0.count > 2 ? $0[2] : 25 } ?? 25))
			var amount = status.count > 1 && status[1] != 0 ? 1.0 : 0
			if status.count > 5, status[2] != 0 {
				let done = 1 - min(1, Double(status[5]) / rate)
				amount = status[4] != 0 ? done : 1 - done
			}
			downstreamKeys.append(DownstreamKey(fill: UInt16(sources.integer(at: Slot(2, 2))), cut: UInt16(sources.integer(at: Slot(4, 2))), amount: amount))
		}
		// SSrc: SuperSource, -, art fill, art key (UInt16), art option (0 behind, 1 in front).
		for properties in state.all("SSrc") where properties.count >= 7 {
			let id = Int(properties[0])
			// SSBP: SuperSource, box, enabled, -, source (UInt16), x, y (Int16, 100 is one unit), size (UInt16, 1000 is full).
			let boxes = state.all("SSBP").filter { $0.count >= 12 && Int($0[0]) == id && $0[2] != 0 }.map {
				Box(source: UInt16($0.integer(at: Slot(4, 2))), x: Double($0.signed(at: Slot(6, 2))) / 100,
				    y: Double($0.signed(at: Slot(8, 2))) / 100, size: Double($0.integer(at: Slot(10, 2))) / 1000)
			}
			superSources[id] = (UInt16(properties.integer(at: Slot(2, 2))), properties[6] != 0, boxes)
		}
	}
}

extension Multiview {
	/// Each window's rectangle and the window index it shows. Quadrants are numbered top left, top right, bottom left,
	/// bottom right; a layout bit splits its quadrant into four small windows.
	/// 16-window models number windows across a 4×4 grid in reading order, a large window showing its quadrant's top-left
	/// cell. 10-window models number the large windows first, then the small ones in reading order.
	public func windowRects(in size: CGSize) -> [(window: Int, rect: CGRect)] {
		let windowCount = windows.count, swapped = programPreviewSwapped
		let (w, h) = (size.width / 4, size.height / 4)
		var big = [(quadrant: Int, rect: CGRect)](), small = [(row: Int, column: Int, rect: CGRect)]()
		for quadrant in 0 ..< 4 {
			let (row, column) = (quadrant / 2 * 2, quadrant % 2 * 2)
			if layout & (1 << quadrant) != 0 {
				for cell in 0 ..< 4 {
					let (r, c) = (row + cell / 2, column + cell % 2)
					small.append((r, c, CGRect(x: Double(c) * w, y: Double(r) * h, width: w, height: h)))
				}
			} else {
				big.append((quadrant, CGRect(x: Double(column) * w, y: Double(row) * h, width: 2 * w, height: 2 * h)))
			}
		}
		small.sort { ($0.row, $0.column) < ($1.row, $1.column) }
		var cells: [(window: Int, rect: CGRect)]
		if windowCount >= 16 {
			cells = big.map { ($0.quadrant / 2 * 8 + $0.quadrant % 2 * 2, $0.rect) } + small.map { ($0.row * 4 + $0.column, $0.rect) }
		} else {
			cells = big.enumerated().map { ($0.offset, $0.element.rect) } + small.enumerated().map { (big.count + $0.offset, $0.element.rect) }
			if swapped, big.count >= 2 { (cells[0].rect, cells[1].rect) = (cells[1].rect, cells[0].rect) }
		}
		return cells.filter { $0.window < windowCount }
	}
}
