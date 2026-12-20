// Drives the simulator over UDP with Swift-Atem's own Controller and checks:
// - every bundled recording loads,
// - a still upload (the same lock → FTSD → FTCD/FTDa → FTDC exchange ATEM Software Control uses) is reassembled, decoded and announced,
// - downloads (FTSU → FTDa/FTUA … → FTDC, which ATEM Software Control uses for thumbnails) return the uploaded still, and a placeholder for recorded clips,
// - multiview changes are applied to the recorded state and broadcast back.
// Run with `swift run SimulatorCheck` while the app is NOT running (both use UDP 9910). Exits non-zero on failure.
import Foundation
import Atem
import Simulation

func check(_ condition: Bool, _ message: String) {
	if !condition { print("FAIL:", message); exit(1) }
}
func wait(_ semaphore: DispatchSemaphore, _ seconds: Double, _ what: @autoclosure () -> String) {
	if semaphore.wait(timeout: .now() + seconds) != .success { check(false, what()) }
}

// MARK: Recordings
check(SwitcherModel.all.count == 15, "loaded \(SwitcherModel.all.count) of 15 switcher recordings")
for model in SwitcherModel.all {
	check(model.name.hasPrefix("ATEM ") && model.protocolVersion.hasPrefix("2.") && model.initialState.count > 1, "bad recording \(model.name) \(model.firmware)")
}
let c8k = SwitcherModel.all.first { $0.name == "ATEM Constellation 8K" }
check(c8k?.protocolVersion == "2.32", "Constellation 8K reports \(c8k?.protocolVersion ?? "nothing"), needs 2.32 for ATEM Software Control 11")

// The Mini Extreme ISO G2 recording has every multiview message (overlays, safe area patterns, border colour).
let model = SwitcherModel.all.first { $0.name == "ATEM Mini Extreme ISO G2" }!

// Handlers run on the controller's event loop; main only reads these after the matching semaphore fires.
let connected = DispatchSemaphore(value: 0), received = DispatchSemaphore(value: 0), announced = DispatchSemaphore(value: 0)
let sourceChanged = DispatchSemaphore(value: 0), layoutChanged = DispatchSemaphore(value: 0), overlayChanged = DispatchSemaphore(value: 0)
var still: Still?
var recordedWindow: [UInt8]?, changedWindow: [UInt8]?, wantedSource: UInt16 = 0
var recordedLayout: [UInt8]?, changedLayout: [UInt8]?, wantedLayout: UInt8 = 0
var recordedOverlay: [UInt8]?, changedOverlay: [UInt8]?

let switcher = Switcher(initialState: model.initialState) { simulateSwitcher($0, model: model) { still = $0; received.signal() } }
_ = try switcher.channel.wait()

let controller = try Controller(forSwitcherAt: "127.0.0.1") { switcher in
	switcher.when { (_: Config.ProtocolVersion) in connected.signal() }
	switcher.when { (frame: Did.ChangeMediaPlayerFrameDescription) in
		if frame.name == "Test still" { announced.signal() } // recordings already announce their own stills
	}
	switcher.when { (window: Raw<Titles.MvIn>) in
		guard window.data.count >= 4, window.data[0] == 0, window.data[1] == 5 else { return }
		if recordedWindow == nil { recordedWindow = window.data }
		else if UInt16(window.data[2]) << 8 | UInt16(window.data[3]) == wantedSource { changedWindow = window.data; sourceChanged.signal() }
	}
	switcher.when { (properties: Raw<Titles.MvPr>) in
		guard properties.data.count >= 3, properties.data[0] == 0 else { return }
		if recordedLayout == nil { recordedLayout = properties.data }
		else if properties.data[1] == wantedLayout { changedLayout = properties.data; layoutChanged.signal() }
	}
	switcher.when { (overlay: Raw<Titles.MvOv>) in
		guard overlay.data.count >= 4, overlay.data[0] == 0, overlay.data[1] == 5 else { return }
		if recordedOverlay == nil { recordedOverlay = overlay.data } else if overlay.data != recordedOverlay { changedOverlay = overlay.data; overlayChanged.signal() }
	}
}
wait(connected, 10, "controller never connected")
Thread.sleep(forTimeInterval: 1) // let the rest of the initial state arrive

// MARK: Media pool
// Left half solid red (long runs), right half a grey ramp (literal pixels): exercises both RLE paths.
let (width, height) = (1920, 1080)
var rgba = Data(count: width * height * 4)
rgba.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
	for y in 0..<height {
		for x in 0..<width {
			let i = (y * width + x) * 4
			let grey = UInt8(x * 255 / width)
			(bytes[i], bytes[i + 1], bytes[i + 2], bytes[i + 3]) = x < width / 2 ? (255, 0, 0, 255) : (grey, grey, grey, 255)
		}
	}
}
controller.uploadStill(slot: 3, data: Media.encodeRunLength(rgbData: rgba), uncompressedSize: UInt32(rgba.count), name: "Test still")
wait(received, 30, "simulator never completed the upload")
wait(announced, 5, "controller never got MPfe for the slot")

let result = still!
check(result.slot == 3 && result.name == "Test still", "still \(result.slot) '\(result.name)'")
check(result.width == width && result.height == height, "size \(result.width)x\(result.height)")
check(result.rgba.count == rgba.count, "decoded \(result.rgba.count) bytes")
// Colour survives the 10-bit YUV round trip to within a few levels.
for (x, y) in [(10, 10), (width / 2 + 7, 500), (width - 3, height - 1)] {
	let i = (y * width + x) * 4
	for c in 0..<3 {
		let (got, want) = (Int(result.rgba[i + c]), Int(rgba[i + c]))
		check(abs(got - want) <= 8, "pixel (\(x),\(y)) channel \(c): got \(got), want \(want)")
	}
}

// MARK: Media pool download
// A second connection: the first one's upload manager owns the FTDC handler.
let downloaded = DispatchSemaphore(value: 0)
var download = Data()
let downloader = try Controller(forSwitcherAt: "127.0.0.1") { switcher in
	switcher.when { (chunk: Do.TransferData) in
		download.append(contentsOf: chunk.body)
		switcher.send(Raw<Titles.FTUA>([UInt8(chunk.transferID >> 8), UInt8(chunk.transferID & 0xff), 0, 0]))
	}
	switcher.when { (_: Did.FinishDataTransfer) in downloaded.signal() }
}
Thread.sleep(forTimeInterval: 2) // connect and receive the initial state
func downloadFrame(store: UInt8, slot: UInt8) -> Data {
	download = Data()
	downloader.send(message: Raw<Titles.FTSU>([0x12, store, 0, store, 0, 0, 0, slot, 0, 0, 0, 0]))
	wait(downloaded, 30, "no FTDC for download of store \(store) slot \(slot) after \(download.count) bytes")
	return download
}
let started = Date()
let uploaded = Media.encodeRunLength(rgbData: rgba)
let still3 = downloadFrame(store: 0, slot: 3)
check(still3 == uploaded, "downloaded still is \(still3.count) bytes, uploaded \(uploaded.count)")
let downloadSeconds = Date().timeIntervalSince(started)
check(downloadSeconds < 20, "still download took \(Int(downloadSeconds)) s")
let clipFrame = downloadFrame(store: 1, slot: 0)
check(Media.decodeRunLength(yuvData: clipFrame).count == rgba.count, "clip placeholder decodes to \(Media.decodeRunLength(yuvData: clipFrame).count) bytes")

// MARK: Multiview
guard let window = recordedWindow, let layout = recordedLayout, let overlay = recordedOverlay else {
	print("FAIL: the recording sent no multiview state for multiview 1 window 6"); exit(1)
}

// Window source.
let recordedSource = UInt16(window[2]) << 8 | UInt16(window[3])
wantedSource = recordedSource == 1000 ? 2001 : 1000 // colour bars, or colour 1
controller.send(message: Raw<Titles.CMvI>([0, 5, UInt8(wantedSource >> 8), UInt8(wantedSource & 0xff)]))
wait(sourceChanged, 5, "no MvIn with the new source for multiview 1 window 6")
check(changedWindow!.count == window.count && changedWindow![4...] == window[4...], "MvIn \(changedWindow!) should keep the recorded \(window)")

// Layout, with the swap flag set but masked out: only the layout may change.
wantedLayout = layout[1] == 12 ? 3 : 12 // program top, or program bottom
controller.send(message: Raw<Titles.CMvP>([1, 0, wantedLayout, layout[2] == 0 ? 1 : 0]))
wait(layoutChanged, 5, "no MvPr with the new layout")
check(changedLayout! == [layout[0], wantedLayout] + layout[2...], "MvPr \(changedLayout!) from \(layout): only the layout should change")

// Window overlay: toggle the border (mask bit 1) while sending a flipped label bit that the mask excludes.
controller.send(message: Raw<Titles.CMvO>([0, 5, 0, ~overlay[3] & 0b11, 0, 0b10]))
wait(overlayChanged, 5, "no MvOv for multiview 1 window 6")
check(changedOverlay![3] == overlay[3] ^ 0b10 && changedOverlay!.count == overlay.count, "MvOv \(changedOverlay!) from \(overlay): only the border bit should flip")

print("PASS: \(SwitcherModel.all.count) recordings load; as \(model.name): 1920x1080 still uploaded, decoded, announced and downloaded (\(String(format: "%.1f", downloadSeconds)) s); clip placeholder downloaded; multiview source, layout and overlay changes applied and broadcast")
exit(0)
