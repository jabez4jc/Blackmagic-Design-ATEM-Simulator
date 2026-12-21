extension SwitcherPicture {
	/// How a keyer cuts its fill from its key source: a pre-multiplied key is the key source's level itself; otherwise
	/// what's above `clip` shows, `gain` hardening the edge. Clip and gain are 0 … 1.
	public struct LumaKey {
		public var preMultiplied = true, clip = 0.5, gain = 0.7, invert = false

		public init() {}

		/// Pre-multiplied (a byte), then clip and gain (UInt16, 0 … 1000) and invert from `clip`.
		init(_ data: [UInt8], preMultiplied: Int, clip: Int) {
			self.preMultiplied = data[preMultiplied] != 0
			self.clip = Double(data.integer(at: Slot(clip, 2))) / 1000
			gain = Double(data.integer(at: Slot(clip + 2, 2))) / 1000
			invert = data[clip + 4] != 0
		}
	}

	/// A wipe or pattern key shape. Style (atem-connection's Pattern): 0 left to right bar, 1 top to bottom bar,
	/// 2 horizontal barn door, 3 vertical barn door, 4 corners in four box, 5 rectangle iris, 6 diamond iris, 7 circle iris,
	/// 8 … 11 top left, top right, bottom right and bottom left box, 12 … 15 top, right, bottom and left centre box,
	/// 16 top left and 17 top right diagonal. Size, symmetry and softness are 0 … 1; the centre is a fraction of the
	/// picture from its top left corner.
	public struct Pattern {
		public var style: UInt8, size: Double, symmetry = 0.5, softness = 0.0, x = 0.5, y = 0.5, invert = false

		public init(style: UInt8, size: Double) { (self.style, self.size) = (style, size) }

		/// Fields at the given offsets, sizes and positions as UInt16 (0 … 10000).
		init(_ data: [UInt8], style: Int, size: Int, symmetry: Int, softness: Int, x: Int, y: Int, invert: Int?) {
			let value = { (offset: Int) in Double(data.integer(at: Slot(offset, 2))) / 10000 }
			self.style = data[style]
			self.size = value(size)
			(self.symmetry, self.softness, self.x, self.y) = (value(symmetry), value(softness), value(x), value(y))
			self.invert = invert.map { data[$0] != 0 } ?? false
		}
	}

	/// A mix effect's transition in progress: how far it has gone (0 … 1), its style (0 mix, 1 dip, 2 wipe, 3 DVE,
	/// 4 stinger), what it takes (bit 0 background, bit n keyer n - 1) and the settings of its style.
	public struct Transition {
		public var position: Double, style: UInt8 = 0, selection: UInt8 = 1
		/// A preview transition runs on preview, leaving program as it is.
		public var previewOnly = false
		/// Dip: the source it dips through.
		public var dip: UInt16 = 0
		/// Wipe: its shape (grown to `position`), border width (fraction of the picture height) and source.
		public var wipe: Pattern, border = 0.0, borderSource: UInt16 = 0
		/// DVE: atem-connection's DVEEffect (0 … 7 swoosh, 8 … 15 spin, 16 … 23 squeeze, 24 … 31 push, 32 … 34 graphic).
		public var effect: UInt8 = 0
		/// DVE graphic effects: the graphic's fill and key sources, whether it's keyed (otherwise its fill shows whole) and how.
		public var graphic: (fill: UInt16, cut: UInt16, keyed: Bool) = (0, 0, false)
		public var graphicKey = LumaKey()
		/// Wipe and DVE: run backwards.
		public var reverse = false
		/// Stinger: the media player whose clip plays, frames (preroll, clip duration, trigger point, mix rate) and its key.
		public var stinger = (player: 0, preroll: 0, duration: 25, trigger: 12, mixRate: 1)
		public var stingerKey = LumaKey()

		public init(position: Double) { self.position = position; wipe = Pattern(style: 0, size: position) }

		init(_ state: SwitcherState, me: UInt64, position: Double) {
			self.init(position: position)
			// TrSS: mix effect, style, selection.
			if let styles = state["TrSS", me], styles.count >= 3 { (style, selection) = (styles[1], styles[2]) }
			// TrPr: mix effect, preview transition on.
			previewOnly = state["TrPr", me].map { $0.count > 1 && $0[1] != 0 } ?? false
			// TDpP: mix effect, rate, input (UInt16).
			if let dip = state["TDpP", me], dip.count >= 4 { self.dip = UInt16(dip.integer(at: Slot(2, 2))) }
			// TWpP: mix effect, rate, pattern, -, border width, border input, symmetry, border softness, x, y (UInt16, 0 …
			// 10000 but the input), reverse, flip-flop.
			if let wipe = state["TWpP", me], wipe.count >= 17 {
				self.wipe = Pattern(wipe, style: 2, size: 4, symmetry: 8, softness: 10, x: 12, y: 14, invert: nil)
				self.wipe.size = position
				border = Double(wipe.integer(at: Slot(4, 2))) / 10000 * 0.1
				borderSource = UInt16(wipe.integer(at: Slot(6, 2)))
				reverse = wipe[16] != 0
			}
			// TDvP: mix effect, rate, logo rate, style, fill, key (UInt16), key on, pre-multiplied, clip, gain, invert, reverse.
			if style == 3, let dve = state["TDvP", me], dve.count >= 16 {
				(effect, reverse) = (dve[3], dve[15] != 0)
				graphic = (UInt16(dve.integer(at: Slot(4, 2))), UInt16(dve.integer(at: Slot(6, 2))), dve[8] != 0)
				graphicKey = LumaKey(dve, preMultiplied: 9, clip: 10)
			}
			// TStP: mix effect, media player (1 is the first), pre-multiplied, -, clip, gain, invert, -, preroll, clip duration, trigger point,
			// mix rate (UInt16 frames).
			if let stinger = state["TStP", me], stinger.count >= 18 {
				let frames = { (offset: Int) in Int(stinger.integer(at: Slot(offset, 2))) }
				self.stinger = (max(0, Int(stinger[1]) - 1), frames(10), max(1, frames(12)), frames(14), max(1, frames(16)))
				stingerKey = LumaKey(stinger, preMultiplied: 2, clip: 4)
			}
		}
	}
}
