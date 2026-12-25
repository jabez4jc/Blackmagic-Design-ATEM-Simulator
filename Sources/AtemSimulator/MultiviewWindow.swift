import SwiftUI
import Simulation

/// One multiview output as the switcher would send it to its monitor: the configured layout, each window showing its
/// source's simulated feed, with labels and tally borders as configured. Program and preview follow switching,
/// transitions and fade to black; aux and clean feed windows show what they're routed to.
struct MultiviewWindow: View {
	@ObservedObject var model: SimulatorModel
	let index: Int

	var body: some View {
		Group {
			if let multiview = model.picture.multiviews.first(where: { $0.id == index }) {
				TimelineView(.animation(minimumInterval: 1 / 25)) { timeline in
					Canvas { context, size in
						MultiviewPainter(picture: model.picture, stills: model.stills, time: timeline.date.timeIntervalSinceReferenceDate, frames: model.feeds.frames, clips: model.clips)
							.paint(multiview, in: &context, size: size)
					}
				}
				.aspectRatio(16 / 9, contentMode: .fit)
			} else {
				Text("This model has no multiview \(index + 1).").foregroundStyle(.secondary)
			}
		}
		.frame(minWidth: 480, minHeight: 270)
		.background(Color.black)
		.navigationTitle("Multiview \(index + 1) · \(model.switcherModel.name)")
	}
}

/// Program, preview or an aux output full size, as on a monitor; program is the same picture still capture takes.
struct OutputWindow: View {
	@ObservedObject var model: SimulatorModel
	let source: UInt16
	let title: String

	var body: some View {
		let (width, height) = model.picture.frameSize
		TimelineView(.animation(minimumInterval: 1 / 25)) { timeline in
			Canvas { context, size in
				MultiviewPainter(picture: model.picture, stills: model.stills, time: timeline.date.timeIntervalSinceReferenceDate, frames: model.feeds.frames, clips: model.clips)
					.paintProgram(in: &context, size: size, source: source)
			}
		}
		.aspectRatio(CGFloat(width) / CGFloat(height), contentMode: .fit)
		.frame(minWidth: 480, minHeight: 270)
		.background(Color.black)
		.navigationTitle("\(title) · \(model.switcherModel.name)")
	}
}

struct MultiviewPainter {
	let picture: SwitcherPicture
	let stills: [UInt16: SimulatorModel.ShownStill]
	let time: Double
	/// The latest camera or video file frame of inputs that have one, in place of their test pictures.
	var frames = [UInt16: CGImage]()
	/// Uploaded clip frames, by clip and frame.
	var clips = [Int: [UInt16: NSImage]]()

	func paint(_ multiview: Multiview, in context: inout GraphicsContext, size: CGSize) {
		paint(multiview, in: CGRect(origin: .zero, size: size), context: &context, depth: 0)
	}

	private func paint(_ multiview: Multiview, in whole: CGRect, context: inout GraphicsContext, depth: Int) {
		context.fill(Path(whole), with: .color(.black))
		let overlays = picture.overlays[multiview.id] ?? [:]
		for (window, cellRect) in multiview.windowRects(in: whole.size) {
			let rect = cellRect.offsetBy(dx: whole.minX, dy: whole.minY)
			let source = multiview.windows[window]
			var cell = context
			cell.clip(to: Path(rect))
			draw(source, in: rect, context: &cell, depth: depth)
			let overlay = overlays[window] ?? (true, true)
			context.stroke(Path(rect.insetBy(dx: 0.5, dy: 0.5)), with: .color(.white.opacity(0.6)), lineWidth: 1)
			if overlay.border, let tally = tally(source) {
				context.stroke(Path(rect.insetBy(dx: 2, dy: 2)), with: .color(tally), lineWidth: 4)
			}
			if overlay.label { label(name(source), in: rect, context: &context) }
		}
	}

	/// Program (or another source, such as preview) of the first mix effect filling the whole picture.
	func paintProgram(in context: inout GraphicsContext, size: CGSize, source: UInt16 = 10010) {
		context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black))
		draw(source, in: CGRect(origin: .zero, size: size), context: &context)
	}

	// MARK: Tally and labels

	private func tally(_ source: UInt16) -> Color? {
		if source == 10010 || picture.onProgram.contains(source) { return .red }
		return source == 10011 || picture.onPreview.contains(source) ? .green : nil
	}

	private func name(_ source: UInt16) -> String {
		guard let names = picture.names[source] else { return "Source \(source)" }
		return names.long.isEmpty ? names.short : names.long
	}

	private func label(_ text: String, in rect: CGRect, context: inout GraphicsContext) {
		let size = max(9, min(18, rect.height * 0.07))
		let resolved = context.resolve(Text(text).font(.system(size: size, weight: .semibold)).foregroundColor(.white))
		let textSize = resolved.measure(in: rect.size)
		let box = CGRect(x: rect.midX - textSize.width / 2 - 6, y: rect.maxY - textSize.height - size * 0.8, width: textSize.width + 12, height: textSize.height + 4)
		context.fill(Path(roundedRect: box, cornerRadius: 2), with: .color(.black.opacity(0.7)))
		context.draw(resolved, at: CGPoint(x: box.midX, y: box.midY))
	}

	// MARK: Feeds

	/// Draws what `source` carries. `depth` stops routing loops (an aux showing itself …), past an aux showing M/E 1
	/// showing 2 showing 3 showing 4 showing an input.
	func draw(_ source: UInt16, in rect: CGRect, context: inout GraphicsContext, depth: Int = 0) {
		guard depth < 6 else { return }
		switch source {
		case 10010 ... 10049 where source % 10 <= 1:
			let me = Int(source - 10010) / 10
			source % 10 == 0 ? drawProgram(me, in: rect, context: &context, depth: depth) : drawPreview(me, in: rect, context: &context, depth: depth)
		case 7001 ... 7004:
			drawProgram(0, in: rect, context: &context, depth: depth, cleanFeed: Int(source - 7000))
		case 6000 ... 6001:
			drawSuperSource(Int(source - 6000), in: rect, context: &context, depth: depth)
		case 8001 ..< 9000:
			if let routed = picture.aux[source] { draw(routed, in: rect, context: &context, depth: depth + 1) }
		case 9001 ... 9004 where depth < 2:
			if let multiview = picture.multiviews.first(where: { $0.id == Int(source - 9001) }) { paint(multiview, in: rect, context: &context, depth: depth + 1) }
		case 4010 ... 4160 where source % 10 == 0, 5010 ... 5040 where source % 10 == 0:
			drawKeyMask(source, in: rect, context: &context, depth: depth)
		case 11001 ... 11099:
			draw(source - 11000, in: rect, context: &context, depth: depth + 1)
		case 0:
			context.fill(Path(rect), with: .color(.black))
		case 1000:
			colourBars(in: rect, context: &context)
		case 2001 ... 2002:
			let colour = picture.colours[Int(source - 2001)] ?? (0, 0, 0.5)
			context.fill(Path(rect), with: .color(Color(hue: colour.hue / 360, saturation: colour.saturation, brightness: colour.luma)))
		case 3010 ... 3049 where source % 10 <= 1:
			mediaPlayer(Int(source - 3010) / 10, key: source % 10 == 1, in: rect, context: &context)
		case 1 ... 999 where frames[source] != nil:
			let frame = frames[source]!
			let scale = max(rect.width / Double(frame.width), rect.height / Double(frame.height))
			let size = CGSize(width: Double(frame.width) * scale, height: Double(frame.height) * scale)
			var filled = context
			filled.clip(to: Path(rect))
			filled.draw(Image(decorative: frame, scale: 1), in: CGRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height))
		case 1 ... 999, 1301 ... 1399, 3210:
			testPicture(source, in: rect, context: &context)
		case 3211:  // the key of a computer's Thunderbolt picture, which has no transparency here
			context.fill(Path(rect), with: .color(.white))
		default:
			panel(name(source), in: rect, context: &context)
		}
	}

	/// Program: the background (going to preview during a transition that takes it), the upstream keys on air (those the
	/// transition takes on or off going with the background), what the transition puts over them (a wipe's border, a
	/// stinger), then on the first mix effect the downstream keys (a clean feed has only some), then fade to black. A
	/// preview transition runs on preview instead.
	private func drawProgram(_ me: Int, in rect: CGRect, context: inout GraphicsContext, depth: Int, cleanFeed: Int? = nil) {
		guard let program = picture.program[me] else { return }
		let transition = picture.transitions[me].flatMap { $0.previewOnly ? nil : $0 }
		drawBackground(program, transition: transition, me: me, in: rect, context: &context, depth: depth)
		drawKeys(me, transition: transition, in: rect, context: &context, depth: depth)
		if me == 0 {
			for key in picture.downstreamKeys.prefix(cleanFeed.map(picture.downstreamKeys(inCleanFeed:)) ?? .max) where key.amount > 0 {
				drawDownstreamKey(key, amount: key.amount, in: rect, context: &context, depth: depth)
			}
		}
		if let black = picture.fadeToBlack[me], black > 0 {
			context.fill(Path(rect), with: .color(.black.opacity(black)))
		}
	}

	private func drawDownstreamKey(_ key: SwitcherPicture.DownstreamKey, amount: Double, in rect: CGRect, context: inout GraphicsContext, depth: Int) {
		var layer = context
		layer.opacity = amount
		if let mask = key.mask { layer.clip(to: Path(area(mask, in: rect))) }
		drawKeyed(key.fill, cut: key.cut, key: key.luma, in: rect, context: &layer, depth: depth)
	}

	/// A key's mask as a source: white where the key shows, on black. 4010, 4020 … by keyer through all the mix effects,
	/// 5010 … for downstream keys.
	private func drawKeyMask(_ source: UInt16, in rect: CGRect, context: inout GraphicsContext, depth: Int) {
		context.fill(Path(rect), with: .color(.black))
		let n = Int(source % 1000) / 10 - 1
		var white = context
		if source >= 5000 {
			guard n < picture.downstreamKeys.count else { return }
			white.clipToLayer { drawDownstreamKey(picture.downstreamKeys[n], amount: 1, in: rect, context: &$0, depth: depth) }
		} else {
			let keys = picture.keys.sorted { $0.key < $1.key }.flatMap(\.value)
			guard n < keys.count else { return }
			white.clipToLayer { drawKey(keys[n], in: rect, context: &$0, depth: depth) }
		}
		white.fill(Path(rect), with: .color(.white))
	}

	private func drawBackground(_ program: UInt16, transition: SwitcherPicture.Transition?, me: Int, in rect: CGRect, context: inout GraphicsContext, depth: Int) {
		if let transition, transition.selection & 1 != 0, let preview = picture.preview[me] {
			drawTransition(transition, from: program, to: preview, in: rect, context: &context, depth: depth + 1)
		} else {
			draw(program, in: rect, context: &context, depth: depth + 1)
		}
	}

	private func drawKeys(_ me: Int, transition: SwitcherPicture.Transition?, in rect: CGRect, context: inout GraphicsContext, depth: Int) {
		for (keyer, key) in (picture.keys[me] ?? []).enumerated() {
			let moving = transition.map { $0.selection & (2 << keyer) != 0 } ?? false
			guard key.onAir || moving else { continue }
			var layer = context
			if moving, let transition { transitionKey(&layer, transition, on: !key.onAir, in: rect) }
			drawKey(key, in: rect, context: &layer, depth: depth)
		}
		if let transition { drawTransitionOverlay(transition, in: rect, context: &context, depth: depth + 1) }
	}

	/// Preview: its background with the keys that will be on air after the next transition. In preview transition mode,
	/// what's on program and the transition running on it.
	private func drawPreview(_ me: Int, in rect: CGRect, context: inout GraphicsContext, depth: Int) {
		guard let preview = picture.preview[me] else { return }
		if picture.previewTransition.contains(me), let program = picture.program[me] {
			let transition = picture.transitions[me]
			drawBackground(program, transition: transition, me: me, in: rect, context: &context, depth: depth)
			return drawKeys(me, transition: transition, in: rect, context: &context, depth: depth)
		}
		draw(preview, in: rect, context: &context, depth: depth + 1)
		let next = picture.nextKeys[me] ?? 0
		for (keyer, key) in (picture.keys[me] ?? []).enumerated() where key.previewed || key.onAir != (next & (1 << keyer) != 0) {
			drawKey(key, in: rect, context: &context, depth: depth)
		}
		if me == 0 {
			for key in picture.downstreamKeys where key.onPreview { drawDownstreamKey(key, amount: 1, in: rect, context: &context, depth: depth) }
		}
		// While a chroma key samples its colour, preview shows its fill with the sample box on it.
		for key in picture.keys[me] ?? [] {
			guard let box = key.sample else { continue }
			draw(key.fill, in: rect, context: &context, depth: depth + 1)
			context.stroke(Path(place(box, in: rect)), with: .color(.white), lineWidth: max(1, rect.width / 300))
		}
	}

	/// A DVE key sits in its box, cut by its mask, with its border (or a thin outline when it has none); a pattern key
	/// shows its fill through an ellipse; luma and chroma keys are keyed fills. Luma, chroma and pattern keys show only
	/// inside their mask when it's on.
	private func drawKey(_ key: SwitcherPicture.Key, in rect: CGRect, context: inout GraphicsContext, depth: Int) {
		var masked = context
		if let mask = key.mask { masked.clip(to: Path(area(mask, in: rect))) }
		switch key.type {
		case 3:
			let box = place(x: key.x, y: key.y, width: key.width, height: key.height, in: rect)
			let visible = cropped(box, by: key.crop)
			var layer = context
			layer.clip(to: Path(visible))
			drawWhole(key.fill, in: box, context: layer, depth: depth + 1)
			if let border = key.border {
				drawBorder(border, around: visible, height: rect.height, context: &context)
			} else {
				context.stroke(Path(visible), with: .color(.white.opacity(0.8)), lineWidth: max(1, rect.width / 400))
			}
		case 2:
			if let pattern = key.pattern { clip(&masked, to: pattern, in: rect) }
			drawWhole(key.fill, in: rect, context: masked, depth: depth + 1)
		default:
			if key.type == 1, let chroma = key.chroma {
				guard let keyed = raster(key.fill, depth: depth + 1).flatMap({ chroma.keyed($0) }) else { return }
				masked.draw(Image(decorative: keyed, scale: 1), in: rect)
			} else {
				drawKeyed(key.fill, cut: key.cut, key: key.luma, in: rect, context: &masked, depth: depth)
			}
		}
	}

	/// What `source` carries as an image, for keying and sampling.
	func raster(_ source: UInt16, depth: Int = 0) -> CGImage? {
		MainActor.assumeIsolated {
			let renderer = ImageRenderer(content: Canvas { context, size in draw(source, in: CGRect(origin: .zero, size: size), context: &context, depth: depth) }
				.frame(width: 640, height: 360))
			renderer.scale = 1
			return renderer.cgImage
		}
	}

	/// The average colour (RGB, 0 … 1) of `source` under a chroma key's sample box.
	func averageColour(of source: UInt16, in box: SwitcherPicture.Sample) -> (red: Double, green: Double, blue: Double)? {
		guard let image = raster(source) else { return nil }
		let area = place(box, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
			.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height)).integral
		guard let cropped = image.cropping(to: area) else { return nil }
		// Drawn into a single pixel, which averages the box.
		var pixel = [UInt8](repeating: 0, count: 4)
		pixel.withUnsafeMutableBytes { buffer in
			let context = CGContext(data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
			                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
			context?.interpolationQuality = .medium
			context?.draw(cropped, in: CGRect(x: 0, y: 0, width: 1, height: 1))
		}
		return (Double(pixel[0]) / 255, Double(pixel[1]) / 255, Double(pixel[2]) / 255)
	}

	private func place(_ box: SwitcherPicture.Sample, in rect: CGRect) -> CGRect {
		place(x: box.x, y: box.y, width: box.size * rect.height / rect.width, height: box.size, in: rect)
	}

	/// The area a mask lets through: its edges are in screen units (x ±16, y ±9, up positive).
	private func area(_ mask: SwitcherPicture.Mask, in rect: CGRect) -> CGRect {
		let x = { (edge: Double) in rect.midX + edge / 16 * rect.width / 2 }
		let y = { (edge: Double) in rect.midY - edge / 9 * rect.height / 2 }
		return CGRect(x: x(min(mask.left, mask.right)), y: y(max(mask.top, mask.bottom)),
		              width: abs(x(mask.right) - x(mask.left)), height: abs(y(mask.bottom) - y(mask.top)))
	}

	/// `frame` with a crop's share of it cut off each edge.
	private func cropped(_ frame: CGRect, by crop: SwitcherPicture.Crop?) -> CGRect {
		guard let crop else { return frame }
		let left = frame.width * crop.left, top = frame.height * crop.top
		return CGRect(x: frame.minX + left, y: frame.minY + top,
		              width: max(0, frame.width - left - frame.width * crop.right), height: max(0, frame.height - top - frame.height * crop.bottom))
	}

	/// A border's outer part outside `visible` and inner part inside it, in its colour. Widths are fractions of `height`.
	private func drawBorder(_ border: SwitcherPicture.Border, around visible: CGRect, height: Double, context: inout GraphicsContext) {
		let colour = Color(hue: border.hue, saturation: border.saturation, brightness: border.luma).opacity(border.opacity)
		var ring = Path(visible.insetBy(dx: -border.outer.sides * height, dy: -border.outer.ends * height))
		let inner = border.inner, left = min(inner.left * height, visible.width / 2), top = min(inner.top * height, visible.height / 2)
		ring.addRect(CGRect(x: visible.minX + left, y: visible.minY + top, width: max(0, visible.width - left - inner.right * height),
		                    height: max(0, visible.height - top - inner.bottom * height)))
		context.fill(ring, with: .color(colour), style: FillStyle(eoFill: true))
	}

	/// A rectangle from a centre in screen units (x ±16, y ±9, up positive) and a size where 1 is the whole picture.
	private func place(x: Double, y: Double, width: Double, height: Double, in rect: CGRect) -> CGRect {
		let (w, h) = (rect.width * width, rect.height * height)
		return CGRect(x: rect.midX + x / 16 * rect.width / 2 - w / 2, y: rect.midY - y / 9 * rect.height / 2 - h / 2, width: w, height: h)
	}

	/// SuperSource: its art behind the boxes, or keyed in front of them, each box showing its source.
	private func drawSuperSource(_ id: Int, in rect: CGRect, context: inout GraphicsContext, depth: Int) {
		guard let superSource = picture.superSources[id] else { return panel("SuperSource \(id + 1)", in: rect, context: &context) }
		if !superSource.artInFront { draw(superSource.art, in: rect, context: &context, depth: depth + 1) } else { context.fill(Path(rect), with: .color(.black)) }
		for box in superSource.boxes {
			let frame = place(x: box.x, y: box.y, width: box.size, height: box.size, in: rect)
			let visible = cropped(frame, by: box.crop)
			var layer = context
			layer.clip(to: Path(visible))
			draw(box.source, in: frame, context: &layer, depth: depth + 1)
			if let border = box.border { drawBorder(border, around: visible, height: rect.height, context: &context) }
		}
		if superSource.artInFront { drawKeyed(superSource.art, cut: superSource.artCut, key: superSource.artKey, in: rect, context: &context, depth: depth) }
	}

	/// A moving test picture in a colour of its own, with the source's short name.
	private func testPicture(_ source: UInt16, in rect: CGRect, context: inout GraphicsContext) {
		let hue = Double(Int(source) * 47 % 360) / 360
		context.fill(Path(rect), with: .linearGradient(
			Gradient(colors: [Color(hue: hue, saturation: 0.55, brightness: 0.6), Color(hue: (hue + 0.08).truncatingRemainder(dividingBy: 1), saturation: 0.75, brightness: 0.22)]),
			startPoint: rect.origin, endPoint: CGPoint(x: rect.maxX, y: rect.maxY)))
		let sweep = (time * 0.2 + Double(source) * 0.37).truncatingRemainder(dividingBy: 1)
		context.fill(Path(CGRect(x: rect.minX + rect.width * sweep, y: rect.minY, width: rect.width * 0.02, height: rect.height)), with: .color(.white.opacity(0.3)))
		let bob = sin(time * 1.3 + Double(source)) * rect.height * 0.06
		let short = picture.names[source]?.short ?? "\(source)"
		context.draw(Text(short).font(.system(size: rect.height * 0.22, weight: .heavy)).foregroundColor(.white.opacity(0.85)),
		             at: CGPoint(x: rect.midX, y: rect.midY - rect.height * 0.08 + bob))
	}

	private func colourBars(in rect: CGRect, context: inout GraphicsContext) {
		// Pure primaries: the system colours differ between versions of macOS.
		let bars = [(1, 1, 1), (1, 1, 0), (0, 1, 1), (0, 1, 0), (1, 0, 1), (1, 0, 0), (0, 0, 1)].map { Color(red: $0, green: $1, blue: $2) }
		let width = rect.width / Double(bars.count)
		context.fill(Path(rect), with: .color(.black))  // 75% bars, which nothing behind shows through
		for (i, colour) in bars.enumerated() {
			context.fill(Path(CGRect(x: rect.minX + Double(i) * width, y: rect.minY, width: width + 1, height: rect.height)), with: .color(colour.opacity(0.75)))
		}
	}

	/// A media player shows the still or clip it's set to when that was uploaded here; otherwise a panel naming it.
	private func mediaPlayer(_ player: Int, key: Bool, in rect: CGRect, context: inout GraphicsContext) {
		guard let image = media(player) else {
			let what = picture.mediaPlayerClips[player].map { " · clip \($0.clip + 1)" } ?? picture.mediaPlayerStills[player].map { " · still \($0 + 1)" } ?? ""
			return panel("MP\(player + 1)\(key ? " key" : "")\(what)", in: rect, context: &context)
		}
		context.fill(Path(rect), with: .color(.black))
		guard key else { return fit(image, in: rect, context: context) }
		// The key output: the picture's transparency, white where it's opaque.
		var alpha = context
		alpha.clipToLayer { fit(image, in: rect, context: $0) }
		alpha.fill(Path(rect), with: .color(.white))
	}

	/// What was uploaded here for a media player to show, with its transparency: its clip's current frame, which the
	/// switcher advances while it plays, or its still.
	func media(_ player: Int) -> NSImage? {
		if let playing = picture.mediaPlayerClips[player], let frames = clips[playing.clip], !frames.isEmpty {
			let order = frames.keys.sorted()
			return frames[order[min(playing.frame, order.count - 1)]]
		}
		return picture.mediaPlayerStills[player].flatMap { stills[UInt16($0)]?.image }
	}

	/// An uploaded picture, whole, as large as fits into `rect`.
	func fit(_ image: NSImage, in rect: CGRect, context: GraphicsContext) {
		let scale = min(rect.width / image.size.width, rect.height / image.size.height)
		let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
		context.draw(Image(nsImage: image).resizable(), in: CGRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height))
	}

	private func panel(_ text: String, in rect: CGRect, context: inout GraphicsContext) {
		context.fill(Path(rect), with: .color(Color(white: 0.14)))
		context.draw(Text(text).font(.system(size: max(9, rect.height * 0.08), weight: .medium)).foregroundColor(.white.opacity(0.5)),
		             at: CGPoint(x: rect.midX, y: rect.midY - rect.height * 0.08))
	}
}
