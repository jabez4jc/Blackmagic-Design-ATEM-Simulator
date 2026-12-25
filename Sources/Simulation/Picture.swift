import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// What the switcher would show, as far as drawing its multiviews needs: the multiview configuration and what each
/// source carries right now. Made on the switcher's event loop after every change; immutable, so the app can draw it.
public struct SwitcherPicture {
	public var multiviews = [Multiview]()
	/// The size of a picture in the switcher's video standard.
	public var frameSize = (width: 1920, height: 1080)
	/// Long name and short name of every source, by source ID.
	public var names = [UInt16: (long: String, short: String)]()
	/// Program and preview sources by mix effect.
	public var program = [Int: UInt16](), preview = [Int: UInt16]()
	/// Mix effects in a transition, with how far it has gone and how it looks.
	public var transitions = [Int: Transition]()
	/// How black each mix effect's program is (0 … 1) from fade to black.
	public var fadeToBlack = [Int: Double]()
	/// Mix effects in preview transition mode: preview shows what program shows, and transitions run on it.
	public var previewTransition = Set<Int>()
	/// The source each aux output shows, by the output's own source (8001 …; a Mini Extreme's webcam out is 8200).
	public var aux = [UInt16: UInt16]()
	/// The sources that make up M/E 1's program and preview, through any mix effect or SuperSource in them: what's tallied.
	public private(set) var onProgram = Set<UInt16>(), onPreview = Set<UInt16>()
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
		/// A DVE key's box.
		public var x = 0.0, y = 0.0, width = 1.0, height = 1.0
		/// How a luma key cuts its fill, and a pattern key's pattern.
		public var luma = LumaKey()
		public var pattern: Pattern?
		/// The area a luma, chroma or pattern key shows through, when its mask is on.
		public var mask: Mask?
		/// How much of a DVE key's box is cut off at each edge (0 … 1), when its mask is on, and its border.
		public var crop: Crop?
		public var border: Border?
		/// How a chroma key keys its fill, the box it's sampling its key colour from while that's shown, and whether
		/// preview shows the key even when the next transition won't take it on.
		public var chroma: ChromaKey?
		public var sample: Sample?
		public var previewed = false
	}
	/// A colour sample box: its centre in screen units (x ±16, y ±9, up positive) and its side as a fraction of the height.
	public struct Sample: Equatable { public var x: Double, y: Double, size: Double }
	/// A mask: the edges of the area it lets through, in screen units (x ±16, y ±9, up positive).
	public struct Mask { public var top: Double, bottom: Double, left: Double, right: Double }
	/// A crop: how much is cut off at each edge, as a fraction of the picture (0 … 1).
	public struct Crop { public var top: Double, bottom: Double, left: Double, right: Double }
	/// A border: outer (left and right, top and bottom) and inner widths as a fraction of the picture height, colour and
	/// opacity (0 … 1).
	public struct Border {
		public var outer: (sides: Double, ends: Double), inner: Crop, hue: Double, saturation: Double, luma: Double, opacity: Double
	}
	/// Upstream keyers by mix effect, in keyer order.
	public var keys = [Int: [Key]]()
	/// The keyers the next transition takes on or off (bit n is keyer n), by mix effect, for what preview shows.
	public var nextKeys = [Int: UInt8]()
	/// A downstream keyer: fill and key sources, how much it's on (0 … 1, part way during its transition), and whether
	/// it's on preview: tied to the next transition, which takes it on air.
	public struct DownstreamKey { public var fill: UInt16, cut: UInt16, amount: Double, onPreview = false, mask: Mask? = nil, luma = LumaKey() }
	public var downstreamKeys = [DownstreamKey]()
	/// A SuperSource box: source, centre in screen units (x ±16, y ±9, up positive), size (1 is full screen) and its
	/// border when it's on.
	public struct Box { public var source: UInt16, x: Double, y: Double, size: Double, crop: Crop? = nil, border: Border? = nil }
	/// A SuperSource: art fill and key, whether art is in front of the boxes (keyed) or behind them, and the enabled boxes
	/// in order.
	public struct SuperSource {
		public var art: UInt16, artCut: UInt16, artInFront: Bool, artKey: LumaKey, boxes: [Box]
	}
	public var superSources = [Int: SuperSource]()

	public init() {}

	static func of(_ state: SwitcherState) -> SwitcherPicture {
		var picture = SwitcherPicture()
		picture.multiviews = Multiview.all(in: state)
		picture.frameSize = state.frameSize
		// InPr: source (UInt16), long name (20), short name (4).
		for input in state.all("InPr") where input.count >= 26 {
			func text(_ range: Range<Int>) -> String { String(decoding: input[range].prefix { $0 != 0 }, as: UTF8.self) }
			picture.names[UInt16(input.integer(at: Slot(0, 2)))] = (text(2 ..< 22), text(22 ..< 26))
		}
		// PrgI, PrvI: mix effect, -, source (UInt16).
		for message in state.all("PrgI") where message.count >= 4 { picture.program[Int(message[0])] = UInt16(message.integer(at: Slot(2, 2))) }
		for message in state.all("PrvI") where message.count >= 4 { picture.preview[Int(message[0])] = UInt16(message.integer(at: Slot(2, 2))) }
		// TrPs: mix effect, in transition, remaining, -, position (UInt16, 0 … 10000).
		for message in state.all("TrPs") where message.count >= 6 && message[1] != 0 {
			picture.transitions[Int(message[0])] = Transition(state, me: UInt64(message[0]), position: Double(message.integer(at: Slot(4, 2))) / 10000)
		}
		// FtbS: mix effect, fully black, in transition, remaining frames. FtbP: mix effect, rate.
		for message in state.all("FtbS") where message.count >= 4 {
			let me = message[0]
			let rate = max(1, Double(state["FtbP", UInt64(me)].map { $0.count > 1 ? $0[1] : 25 } ?? 25))
			let remaining = min(1, Double(message[3]) / rate)
			picture.fadeToBlack[Int(me)] = message[2] != 0 ? (message[1] != 0 ? remaining : 1 - remaining) : (message[1] != 0 ? 1 : 0)
		}
		// TrPr: mix effect, preview transition on.
		for message in state.all("TrPr") where message.count >= 2 && message[1] != 0 { picture.previewTransition.insert(Int(message[0])) }
		// AuxS: aux, -, source (UInt16). The auxes are the output sources in order: a model's webcam and Thunderbolt outputs
		// (8200, 8300) follow its last numbered output.
		let outputs = picture.names.keys.filter { (8001 ..< 9000).contains($0) }.sorted()
		for message in state.all("AuxS") where message.count >= 4 && Int(message[0]) < outputs.count {
			picture.aux[outputs[Int(message[0])]] = UInt16(message.integer(at: Slot(2, 2)))
		}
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
		picture.onProgram = picture.sources(in: 10010)
		picture.onPreview = picture.sources(in: 10011)
		return picture
	}

	/// The downstream keys clean feed `n` (1 …) has. The first has none. The second is taken between the two halves of the
	/// downstream keys: after DSK 1 of two, or DSK 2 of four. The third and fourth follow their own key.
	public func downstreamKeys(inCleanFeed n: Int) -> Int {
		n <= 1 ? 0 : n == 2 ? max(1, downstreamKeys.count / 2) : n
	}

	/// The upstream keys preview shows: those on air after the next transition, or in preview transition mode those on air.
	private func keysOnPreview(_ me: Int) -> [(keyer: Int, key: Key)] {
		let next = previewTransition.contains(me) ? 0 : nextKeys[me] ?? 0
		return (keys[me] ?? []).enumerated().filter { $0.element.onAir != (next >> $0.offset & 1 != 0) }.map { ($0.offset, $0.element) }
	}

	/// Every source a mix effect's program or preview output shows, and those inside them.
	private func sources(in output: UInt16) -> Set<UInt16> {
		var found = Set<UInt16>()
		func add(_ sources: [UInt16]) {
			for source in sources where found.insert(source).inserted { inside(source) }
		}
		// A key's fill, its key source when it's keyed by one, and its mask as a source: 4010, 4020 … by keyer through all
		// the mix effects, 5010 … for downstream keys.
		func add(_ key: Key, _ me: Int, _ keyer: Int) {
			let earlier = keys.filter { $0.key < me }.map(\.value.count).reduce(0, +)
			add([key.fill] + (key.type == 0 ? [key.cut] : []) + [UInt16(4010 + (earlier + keyer) * 10)])
		}
		func inside(_ source: UInt16) {
			switch source {
			case 10010 ... 10049 where source % 10 <= 1:
				let me = Int(source - 10010) / 10
				let transition = transitions[me], previewOnly = previewTransition.contains(me)
				if source % 10 == 0 {
					let running = transition.flatMap { $0.previewOnly ? nil : $0 }
					add([program[me], running.map { $0.selection & 1 != 0 } == true ? preview[me] : nil].compactMap { $0 })
					for (keyer, key) in (keys[me] ?? []).enumerated() where key.onAir || running.map({ $0.selection & (2 << keyer) != 0 }) == true { add(key, me, keyer) }
					if me == 0 {
						for (n, key) in downstreamKeys.enumerated() where key.amount > 0 { add([key.fill, key.cut, UInt16(5010 + n * 10)]) }
					}
				} else {
					add([previewOnly ? program[me] : preview[me]].compactMap { $0 })
					for (keyer, key) in keysOnPreview(me) { add(key, me, keyer) }
					if me == 0 {
						for (n, key) in downstreamKeys.enumerated() where key.onPreview { add([key.fill, key.cut, UInt16(5010 + n * 10)]) }
					}
				}
			case 6000 ... 6001:
				guard let superSource = superSources[Int(source - 6000)] else { return }
				add([superSource.art] + (superSource.artInFront ? [superSource.artCut] : []) + superSource.boxes.map(\.source))
			default: break
			}
		}
		inside(output)
		return found
	}

	private mutating func addKeys(_ state: SwitcherState) {
		// KeBP: mix effect, keyer, type, -, can fly, fly enabled, fill (UInt16), key (UInt16). KeOn: mix effect, keyer, on air.
		for properties in state.all("KeBP") where properties.count >= 10 {
			let (me, keyer) = (properties[0], properties[1])
			var key = Key(type: properties[2], fill: UInt16(properties.integer(at: Slot(6, 2))), cut: UInt16(properties.integer(at: Slot(8, 2))),
			              onAir: state["KeOn", UInt64(me), UInt64(keyer)].map { $0.count > 2 && $0[2] != 0 } ?? false)
			// KeBP (on): mask on at 10, then its top, bottom, left and right (Int16, 1000 is one unit).
			if properties.count >= 20, properties[10] != 0 { key.mask = Self.mask(properties, at: 12) }
			// KeDV: mix effect, keyer, -, -, size x, size y (UInt32, 1000 is full), position x, y (Int32, 1000 is one unit),
			// rotation, border on, shadow on, bevel, -, outer and inner width (UInt16, 100 is one unit), outer, inner and
			// bevel softness, bevel position, opacity (0 … 100), -, hue (tenths of a degree), saturation and luma (0 … 1000),
			// light source, mask on at 47, then how much is cut off its top, bottom, left and right (UInt16, 1000 is one
			// unit of the full picture: 18 top to bottom, 32 across).
			if key.type == 3, let dve = state["KeDV", UInt64(me), UInt64(keyer)], dve.count >= 20 {
				key.width = Double(dve.integer(at: Slot(4, 4))) / 1000
				key.height = Double(dve.integer(at: Slot(8, 4))) / 1000
				key.x = Double(dve.signed(at: Slot(12, 4))) / 1000
				key.y = Double(dve.signed(at: Slot(16, 4))) / 1000
				key.mask = nil
				if dve.count >= 56, dve[47] != 0 { key.crop = Self.crop(dve, at: 48) }
				if dve.count >= 44, dve[24] != 0 {
					key.border = Self.border(dve, widths: 28, opacity: Double(min(100, dve[36])) / 100, colour: 38)
				}
			}
			// KePt: mix effect, keyer, style, -, size, symmetry, softness, position x, y (UInt16, 0 … 10000), invert.
			if key.type == 2, let pattern = state["KePt", UInt64(me), UInt64(keyer)], pattern.count >= 15 {
				key.pattern = Pattern(pattern, style: 2, size: 4, symmetry: 6, softness: 8, x: 10, y: 12, invert: 14)
			}
			// KeLm: mix effect, keyer, pre-multiplied, -, clip, gain (0 … 1000), invert.
			if key.type == 0, let luma = state["KeLm", UInt64(me), UInt64(keyer)], luma.count >= 9 { key.luma = LumaKey(luma, preMultiplied: 2, clip: 4) }
			if key.type == 1 { Self.addChroma(to: &key, state, [UInt64(me), UInt64(keyer)]) }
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
			// DskP: keyer, tie, rate, pre-multiplied, clip, gain, invert, mask on at 9, then its top, bottom, left and right.
			let properties = state["DskP", keyer] ?? []
			// Tied, it mixes with M/E 1's transition, at that transition's position; a preview transition ignores the tie.
			let tied = properties.count > 1 && properties[1] != 0 && !previewTransition.contains(0)
			if tied, let transition = transitions[0], status.count > 4, status[2] != 0 {
				amount = status[4] != 0 ? transition.position : 1 - transition.position
			}
			let mask = properties.count >= 18 && properties[9] != 0 ? Self.mask(properties, at: 10) : nil
			downstreamKeys.append(DownstreamKey(fill: UInt16(sources.integer(at: Slot(2, 2))), cut: UInt16(sources.integer(at: Slot(4, 2))),
			                                    amount: amount, onPreview: tied && (amount == 0 || (transitions[0] != nil && status[4] != 0)), mask: mask, luma: properties.count >= 9 ? LumaKey(properties, preMultiplied: 3, clip: 4) : LumaKey()))
		}
		// SSrc: SuperSource, -, art fill, art key (UInt16), art option (0 behind, 1 in front), pre-multiplied, clip, gain
		// (0 … 1000), invert.
		for properties in state.all("SSrc") where properties.count >= 7 {
			let id = Int(properties[0])
			// SSBP: SuperSource, box, enabled, -, source (UInt16), x, y (Int16, 100 is one unit), size (UInt16, 1000 is full),
			// cropped, -, then how much is cut off its top, bottom, left and right (UInt16, 1000 is one unit of the source).
			// Its border is every box's, or on newer switchers a box has its own.
			// SSBd: SuperSource, border on, bevel, -, outer and inner width (UInt16, 100 is one unit), softness …, hue,
			// saturation, luma at 12.
			let border = state["SSBd", UInt64(id)].flatMap { $0.count >= 18 && $0[1] != 0 ? Self.border($0, widths: 4, opacity: 1, colour: 12) : nil }
			let boxes = state.all("SSBP").filter { $0.count >= 12 && Int($0[0]) == id && $0[2] != 0 }.map {
				Box(source: UInt16($0.integer(at: Slot(4, 2))), x: Double($0.signed(at: Slot(6, 2))) / 100,
				    y: Double($0.signed(at: Slot(8, 2))) / 100, size: Double($0.integer(at: Slot(10, 2))) / 1000,
				    crop: $0.count >= 22 && $0[12] != 0 ? Self.crop($0, at: 14) : nil,
				    border: border ?? state["SSSB", UInt64(id), UInt64($0[1])].flatMap(Self.boxBorder))
			}
			superSources[id] = SuperSource(art: UInt16(properties.integer(at: Slot(2, 2))), artCut: UInt16(properties.integer(at: Slot(4, 2))),
			                               artInFront: properties[6] != 0, artKey: properties.count >= 13 ? LumaKey(properties, preMultiplied: 7, clip: 8) : LumaKey(),
			                               boxes: boxes)
		}
	}
}

extension SwitcherPicture {
	static func addChroma(to key: inout Key, _ state: SwitcherState, _ index: [UInt64]) {
		// KACk: mix effect, keyer, foreground, background, key edge, spill, flare (0 … 1000), brightness, contrast (-1000 …
		// 1000), saturation (0 … 2000), red, green, blue (-1000 … 1000). KACC: mix effect, keyer, sampling, preview, the
		// sample box's x, y (1000 is one unit) and size (10000 is the picture height), then the key colour's Y, Cb and Cr
		// (10000 is full; Cb and Cr are centred on 5000).
		if let settings = state["KACk", index[0], index[1]], settings.count >= 24,
		   let cursor = state["KACC", index[0], index[1]], cursor.count >= 16 {
			let level = { (at: Int) in Double(settings.integer(at: Slot(at, 2))) / 1000 }
			let adjustment = { (at: Int) in Double(settings.signed(at: Slot(at, 2))) / 1000 }
			var chroma = ChromaKey(cb: Double(cursor.integer(at: Slot(12, 2))) / 10000 - 0.5, cr: Double(cursor.integer(at: Slot(14, 2))) / 10000 - 0.5)
			(chroma.foreground, chroma.background, chroma.edge, chroma.spill, chroma.flare) = (level(2), level(4), level(6), level(8), level(10))
			(chroma.brightness, chroma.contrast, chroma.saturation) = (adjustment(12), adjustment(14), level(16))
			(chroma.red, chroma.green, chroma.blue) = (adjustment(18), adjustment(20), adjustment(22))
			key.chroma = chroma
			if cursor[2] != 0 {
				key.sample = Sample(x: Double(cursor.signed(at: Slot(4, 2))) / 1000, y: Double(cursor.signed(at: Slot(6, 2))) / 1000,
				                    size: Double(cursor.integer(at: Slot(8, 2))) / 10000)
			}
			key.previewed = cursor[3] != 0
		} else if let old = state["KeCk", index[0], index[1]], old.count >= 11 {
			// The older keyer. KeCk: mix effect, keyer, hue (tenths of a degree), gain, Y suppress, lift (0 … 1000), narrow.
			// ponytail: the hue is taken as an HSB hue, gain as the background level and lift as the foreground level.
			let hue = Double(old.integer(at: Slot(2, 2))) / 600
			let part = { (shift: Double) in min(1, max(0, abs((hue + shift).truncatingRemainder(dividingBy: 6) - 3) - 1)) }
			let colour = ChromaKey.yCbCr(red: part(0), green: part(4), blue: part(2))
			var chroma = ChromaKey(cb: colour.cb, cr: colour.cr)
			chroma.background = Double(old.integer(at: Slot(4, 2))) / 1000
			chroma.foreground = Double(old.integer(at: Slot(8, 2))) / 1000
			chroma.edge = old[10] != 0 ? 0 : 0.5
			key.chroma = chroma
		}
	}

	/// Top, bottom, left and right edges (Int16, 1000 is one unit) at `offset`.
	static func mask(_ data: [UInt8], at offset: Int) -> Mask {
		let edge = { (i: Int) in Double(data.signed(at: Slot(offset + i * 2, 2))) / 1000 }
		return Mask(top: edge(0), bottom: edge(1), left: edge(2), right: edge(3))
	}

	/// How much is cut off the top, bottom, left and right (UInt16, 1000 is one unit; the picture is 18 by 32) at `offset`.
	static func crop(_ data: [UInt8], at offset: Int) -> Crop {
		let edge = { (i: Int, units: Double) in min(1, Double(data.integer(at: Slot(offset + i * 2, 2))) / 1000 / units) }
		return Crop(top: edge(0, 18), bottom: edge(1, 18), left: edge(2, 32), right: edge(3, 32))
	}

	/// Outer and inner widths (UInt16, 100 is one unit of 18 top to bottom) at `widths`; hue (tenths of a degree),
	/// saturation and luma (0 … 1000) at `colour`.
	static func border(_ data: [UInt8], widths: Int, opacity: Double, colour: Int) -> Border {
		let width = { (i: Int) in Double(data.integer(at: Slot(widths + i * 2, 2))) / 100 / 18 }
		let value = { (i: Int) in Double(data.integer(at: Slot(colour + i * 2, 2))) }
		return Border(outer: (width(0), width(0)), inner: Crop(top: width(1), bottom: width(1), left: width(1), right: width(1)),
		              hue: value(0) / 3600, saturation: value(1) / 1000, luma: value(2) / 1000, opacity: opacity)
	}

	/// A SuperSource box's own border, or nil when it's off. SSSB: SuperSource, box, on, -, outer width of its sides and of
	/// its top and bottom, inner width left, right, top and bottom (UInt16, 4096 is one unit of 18 top to bottom), hue,
	/// saturation, luma at 16. Read from BMDSwitcherAPI's IBMDSwitcherSuperSourceBoxBorder.
	static func boxBorder(_ data: [UInt8]) -> Border? {
		guard data.count >= 22, data[2] != 0 else { return nil }
		let width = { (i: Int) in Double(data.integer(at: Slot(4 + i * 2, 2))) / 4096 / 18 }
		let value = { (i: Int) in Double(data.integer(at: Slot(16 + i * 2, 2))) }
		return Border(outer: (width(0), width(1)), inner: Crop(top: width(4), bottom: width(5), left: width(2), right: width(3)),
		              hue: value(0) / 3600, saturation: value(1) / 1000, luma: value(2) / 1000, opacity: 1)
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
