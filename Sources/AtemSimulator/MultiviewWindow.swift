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
						MultiviewPainter(picture: model.picture, stills: model.stills, time: timeline.date.timeIntervalSinceReferenceDate)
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

struct MultiviewPainter {
	let picture: SwitcherPicture
	let stills: [UInt16: SimulatorModel.ShownStill]
	let time: Double

	func paint(_ multiview: Multiview, in context: inout GraphicsContext, size: CGSize) {
		context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black))
		let overlays = picture.overlays[multiview.id] ?? [:]
		for (window, rect) in multiview.windowRects(in: size) {
			let source = multiview.windows[window]
			var cell = context
			cell.clip(to: Path(rect))
			draw(source, in: rect, context: &cell)
			let overlay = overlays[window] ?? (true, true)
			context.stroke(Path(rect.insetBy(dx: 0.5, dy: 0.5)), with: .color(.white.opacity(0.6)), lineWidth: 1)
			if overlay.border, let tally = tally(source) {
				context.stroke(Path(rect.insetBy(dx: 2, dy: 2)), with: .color(tally), lineWidth: 4)
			}
			if overlay.label { label(name(source), in: rect, context: &context) }
		}
	}

	/// Program of the first mix effect filling the whole picture.
	func paintProgram(in context: inout GraphicsContext, size: CGSize) {
		context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black))
		draw(10010, in: CGRect(origin: .zero, size: size), context: &context)
	}

	// MARK: Tally and labels

	private func tally(_ source: UInt16) -> Color? {
		let onProgram = source == 10010 || source == picture.program[0] || (picture.transitions[0] != nil && source == picture.preview[0])
		if onProgram { return .red }
		return source == 10011 || source == picture.preview[0] ? .green : nil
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

	/// Draws what `source` carries. `depth` stops routing loops (an aux showing itself …).
	private func draw(_ source: UInt16, in rect: CGRect, context: inout GraphicsContext, depth: Int = 0) {
		guard depth < 4 else { return }
		switch source {
		case 10010 ... 10049 where source % 10 <= 1:
			let me = Int(source - 10010) / 10
			source % 10 == 0 ? drawProgram(me, in: rect, context: &context, depth: depth) : picture.preview[me].map { draw($0, in: rect, context: &context, depth: depth + 1) }
		case 7001 ... 7004:
			drawProgram(Int(source - 7001), in: rect, context: &context, depth: depth) // clean feed: program before downstream keys
		case 8001 ... 8024:
			if let routed = picture.aux[Int(source - 8001)] { draw(routed, in: rect, context: &context, depth: depth + 1) }
		case 0:
			context.fill(Path(rect), with: .color(.black))
		case 1000:
			colourBars(in: rect, context: &context)
		case 2001 ... 2002:
			let colour = picture.colours[Int(source - 2001)] ?? (0, 0, 0.5)
			context.fill(Path(rect), with: .color(Color(hue: colour.hue / 360, saturation: colour.saturation, brightness: colour.luma)))
		case 3010 ... 3049 where source % 10 <= 1:
			mediaPlayer(Int(source - 3010) / 10, key: source % 10 == 1, in: rect, context: &context)
		case 1 ... 999, 1301 ... 1399:
			testPicture(source, in: rect, context: &context)
		default:
			panel(name(source), in: rect, context: &context)
		}
	}

	/// Program, with the preview coming in during a transition (a wipe sweeps across, the others mix) and fade to black.
	private func drawProgram(_ me: Int, in rect: CGRect, context: inout GraphicsContext, depth: Int) {
		guard let program = picture.program[me] else { return }
		draw(program, in: rect, context: &context, depth: depth + 1)
		if let transition = picture.transitions[me], let preview = picture.preview[me] {
			var incoming = context
			if transition.style == 2 {
				incoming.clip(to: Path(CGRect(x: rect.minX, y: rect.minY, width: rect.width * transition.position, height: rect.height)))
			} else {
				incoming.opacity = transition.position
			}
			draw(preview, in: rect, context: &incoming, depth: depth + 1)
		}
		if let black = picture.fadeToBlack[me], black > 0 {
			context.fill(Path(rect), with: .color(.black.opacity(black)))
		}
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
		let bars: [Color] = [.white, .yellow, .cyan, .green, Color(red: 1, green: 0, blue: 1), .red, .blue]
		let width = rect.width / Double(bars.count)
		for (i, colour) in bars.enumerated() {
			context.fill(Path(CGRect(x: rect.minX + Double(i) * width, y: rect.minY, width: width + 1, height: rect.height)), with: .color(colour.opacity(0.75)))
		}
	}

	/// A media player shows the still it's set to when it was uploaded here; otherwise a panel naming it.
	private func mediaPlayer(_ player: Int, key: Bool, in rect: CGRect, context: inout GraphicsContext) {
		if !key, let slot = picture.mediaPlayerStills[player], let still = stills[UInt16(slot)] {
			context.fill(Path(rect), with: .color(.black))
			let scale = min(rect.width / Double(still.width), rect.height / Double(still.height))
			let size = CGSize(width: Double(still.width) * scale, height: Double(still.height) * scale)
			context.draw(Image(nsImage: still.image).resizable(), in: CGRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height))
		} else {
			let still = picture.mediaPlayerStills[player].map { " · still \($0 + 1)" } ?? ""
			panel("MP\(player + 1)\(key ? " key" : "")\(still)", in: rect, context: &context)
		}
	}

	private func panel(_ text: String, in rect: CGRect, context: inout GraphicsContext) {
		context.fill(Path(rect), with: .color(Color(white: 0.14)))
		context.draw(Text(text).font(.system(size: max(9, rect.height * 0.08), weight: .medium)).foregroundColor(.white.opacity(0.5)),
		             at: CGPoint(x: rect.midX, y: rect.midY - rect.height * 0.08))
	}
}
