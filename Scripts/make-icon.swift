#!/usr/bin/env swift
// Draws the app icon: a switcher's program and preview button rows. Writes Scripts/AppIcon.icns.
//
//     swift Scripts/make-icon.swift
import AppKit

func icon(size: Int) -> NSBitmapImageRep {
	let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4,
	                           hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
	NSGraphicsContext.saveGraphicsState()
	NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
	let u = CGFloat(size) / 1024
	// The macOS icon grid: an 824 point rounded square centred in 1024.
	let body = NSRect(x: 100 * u, y: 100 * u, width: 824 * u, height: 824 * u)
	let path = NSBezierPath(roundedRect: body, xRadius: 185 * u, yRadius: 185 * u)
	NSGradient(starting: NSColor(white: 0.20, alpha: 1), ending: NSColor(white: 0.08, alpha: 1))!.draw(in: path, angle: -90)
	NSColor(white: 1, alpha: 0.10).setStroke(); path.lineWidth = 3 * u; path.stroke()

	// Two rows of six buttons: program with one lit red, preview with one lit green.
	let button: CGFloat = 92 * u, gap: CGFloat = 26 * u, columns = 6
	let rowWidth = CGFloat(columns) * button + CGFloat(columns - 1) * gap
	let left = (CGFloat(size) - rowWidth) / 2
	for (row, lit, colour) in [(0, 3, NSColor(red: 1, green: 0.18, blue: 0.14, alpha: 1)), (1, 1, NSColor(red: 0.2, green: 0.9, blue: 0.25, alpha: 1))] {
		let y = (row == 0 ? 610 : 410) * u
		for column in 0 ..< columns {
			let frame = NSRect(x: left + CGFloat(column) * (button + gap), y: y, width: button, height: button)
			let square = NSBezierPath(roundedRect: frame, xRadius: 18 * u, yRadius: 18 * u)
			if column == lit {
				colour.withAlphaComponent(0.35).setFill()
				NSBezierPath(roundedRect: frame.insetBy(dx: -14 * u, dy: -14 * u), xRadius: 28 * u, yRadius: 28 * u).fill()
				colour.setFill()
			} else {
				NSGradient(starting: NSColor(white: 0.92, alpha: 1), ending: NSColor(white: 0.62, alpha: 1))!.draw(in: square, angle: -90)
			}
			if column == lit { square.fill() }
		}
	}
	// A fader below.
	let track = NSBezierPath(roundedRect: NSRect(x: left, y: 290 * u, width: rowWidth, height: 28 * u), xRadius: 14 * u, yRadius: 14 * u)
	NSColor(white: 0.04, alpha: 1).setFill(); track.fill()
	let knob = NSBezierPath(roundedRect: NSRect(x: left + rowWidth * 0.55, y: 260 * u, width: 90 * u, height: 88 * u), xRadius: 16 * u, yRadius: 16 * u)
	NSGradient(starting: NSColor(white: 0.95, alpha: 1), ending: NSColor(white: 0.55, alpha: 1))!.draw(in: knob, angle: -90)
	NSGraphicsContext.restoreGraphicsState()
	return rep
}

let folder = FileManager.default.temporaryDirectory.appending(path: "AppIcon.iconset")
try? FileManager.default.removeItem(at: folder)
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
	for scale in [1, 2] {
		let name = "icon_\(base)x\(base)\(scale == 2 ? "@2x" : "").png"
		try icon(size: base * scale).representation(using: .png, properties: [:])!.write(to: folder.appending(path: name))
	}
}
let output = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appending(path: "AppIcon.icns")
let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", folder.path, "-o", output.path]
try iconutil.run(); iconutil.waitUntilExit()
print("wrote", output.path)
