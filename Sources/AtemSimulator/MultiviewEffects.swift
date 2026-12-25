import SwiftUI
import CoreImage
import Simulation

/// Keying, patterns and transitions, drawn the way a switcher composites them.
extension MultiviewPainter {
	/// Without a working colour space, so a key's clip and gain work on the picture's levels, as in a switcher, and not on linear light.
	private static let imageContext = CIContext(options: [.workingColorSpace: NSNull()])

	// MARK: Keys

	/// `source` as one picture: what limits `context` (a matte, a soft pattern, its opacity) applies to it once, and not to
	/// each thing it's made of, which would let too little of what's behind through.
	func drawWhole(_ source: UInt16, in rect: CGRect, context: GraphicsContext, depth: Int) {
		context.drawLayer { draw(source, in: rect, context: &$0, depth: depth) }
	}

	/// `fill` cut by `cut`: what was uploaded to a media player is cut by its own alpha when the key is pre-multiplied;
	/// anything else by its key source's level (pre-multiplied) or by clip and gain.
	func drawKeyed(_ fill: UInt16, cut: UInt16, key: SwitcherPicture.LumaKey, in rect: CGRect, context: inout GraphicsContext, depth: Int) {
		var cut = cut
		if (3010 ... 3049).contains(fill), fill % 10 == 0, cut == fill + 1 {
			let image = media(Int(fill - 3010) / 10)
			if let image, key.preMultiplied, !key.invert { return fit(image, in: rect, context: context) }
			// Nothing uploaded: the panel naming the fill cuts itself, or its name and the key's would run into each other.
			if image == nil { cut = fill }
		}
		guard let matte = matte(cut, key: key, depth: depth + 1) else { return }
		if key.preMultiplied {
			// The fill has been multiplied by the key already, so it isn't again; what's brighter than its key stops at it.
			guard let fill = raster(fill, depth: depth + 1) else { return }
			let keyed = CIImage(cgImage: fill).applyingFilter("CIMinimumCompositing", parameters: [kCIInputBackgroundImageKey: matte])
			guard let image = Self.imageContext.createCGImage(keyed, from: matte.extent) else { return }
			return context.draw(Image(decorative: image, scale: 1), in: rect)
		}
		guard let image = Self.imageContext.createCGImage(matte, from: matte.extent) else { return }
		var layer = context
		layer.clipToLayer { $0.draw(Image(decorative: image, scale: 1), in: rect) }
		drawWhole(fill, in: rect, context: layer, depth: depth + 1)
	}

	/// White, as opaque as `cut` keys: its luma through clip and gain, or as it is for a pre-multiplied key.
	private func matte(_ cut: UInt16, key: SwitcherPicture.LumaKey, depth: Int) -> CIImage? {
		guard let image = raster(cut, depth: depth) else { return nil }
		// ponytail: a straight ramp from clip over (1 - gain), not Blackmagic's curve.
		let slope = key.preMultiplied ? 1 : 1 / max(0.02, 1 - key.gain), clip = key.preMultiplied ? 0 : key.clip
		let sign = key.invert ? -1.0 : 1.0
		let luma = CIVector(x: 0.2126 * slope * sign, y: 0.7152 * slope * sign, z: 0.0722 * slope * sign, w: 0)
		let input = CIImage(cgImage: image)
		return input.applyingFilter("CIColorMatrix", parameters: [
			"inputRVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: 0, z: 0, w: 0),
			"inputBVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputAVector": luma,
			"inputBiasVector": CIVector(x: 1, y: 1, z: 1, w: key.invert ? 1 + clip * slope : -clip * slope),
		]).applyingFilter("CIColorClamp").cropped(to: input.extent)  // inverted, it's opaque outside the picture too, without end
	}

	// MARK: Patterns

	/// Limits `context` to a pattern, softened at its edge, or to everything outside it when inverted.
	func clip(_ context: inout GraphicsContext, to pattern: SwitcherPicture.Pattern, in rect: CGRect) {
		let shape = path(pattern, in: rect)
		context.clipToLayer { layer in
			if pattern.softness > 0 { layer.addFilter(.blur(radius: pattern.softness * rect.height * 0.08)) }
			if pattern.invert {
				var outside = Path(rect.insetBy(dx: -rect.width, dy: -rect.height))
				outside.addPath(shape)
				layer.fill(outside, with: .color(.white), style: FillStyle(eoFill: true))
			} else {
				layer.fill(shape, with: .color(.white))
			}
		}
	}

	/// A pattern's shape: at size 1 it covers the whole picture from wherever its centre is.
	func path(_ pattern: SwitcherPicture.Pattern, in rect: CGRect) -> Path {
		let (s, w, h) = (min(1, max(0, pattern.size)), rect.width, rect.height)
		let (cx, cy) = (rect.minX + pattern.x * w, rect.minY + pattern.y * h)
		let (reachX, reachY) = (max(pattern.x, 1 - pattern.x) * w, max(pattern.y, 1 - pattern.y) * h)
		// Symmetry above a half widens the shape, below it makes it taller, never smaller than covering.
		let (wide, tall) = (1 + max(0, pattern.symmetry - 0.5) * 2, 1 + max(0, 0.5 - pattern.symmetry) * 2)
		switch pattern.style {
		case 0: return Path(CGRect(x: rect.minX, y: rect.minY, width: s * w, height: h))
		case 1: return Path(CGRect(x: rect.minX, y: rect.minY, width: w, height: s * h))
		case 2: return Path(CGRect(x: cx - s * reachX, y: rect.minY, width: 2 * s * reachX, height: h))
		case 3: return Path(CGRect(x: rect.minX, y: cy - s * reachY, width: w, height: 2 * s * reachY))
		case 4:
			var corners = Path()
			let (bw, bh) = (s * w / 2 * wide, s * h / 2 * tall)
			for (x, y) in [(rect.minX, rect.minY), (rect.maxX - bw, rect.minY), (rect.minX, rect.maxY - bh), (rect.maxX - bw, rect.maxY - bh)] {
				corners.addRect(CGRect(x: x, y: y, width: bw, height: bh))
			}
			return corners
		case 5: return Path(CGRect(x: cx - s * reachX * wide, y: cy - s * reachY * tall, width: 2 * s * reachX * wide, height: 2 * s * reachY * tall))
		case 6:
			let (dx, dy) = (2 * s * reachX * wide, 2 * s * reachY * tall)
			return Path { $0.addLines([CGPoint(x: cx, y: cy - dy), CGPoint(x: cx + dx, y: cy), CGPoint(x: cx, y: cy + dy), CGPoint(x: cx - dx, y: cy)]); $0.closeSubpath() }
		case 7:
			let radius = s * (reachX * reachX + reachY * reachY).squareRoot()
			return Path(ellipseIn: CGRect(x: cx - radius * wide, y: cy - radius * tall, width: 2 * radius * wide, height: 2 * radius * tall))
		case 8 ... 11:
			let (bw, bh) = (s * w, s * h)
			let x = pattern.style == 9 || pattern.style == 10 ? rect.maxX - bw : rect.minX
			let y = pattern.style >= 10 ? rect.maxY - bh : rect.minY
			return Path(CGRect(x: x, y: y, width: bw, height: bh))
		case 12: return Path(CGRect(x: cx - s * reachX, y: rect.minY, width: 2 * s * reachX, height: s * h))
		case 13: return Path(CGRect(x: rect.maxX - s * w, y: cy - s * reachY, width: s * w, height: 2 * s * reachY))
		case 14: return Path(CGRect(x: cx - s * reachX, y: rect.maxY - s * h, width: 2 * s * reachX, height: s * h))
		case 15: return Path(CGRect(x: rect.minX, y: cy - s * reachY, width: s * w, height: 2 * s * reachY))
		default:
			let corner = pattern.style == 17 ? CGPoint(x: rect.maxX, y: rect.minY) : CGPoint(x: rect.minX, y: rect.minY)
			let across = pattern.style == 17 ? -2 * s * w : 2 * s * w
			return Path { $0.addLines([corner, CGPoint(x: corner.x + across, y: corner.y), CGPoint(x: corner.x, y: corner.y + 2 * s * h)]); $0.closeSubpath() }
		}
	}

	// MARK: Transitions

	/// The background going from `from` to `to`, part way through `transition`.
	func drawTransition(_ transition: SwitcherPicture.Transition, from: UInt16, to: UInt16, in rect: CGRect, context: inout GraphicsContext, depth: Int) {
		let p = transition.position
		switch transition.style {
		case 1:  // dip: to the dip source, then from it
			draw(p < 0.5 ? from : transition.dip, in: rect, context: &context, depth: depth)
			var over = context
			over.opacity = p < 0.5 ? p * 2 : (p - 0.5) * 2
			drawWhole(p < 0.5 ? transition.dip : to, in: rect, context: over, depth: depth)
		case 2:
			draw(from, in: rect, context: &context, depth: depth)
			var incoming = context
			clip(&incoming, to: wipeShape(transition), in: rect)
			drawWhole(to, in: rect, context: incoming, depth: depth)
		case 3 where transition.effect < 32:
			drawDVE(transition, from: from, to: to, in: rect, context: &context, depth: depth)
		case 3 where transition.effect <= 34:
			draw(from, in: rect, context: &context, depth: depth)
			var incoming = context
			incoming.clip(to: graphicWipe(transition, in: rect))
			draw(to, in: rect, context: &incoming, depth: depth)
		case 4:
			draw(from, in: rect, context: &context, depth: depth)
			var cut = context
			cut.opacity = stingerCut(transition)
			drawWhole(to, in: rect, context: cut, depth: depth)
		default:  // mix
			draw(from, in: rect, context: &context, depth: depth)
			var incoming = context
			incoming.opacity = p
			drawWhole(to, in: rect, context: incoming, depth: depth)
		}
	}

	/// Where the new picture shows during a wipe: the pattern opening, or backwards the old picture's shape closing.
	private func wipeShape(_ transition: SwitcherPicture.Transition) -> SwitcherPicture.Pattern {
		var wipe = transition.wipe
		if transition.reverse { wipe.size = 1 - transition.position; wipe.invert = true } else { wipe.size = transition.position }
		return wipe
	}

	/// How far a stinger has cut to the new picture (0 … 1): at its trigger point, over its mix rate.
	private func stingerCut(_ transition: SwitcherPicture.Transition) -> Double {
		let elapsed = transition.position * Double(transition.stinger.duration)
		return min(1, max(0, (elapsed - Double(transition.stinger.trigger)) / Double(transition.stinger.mixRate)))
	}

	/// A key the transition takes on (`on`) or off goes with the background: it wipes with the wipe, cuts at a stinger's
	/// trigger point, comes in after (or goes before) a dip's midpoint, moves with its picture in a DVE transition (cut
	/// where the other picture covers it), sweeps with a DVE graphic, and mixes otherwise.
	func transitionKey(_ context: inout GraphicsContext, _ transition: SwitcherPicture.Transition, on: Bool, in rect: CGRect) {
		let p = transition.position
		switch transition.style {
		case 1: context.opacity = on ? max(0, p * 2 - 1) : max(0, 1 - p * 2)
		case 2:
			var shape = wipeShape(transition)
			if !on { shape.invert.toggle() }
			clip(&context, to: shape, in: rect)
		case 4:
			let cut = stingerCut(transition)
			context.opacity = on ? cut : 1 - cut
		case 3 where (32 ... 34).contains(transition.effect):
			let sweep = graphicWipe(transition, in: rect)
			if on {
				context.clip(to: sweep)
			} else {
				var rest = Path(rect)
				rest.addPath(sweep)
				context.clip(to: rest, style: FillStyle(eoFill: true))
			}
		case 3 where transition.effect < 32:
			let places = dvePlacements(transition, in: rect)
			let (own, other) = on ? (places.to, places.from) : (places.from, places.to)
			if on != places.newOnTop {
				var uncovered = Path(rect)
				uncovered.addPath(other.outline)
				context.clip(to: uncovered, style: FillStyle(eoFill: true))
			}
			place(&context, own, from: rect)
		default: context.opacity = on ? p : 1 - p
		}
	}

	/// Where the new picture shows during a DVE graphic effect: a spin sweeps round from twelve o'clock (clockwise or
	/// not), a logo wipe sweeps across from the left (from the right backwards).
	private func graphicWipe(_ transition: SwitcherPicture.Transition, in rect: CGRect) -> Path {
		let p = transition.position
		if transition.effect == 34 {
			let edge = rect.width * (transition.reverse ? 1 - p : p)
			return Path(transition.reverse ? CGRect(x: rect.minX + edge, y: rect.minY, width: rect.width - edge, height: rect.height)
			                               : CGRect(x: rect.minX, y: rect.minY, width: edge, height: rect.height))
		}
		let clockwise = (transition.effect == 32) != transition.reverse
		let radius = (rect.width * rect.width + rect.height * rect.height).squareRoot()
		let centre = CGPoint(x: rect.midX, y: rect.midY)
		return Path { path in
			path.move(to: centre)
			path.addArc(center: centre, radius: radius, startAngle: .degrees(-90), endAngle: .degrees(-90 + (clockwise ? 360 : -360) * p), clockwise: !clockwise)
			path.closeSubpath()
		}
	}

	/// A DVE graphic effect's graphic: on the logo wipe's edge, or spinning in the middle, a third of the picture high.
	private func drawGraphic(_ transition: SwitcherPicture.Transition, in rect: CGRect, context: inout GraphicsContext, depth: Int) {
		let p = transition.position, side = rect.height / 3
		var layer = context
		if transition.effect == 34 {
			let x = rect.minX + rect.width * (transition.reverse ? 1 - p : p)
			layer.translateBy(x: x - rect.midX, y: 0)
		} else {
			let turn = ((transition.effect == 32) != transition.reverse ? 360.0 : -360) * p
			layer.translateBy(x: rect.midX, y: rect.midY)
			layer.rotate(by: .degrees(turn))
			layer.translateBy(x: -rect.midX, y: -rect.midY)
		}
		// The graphic is the whole picture's fill and key, scaled into a box in the middle.
		let box = CGRect(x: rect.midX - side * 8 / 9, y: rect.midY - side / 2, width: side * 16 / 9, height: side)
		layer.clip(to: Path(box))
		if transition.graphic.keyed {
			drawKeyed(transition.graphic.fill, cut: transition.graphic.cut, key: transition.graphicKey, in: box, context: &layer, depth: depth)
		} else {
			draw(transition.graphic.fill, in: box, context: &layer, depth: depth)
		}
	}

	/// What a transition puts over the background and the keys it takes: a wipe's border and a stinger's clip.
	func drawTransitionOverlay(_ transition: SwitcherPicture.Transition, in rect: CGRect, context: inout GraphicsContext, depth: Int) {
		let p = transition.position
		if transition.style == 2, transition.border > 0, p > 0, p < 1 {
			var border = context
			border.clip(to: path(wipeShape(transition), in: rect).strokedPath(StrokeStyle(lineWidth: transition.border * rect.height * 2)))
			draw(transition.borderSource, in: rect, context: &border, depth: depth)
		}
		if transition.style == 3, (32 ... 34).contains(transition.effect), p > 0, p < 1 {
			drawGraphic(transition, in: rect, context: &context, depth: depth)
		}
		if transition.style == 4 {
			let elapsed = p * Double(transition.stinger.duration)
			drawStinger(transition, frame: transition.stinger.preroll + Int(elapsed), elapsed: elapsed, in: rect, context: &context)
		}
	}

	/// Where a picture is during a DVE transition: drawn into `frame`, turned by `turn` degrees about its middle.
	struct Placement {
		var frame: CGRect, turn = 0.0
		/// The area it covers.
		var outline: Path {
			Path(frame).applying(CGAffineTransform(translationX: frame.midX, y: frame.midY).rotated(by: turn * .pi / 180)
				.translatedBy(x: -frame.midX, y: -frame.midY))
		}
	}

	/// Where the old and new pictures are part way through a DVE transition, and whether the new one is on top.
	/// Swoosh flies the new picture in from a side, spin turns it in from a corner, squeeze shrinks the old one into a
	/// side and push slides both. Backwards, the old picture does the moving, the other way.
	/// ponytail: straight-line moves, no motion curves.
	private func dvePlacements(_ transition: SwitcherPicture.Transition, in rect: CGRect) -> (from: Placement, to: Placement, newOnTop: Bool) {
		let sides: [(x: Double, y: Double)] = [(-1, -1), (0, -1), (1, -1), (-1, 0), (1, 0), (-1, 1), (0, 1), (1, 1)]
		let corners: [(x: Double, y: Double)] = [(-1, -1), (1, -1), (-1, 1), (1, 1)]
		let effect = Int(transition.effect), reverse = transition.reverse
		let p = reverse ? 1 - transition.position : transition.position
		func box(scale: Double, towards side: (x: Double, y: Double), by amount: Double) -> CGRect {
			CGRect(x: rect.midX - rect.width * scale / 2 + side.x * amount * rect.width, y: rect.midY - rect.height * scale / 2 + side.y * amount * rect.height,
			       width: rect.width * scale, height: rect.height * scale)
		}
		let whole = Placement(frame: rect)
		switch effect {
		case 0 ..< 16:  // swoosh, spin: the moving picture (the new one, backwards the old) grows in over the other
			let side = effect < 8 ? sides[effect] : corners[(effect - 8) % 4]
			let turn = effect < 8 ? 0 : (1 - p) * (effect < 12 ? -360 : 360)
			let moving = Placement(frame: box(scale: p, towards: side, by: (1 - p) * 0.75), turn: turn)
			return reverse ? (moving, whole, false) : (whole, moving, true)
		case 16 ..< 24:  // squeeze: the old picture (backwards the new) shrinks into a side, uncovering the other
			let shrinking = Placement(frame: box(scale: 1 - p, towards: sides[effect - 16], by: p / 2))
			return reverse ? (whole, shrinking, true) : (shrinking, whole, false)
		default:  // push: the new picture pushes the old one out
			let side = sides[effect - 24]
			let entering = Placement(frame: box(scale: 1, towards: side, by: 1 - p))
			let leaving = Placement(frame: box(scale: 1, towards: (-side.x, -side.y), by: p))
			return reverse ? (entering, leaving, true) : (leaving, entering, true)
		}
	}

	/// Moves `context` so what's drawn in `rect` lands on `placement`, cut to it.
	private func place(_ context: inout GraphicsContext, _ placement: Placement, from rect: CGRect) {
		context.clip(to: placement.outline)
		let frame = placement.frame
		guard frame.width > 0, frame.height > 0 else { return context.clip(to: Path()) }
		context.translateBy(x: frame.midX, y: frame.midY)
		context.rotate(by: .degrees(placement.turn))
		context.scaleBy(x: frame.width / rect.width, y: frame.height / rect.height)
		context.translateBy(x: -rect.midX, y: -rect.midY)
	}

	private func drawDVE(_ transition: SwitcherPicture.Transition, from: UInt16, to: UInt16, in rect: CGRect, context: inout GraphicsContext, depth: Int) {
		let places = dvePlacements(transition, in: rect)
		let layers = places.newOnTop ? [(from, places.from), (to, places.to)] : [(to, places.to), (from, places.from)]
		for (source, placement) in layers {
			var layer = context
			place(&layer, placement, from: rect)
			draw(source, in: rect, context: &layer, depth: depth)
		}
	}

	/// A stinger's clip over the picture, by its own transparency; without uploaded frames, the media player's picture
	/// covers the cut instead.
	private func drawStinger(_ transition: SwitcherPicture.Transition, frame: Int, elapsed: Double, in rect: CGRect, context: inout GraphicsContext) {
		let player = transition.stinger.player
		if let playing = picture.mediaPlayerClips[player], let frames = clips[playing.clip], !frames.isEmpty {
			// Pre-multiplied, the clip's own transparency cuts it; otherwise its key does, through clip and gain.
			let fill = UInt16(3010 + player * 10), key = transition.stingerKey
			if !key.preMultiplied || key.invert { return drawKeyed(fill, cut: fill + 1, key: key, in: rect, context: &context, depth: 1) }
			// The media player runs the clip, so its frame is the one ATEM Software Control shows too.
			let frame = playing.playing ? playing.frame : frame
			let order = frames.keys.sorted()
			let image = frames[order[min(max(0, frame), order.count - 1)]]!
			context.draw(Image(nsImage: image).resizable(), in: rect)
		} else {
			var cover = context
			let half = Double(transition.stinger.duration) / 2
			cover.opacity = max(0, 1 - abs(elapsed - Double(transition.stinger.trigger)) / max(1, half))
			drawWhole(UInt16(3010 + player * 10), in: rect, context: cover, depth: 1)
		}
	}
}
