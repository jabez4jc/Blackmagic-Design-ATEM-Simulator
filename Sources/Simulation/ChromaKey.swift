/// What a chroma keyer removes and how it colours what's left, applied a pixel at a time.
/// ponytail: a plain distance in Cb and Cr from the key colour, not Blackmagic's keyer, so edges differ from a switcher's.
public struct ChromaKey: Hashable {
	/// The key colour's chroma (BT.709, -0.5 … 0.5).
	public var cb: Double, cr: Double
	/// 0 … 1; the key edge is neutral at 0.5.
	public var foreground = 0.0, background = 0.0, edge = 0.5, spill = 0.0, flare = 0.0
	/// -1 … 1, and saturation 0 … 2.
	public var brightness = 0.0, contrast = 0.0, saturation = 1.0, red = 0.0, green = 0.0, blue = 0.0

	public init(cb: Double, cr: Double) { (self.cb, self.cr) = (cb, cr) }

	/// The keyed colour and how opaque it is, from an RGB colour (0 … 1).
	public func apply(red r: Double, green g: Double, blue b: Double) -> (red: Double, green: Double, blue: Double, alpha: Double) {
		var (y, u, v) = Self.yCbCr(red: r, green: g, blue: b)
		var alpha = 1.0
		let length = (cb * cb + cr * cr).squareRoot()
		if length > 0.02 {  // a grey key colour has no chroma to remove
			let (du, dv) = (cb / length, cr / length)
			let along = u * du + v * dv, across = abs(u * dv - v * du)
			// How much of the key colour the pixel is: 1 is the key colour itself.
			let keyness = max(0, along - 1.5 * across) / length
			// Screens are unevenly lit, so from about half the key colour up is removed, and there's a soft edge below that.
			let removed = min(1, max(0.1, 0.5 - 0.35 * background - 0.2 * (edge - 0.5)))
			let kept = max(0.02, removed - 0.45 * (1 - foreground))
			let t = min(1, max(0, (keyness - kept) / (removed - kept)))
			alpha = 1 - t * t * (3 - 2 * t)
			// Spill and flare take the key colour's cast off what's left.
			let cast = max(0, along - 0.5 * across) * spill + max(0, along) * flare * 0.5
			u -= du * min(cast, max(0, along))
			v -= dv * min(cast, max(0, along))
		}
		y = (y - 0.5) * (1 + contrast) + 0.5 + brightness / 2
		let colour = Self.rgb(y: y, cb: u * saturation, cr: v * saturation)
		let clamp = { (value: Double) in min(1, max(0, value)) }
		return (clamp(colour.red + red / 4), clamp(colour.green + green / 4), clamp(colour.blue + blue / 4), alpha)
	}

	/// BT.709: luma 0 … 1, chroma -0.5 … 0.5.
	public static func yCbCr(red: Double, green: Double, blue: Double) -> (y: Double, cb: Double, cr: Double) {
		let y = 0.2126 * red + 0.7152 * green + 0.0722 * blue
		return (y, (blue - y) / 1.8556, (red - y) / 1.5748)
	}

	static func rgb(y: Double, cb: Double, cr: Double) -> (red: Double, green: Double, blue: Double) {
		(y + 1.5748 * cr, y - 0.1873 * cb - 0.4681 * cr, y + 1.8556 * cb)
	}
}
