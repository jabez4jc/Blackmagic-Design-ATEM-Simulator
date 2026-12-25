// Drives the simulator over UDP with Swift-Atem's own Controller and checks:
// - every bundled recording loads, with factory input names, and the switcher state replays it unchanged,
// - a still upload (the same lock → FTSD → FTCD/FTDa → FTDC exchange ATEM Software Control uses) is reassembled, decoded and announced,
// - downloads (FTSU → FTDa/FTUA … → FTDC, which ATEM Software Control uses for thumbnails) return the uploaded still, and a placeholder for recorded clips,
// - multiview changes are applied to the recorded state and broadcast back,
// - settings commands, cut, auto, fade to black and cut, downstream key auto and input names behave as on a switcher,
//   and controllers that connect later get the current state.
// Run with `swift run SimulatorCheck` while the app is NOT running (both use UDP 9910). Exits non-zero on failure.
import Foundation
import Atem
import NIOHTTP1
import NIOPosix
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import Simulation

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
	// InPr byte 26: the names are the factory ones.
	let renamed = SwitcherModel.commands(in: model.initialState).filter { $0.title == "InPr" && model.initialState[$0.packet][$0.data.lowerBound + 26] == 0 }
	check(renamed.isEmpty, "\(renamed.count) of \(model.name)'s inputs were renamed by the recording's owner: run Scripts/restore-factory-state.py")
	check((1 ... 4).allSatisfy { model.sourceNames[$0] == "Camera \($0)" }, "\(model.name)'s inputs aren't Camera 1, Camera 2 …")
	check((model.photo == nil) == (model.name == "ATEM Television Studio HD"), "\(model.name) has no photo address")
	check((model.portsDrawing == nil) == ["ATEM Mini", "ATEM Television Studio HD"].contains(model.name), "\(model.name) has no drawing of its ports")
	check(model.stateReplaysRecording, "\(model.name)'s state doesn't replay its recording byte for byte")
	// The tally the simulator works out from the recorded sources, keys and transitions is the one the switcher sent.
	// TlSr: count (UInt16), then source (UInt16) and bits (1 program, 2 preview) for each.
	let state = SwitcherState(recording: model.initialState, protocolVersion: model.protocolNumber, hasOneDVE: model.hasOneDVE)
	let picture = SwitcherPicture.of(state), tally = state["TlSr"] ?? []
	// A new switcher has input 1 on program and preview, no keys on air, and no stream key (SRSU bytes 576 to 1087).
	check((state.all("PrgI") + state.all("PrvI")).allSatisfy { $0[2] == 0 && $0[3] == 1 } && (state.all("KeOn").map { $0[2] } + state.all("DskS").map { $0[1] }).allSatisfy { $0 == 0 }
	      && state["SRSU"].map { $0[576 ..< 1088].allSatisfy { $0 == 0 } } ?? true,
	      "\(model.name)'s recording has its owner's switching state or stream key: run Scripts/restore-factory-state.py")
	// Nor names its owner gave to disks and HyperDeck clips. RTMD: disk, time left, status, name at 10. RXCS: deck, clip, name at 4.
	let names = (state.all("RTMD").map { $0[10...] } + state.all("RXCS").map { $0[4...] }).map { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
	check(names.allSatisfy { ["Internal", "Disk", "Clip"].contains($0.split(separator: " ").first) }, "\(model.name)'s disks or clips have their owner's names \(names): run Scripts/restore-factory-state.py")
	for at in stride(from: 2, to: tally.count - 2, by: 3).prefix(Int(tally.integer(at: Slot(0, 2)))) {
		let source = UInt16(tally.integer(at: Slot(at, 2)))
		check(tally[at + 2] & 3 == (picture.onProgram.contains(source) ? 1 : 0) | (picture.onPreview.contains(source) ? 2 : 0),
		      "\(model.name)'s source \(source) has tally \(tally[at + 2]) in the recording, program \(picture.onProgram.contains(source)), preview \(picture.onPreview.contains(source)) here")
	}
}
let connectors = Dictionary(uniqueKeysWithValues: SwitcherModel.all.map { ($0.name, $0.inputConnectors) })
check(connectors["ATEM Television Studio HD"] == "1–4 HDMI, 5–8 SDI" && connectors["ATEM 1 M/E Production Studio 4K"] == "1 HDMI or SDI, 2–10 SDI",
      "wrong input connectors: \(connectors)")
let commandProblems = everySettingsCommandProblems()
check(commandProblems.isEmpty, "settings commands answered with messages no switcher sends:\n" + commandProblems.joined(separator: "\n"))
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

// Startup states go in a folder of the check's own, so one saved in the app doesn't change what the check sees.
let startupStates = FileManager.default.temporaryDirectory.appending(path: "SimulatorCheck-\(ProcessInfo.processInfo.processIdentifier)")
// What a multiview would draw now, written on the switcher's event loop.
let pictureLock = NSLock()
var latestPicture = SwitcherPicture()
let switcher = Switcher(initialState: model.initialState) {
	simulateSwitcher($0, model: model, startupStates: startupStates, savedMacros: startupStates.appending(path: "Macros"),
	                 onStill: { still = $0; received.signal() }, onPicture: { picture in pictureLock.withLock { latestPicture = picture } },
	                 sampleColour: { _, _, done in done(0, 1, 0) })  // the screen under the sample box is pure green
}
try switcher.started.wait()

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
func downloadFrame(store: UInt16, slot: UInt16) -> Data {
	download = Data()
	downloader.send(message: Raw<Titles.FTSU>([0x12, UInt8(store & 0xff), UInt8(store >> 8), UInt8(store & 0xff), 0, 0, UInt8(slot >> 8), UInt8(slot & 0xff), 0, 0, 0, 0]))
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
// A download cancelled straight away (FTAD: transfer ID) never finishes: the chunks it acknowledges get no more.
download = Data()
downloader.send(message: Raw<Titles.FTSU>([0x13, 0x37, 0, 0, 0, 0, 0, 3, 0, 0, 0, 0]))
downloader.send(message: Raw<Titles.FTAD>([0x13, 0x37, 0, 0]))
check(downloaded.wait(timeout: .now() + 3) == .timedOut && download.count < still3.count, "a cancelled download still finished (\(download.count) bytes)")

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

// MARK: Multiview window layout
// 10 windows (Television Studio HD): the two large ones first, then the small ones in reading order; swap trades the large ones.
func rects(_ layout: UInt8, windows: Int, swapped: Bool = false) -> [Int: CGRect] {
	Dictionary(uniqueKeysWithValues: Multiview(id: 0, layout: layout, programPreviewSwapped: swapped, windows: Array(repeating: 1, count: windows))
		.windowRects(in: CGSize(width: 1920, height: 1080)).map { ($0.window, $0.rect) })
}
check(rects(0x0c, windows: 10) == [0: CGRect(x: 0, y: 0, width: 960, height: 540), 1: CGRect(x: 960, y: 0, width: 960, height: 540),
	2: CGRect(x: 0, y: 540, width: 480, height: 270), 3: CGRect(x: 480, y: 540, width: 480, height: 270), 4: CGRect(x: 960, y: 540, width: 480, height: 270),
	5: CGRect(x: 1440, y: 540, width: 480, height: 270), 6: CGRect(x: 0, y: 810, width: 480, height: 270), 7: CGRect(x: 480, y: 810, width: 480, height: 270),
	8: CGRect(x: 960, y: 810, width: 480, height: 270), 9: CGRect(x: 1440, y: 810, width: 480, height: 270)], "10-window default layout")
check(rects(0x0c, windows: 10, swapped: true)[0]?.minX == 960, "swapped program and preview")
// 16 windows: a 4×4 grid in reading order, a large window showing its quadrant's top-left cell.
let grid = rects(0x0c, windows: 16)
check(grid.count == 10 && grid[2] == CGRect(x: 960, y: 0, width: 960, height: 540) && grid[1] == nil && grid[13] == CGRect(x: 480, y: 810, width: 480, height: 270), "16-window layout: \(grid)")
check(rects(0x0f, windows: 16)[5] == CGRect(x: 480, y: 270, width: 480, height: 270), "16-window all-small layout")

// MARK: Switcher behaviour
// A fresh connection, so its records start with the current state.
let watcher = try Watcher()
watcher.wait(10, "watcher got no initial PrgI") { watcher.latest("PrgI") != nil && watcher.latest("PrvI") != nil }
func source(_ message: [UInt8]?) -> UInt16 { message.map { UInt16($0[2]) << 8 | UInt16($0[3]) } ?? 0 }
let program = source(watcher.latest("PrgI"))
let preview: UInt16 = program == 2 ? 3 : 2

// Settings through the generated table: mix rate 10 frames, next transition a mix of the background.
watcher.send(Watcher.CTMx.self, [0, 10, 0, 0])
watcher.wait(5, "no TMxP with rate 10") { watcher.latest("TMxP")?[1] == 10 }
// SuperSource box 2: source 3 and x -400 (mask 2 and 4), leaving its size alone; then its border on (mask 1).
watcher.wait(5, "no initial SSBP for box 2") { watcher.messages("SSBP").contains { $0[0] == 0 && $0[1] == 1 } }
let box = watcher.messages("SSBP").last { $0[0] == 0 && $0[1] == 1 }!
watcher.send(Watcher.CSBP.self, [0, 6, 0, 1, 0, 0, 0, 3, 0xfe, 0x70] + [UInt8](repeating: 0, count: 14))
watcher.wait(5, "no SSBP for box 2 with source 3 and x -400") {
	watcher.messages("SSBP").last { $0[0] == 0 && $0[1] == 1 }.map { $0[4 ..< 8] == [0, 3, 0xfe, 0x70] && $0[10 ..< 12] == box[10 ..< 12] } ?? false
}
watcher.send(Watcher.CSSB.self, [0, 1, 0, 1, 1] + [UInt8](repeating: 0, count: 19))
watcher.wait(5, "no SSSB for box 2 with its border on") { watcher.messages("SSSB").last { $0[0] == 0 && $0[1] == 1 }?[2] == 1 }
// Settings written by hand: the media pool split (clips of 50 and 100 frames, so 50 of the recording's 200 left
// unassigned), video mode (changed, then put back), Fairlight audio follow video, and input 1001's input level.
watcher.wait(5, "no initial MPSp, VidM, FMPP or FAIP") { ["MPSp", "VidM", "FMPP", "FAIP"].allSatisfy { !watcher.messages($0).isEmpty } }
watcher.send(Watcher.CMPS.self, [0, 50, 0, 100, 0, 0, 0, 0])
watcher.wait(5, "no MPSp with clips of 50 and 100 frames and 50 unassigned") { watcher.messages("MPSp").last?[0 ..< 10] == [0, 50, 0, 100, 0, 0, 0, 0, 0, 50] }
let followVideo = watcher.messages("FMPP").last![0]
watcher.send(Watcher.CMPP.self, [1, followVideo == 0 ? 1 : 0, 0, 0])
watcher.wait(5, "no FMPP with audio follow video changed") { watcher.messages("FMPP").last?[0] == (followVideo == 0 ? 1 : 0) }
watcher.send(Watcher.CFIP.self, [2, 0, 0x03, 0xe9, 0, 4, 0, 0])
watcher.wait(5, "no FAIP for input 1001 with input level 4") { watcher.messages("FAIP").last { $0[0] == 0x03 && $0[1] == 0xe9 }?[12] == 4 }
// Timecode: free running (CTCC 0), set to 01:02:03:04, then read back (TiRq) a moment later.
watcher.send(Watcher.CTCC.self, [0, 0, 0, 0])
watcher.wait(5, "no TCCc in free run") { watcher.messages("TCCc").last?[0] == 0 }
watcher.send(Watcher.Time.self, [1, 2, 3, 4, 0, 0, 0, 0])
watcher.send(Watcher.TiRq.self, [])
watcher.wait(5, "no Time between 01:02:03:04 and 01:02:05:00") {
	watcher.messages("Time").last.map { $0[0] == 1 && $0[1] == 2 && ($0[2] == 3 && $0[3] >= 4 || $0[2] == 4) } ?? false
}

// Display clock: count down from 10 s (DCPC start from and mode), reset (DCSC 2), run half a second, stop, read (DSTR).
let displayClock: [UInt8] = [0x01, 0x40] + [UInt8](repeating: 0, count: 11) + [0, 0, 10, 0] + [UInt8](repeating: 0, count: 11)
watcher.send(Watcher.DCPC.self, displayClock)
watcher.wait(5, "no DCPV counting down from 10 s") { watcher.messages("DCPV").last.map { $0[11 ..< 16] == [0, 0, 10, 0, 0] } ?? false }
watcher.send(Watcher.DCSC.self, [0, 2, 0, 0])
watcher.wait(5, "no DSTV at 10 s after a reset") { watcher.messages("DSTV").last?[1 ..< 5] == [0, 0, 10, 0] }
watcher.send(Watcher.DCSC.self, [0, 1, 0, 0])
Thread.sleep(forTimeInterval: 0.5)
watcher.send(Watcher.DCSC.self, [0, 0, 0, 0])
watcher.wait(5, "display clock didn't stop counting down below 10 s") {
	watcher.messages("DCPV").last?[16] == 0 && watcher.messages("DSTV").last.map { $0[3] == 9 && $0[1 ..< 3] == [0, 0] } ?? false
}
let stoppedAt = watcher.messages("DSTV").last!
watcher.send(Watcher.DSTR.self, [])
Thread.sleep(forTimeInterval: 0.3)
check(watcher.messages("DSTV").last! == stoppedAt, "a stopped display clock moved to \(watcher.messages("DSTV").last!)")

// Fly key 1: store its DVE settings as keyframe A, run to full screen, back to A, then clear A.
watcher.wait(5, "no initial KeDV for key 1") { watcher.messages("KeDV").contains { $0[0] == 0 && $0[1] == 0 } }
let keyA = watcher.messages("KeDV").last { $0[0] == 0 && $0[1] == 0 }!
watcher.send(Watcher.SFKF.self, [0, 0, 1, 0])
watcher.wait(5, "keyframe A wasn't stored") {
	watcher.messages("KKFP").last { $0[0 ..< 3] == [0, 0, 1] }?[4 ..< 24] == keyA[4 ..< 24] && watcher.messages("KeFS").last { $0[0] == 0 && $0[1] == 0 }?[2] == 1
}
watcher.send(Watcher.RFlK.self, [0, 0, 0, 0, 3, 0, 0, 0])
watcher.wait(5, "key 1 didn't fly to full screen") {
	watcher.messages("KeDV").last { $0[0] == 0 && $0[1] == 0 }?[4 ..< 24] == [0, 0, 3, 0xe8, 0, 0, 3, 0xe8] + [UInt8](repeating: 0, count: 12)
		&& watcher.messages("KeFS").last { $0[0] == 0 && $0[1] == 0 }?[6] == 4
}
watcher.send(Watcher.RFlK.self, [0, 0, 0, 0, 1, 0, 0, 0])
watcher.wait(5, "key 1 didn't fly back to keyframe A") {
	watcher.messages("KeDV").last { $0[0] == 0 && $0[1] == 0 }?[4 ..< 24] == keyA[4 ..< 24] && watcher.messages("KeFS").last { $0[0] == 0 && $0[1] == 0 }?[6] == 1
}
watcher.send(Watcher.RFKF.self, [0, 0, 1, 0])
watcher.wait(5, "keyframe A wasn't cleared") { watcher.messages("KeFS").last { $0[0] == 0 && $0[1] == 0 }?[2] == 0 }

// Settings atem-connection doesn't have: loudness (CLdP mask 8, the UInt16 at 4), the talkback microphone gain and
// mix effect 1's tally config.
watcher.send(Watcher.CLdP.self, [8, 0, 0, 0, 0, 0, 0x12, 0x34])
watcher.wait(5, "loudness never changed") { watcher.messages("LdPr").last.map { $0[4 ..< 6] == [0x12, 0x34] } ?? false }
watcher.send(Watcher.FMMT.self, [0xff, 0xff, 0xfc, 0x18])
watcher.wait(5, "the talkback microphone gain never changed") { watcher.messages("FMMT").last == [0xff, 0xff, 0xfc, 0x18] }
watcher.send(Watcher.TlMe.self, [0, 1, 0, 0])
watcher.wait(5, "mix effect 1's tally config never changed") { watcher.messages("TlMe").last.map { $0[0] == 0 && $0[1] == 1 } ?? false }

// Key 1's type and fill together (CKfT: mix effect, keyer, type, -, fill): luma, input 2. KeBP follows.
watcher.send(Watcher.CKfT.self, [0, 0, 0, 0, 0, 2, 0, 0])
watcher.wait(5, "key 1's type and fill never changed") {
	watcher.messages("KeBP").last { $0[0] == 0 && $0[1] == 0 }.map { $0[2] == 0 && $0[6 ..< 8] == [0, 2] } ?? false
}
// Key 1 to chroma (CKTp: mask, mix effect, keyer, type), as ASC's Chroma tab does: KeBP follows, with the fill the key
// remembers for chroma, input 4. Back to luma, it has the fill it had: KBfT (mix effect, keyer, type, -, fill, cut) kept
// it. KBfT is always 8 bytes (the simulator once sent a made-up short one, and ASC dropped the connection).
for (type, fill) in [(UInt8(1), UInt8(4)), (0, 2)] {
	watcher.send(Watcher.CKTp.self, [1, 0, 0, type, 0, 0, 0, 0])
	watcher.wait(5, "key 1 never got key type \(type) with input \(fill) as its fill") {
		watcher.messages("KeBP").last { $0[0] == 0 && $0[1] == 0 }.map { $0[2] == type && $0[6 ..< 8] == [0, fill] } ?? false
	}
}
check(watcher.messages("KBfT").contains { $0[0 ..< 3] == [0, 0, 0] && $0[4 ..< 6] == [0, 2] }, "key 1 didn't remember its luma fill")
check(watcher.messages("KBfT").allSatisfy { $0.count == 8 }, "the simulator sent a short KBfT")
// Fade to black enabled (at 1), aux output 1's dim level (CFAO mask 8) and an analog input's mic power (CFEP mask 1).
watcher.send(Watcher.FEna.self, [0, 0, 0, 0])
watcher.wait(5, "fade to black was never disabled") { watcher.messages("FEna").last?[1] == 0 }
let fades = watcher.messages("FtbS").count
watcher.send(Watcher.FtbA.self, [0, 0, 0, 0])
Thread.sleep(forTimeInterval: 0.3)
check(watcher.messages("FtbS").count == fades, "M/E 1 faded to black while that's disabled")
watcher.send(Watcher.FEna.self, [0, 1, 0, 0])
watcher.send(Watcher.CFAO.self, [8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 30])
watcher.wait(5, "aux output 1's dim level never changed") { watcher.messages("FMAO").last { $0[0] == 0 }?[10 ..< 12] == [0, 30] }
let analogInput = Array(watcher.messages("FIEP").first![0 ..< 2])
watcher.send(Watcher.CFEP.self, [1, 0] + analogInput + [1, 0, 0, 0])
watcher.wait(5, "analog input \(analogInput)'s mic power never changed") { watcher.messages("FIEP").last { Array($0[0 ..< 2]) == analogInput }?[3] == 1 }
// Aux shadow: enable it for an aux (aux, -, input, enabled).
let shadow = watcher.messages("auSE").first!
watcher.send(Watcher.auSE.self, Array(shadow[0 ..< 4]) + [1, 0, 0, 0])
watcher.wait(5, "aux shadow was never enabled") { watcher.messages("auSE").last { $0[0 ..< 4] == shadow[0 ..< 4] }?[4] == 1 }
// …and substitute input 2 for its first source (auSS: -, -, input, count, then source and substitute pairs).
let substitutions = watcher.messages("auSS").first { $0[2 ..< 4] == shadow[2 ..< 4] }!
watcher.send(Watcher.auSS.self, [0, 0] + Array(shadow[2 ..< 4]) + [0, 1] + Array(substitutions[6 ..< 8]) + [0, 2])
watcher.wait(5, "aux shadow's first substitution never changed") {
	watcher.messages("auSS").last { $0[2 ..< 4] == shadow[2 ..< 4] }.map { $0[6 ..< 8] == substitutions[6 ..< 8] && $0[8 ..< 10] == [0, 2] && $0[10...] == substitutions[10...] } ?? false
}

// Resets: a Fairlight source's equaliser gain (CFSP mask 16) goes back to the recording's with RICE.
let fairlightSource = watcher.messages("FASP").first!
var equaliserGain = Array(fairlightSource[0 ..< 2]), resetEqualiser = [UInt8](repeating: 0, count: 20)
equaliserGain = [0, 16] + equaliserGain + [0, 0, 0, 0] + Array(fairlightSource[8 ..< 16]) + [UInt8](repeating: 0, count: 32)
equaliserGain.replaceSubrange(28 ..< 32, with: [0, 0, 0x01, 0xf4]) // +5 dB
watcher.send(Watcher.CFSP.self, equaliserGain)
let sameSource = { (m: [UInt8]) in m[0 ..< 2] == fairlightSource[0 ..< 2] && m[8 ..< 16] == fairlightSource[8 ..< 16] }
watcher.wait(5, "no FASP with an equaliser gain of 5 dB") { watcher.messages("FASP").last(where: sameSource)?[32 ..< 36] == [0, 0, 0x01, 0xf4] }
resetEqualiser[0] = 1
resetEqualiser.replaceSubrange(2 ..< 4, with: fairlightSource[0 ..< 2])
resetEqualiser.replaceSubrange(8 ..< 16, with: fairlightSource[8 ..< 16])
resetEqualiser[16] = 1
watcher.send(Watcher.RICE.self, resetEqualiser)
watcher.wait(5, "RICE didn't put back the recorded equaliser gain") { watcher.messages("FASP").last(where: sameSource)?[32 ..< 36] == fairlightSource[32 ..< 36] }

// Startup state: saved (SRsv) as one hex line per packet, then cleared (SRcl).
let startupFile = startupStates.appending(path: model.name + ".data")
watcher.send(Watcher.SRsv.self, [0, 0, 0, 0])
watcher.wait(5, "no startup state saved") { (try? String(contentsOf: startupFile, encoding: .utf8))?.split(separator: "\n").count ?? 0 >= model.initialState.count }
watcher.send(Watcher.SRcl.self, [0, 0, 0, 0])
watcher.wait(5, "startup state wasn't cleared") { !FileManager.default.fileExists(atPath: startupFile.path) }

watcher.send(Watcher.CTTp.self, [3, 0, 0, 1])
watcher.wait(5, "no TrSS with a mix of the background, now and next") { watcher.latest("TrSS").map { $0[1 ..< 5] == [0, 1, 0, 1] } ?? false }
// Out of a transition, the remaining frames (ATEM Software Control's rate box) are the next transition's: the mix's 10.
watcher.wait(5, "TrPs doesn't show the mix rate of 10 frames") { watcher.latest("TrPs").map { $0[1] == 0 && $0[2] == 10 } ?? false }
watcher.send(Watcher.CPvI.self, [0, 0, 0, UInt8(preview)])
watcher.wait(5, "preview never became \(preview)") { source(watcher.latest("PrvI")) == preview }

// Cut swaps program and preview.
watcher.send(Watcher.DCut.self, [0, 0, 0, 0])
watcher.wait(5, "cut: program \(source(watcher.latest("PrgI"))), wanted \(preview)") { source(watcher.latest("PrgI")) == preview && source(watcher.latest("PrvI")) == program }
// Tally follows: TlIn has a byte per input, TlSr a source and a byte per source; bit 0 program, bit 1 preview.
func tally(_ source: UInt16) -> (input: UInt8?, source: UInt8?) {
	let inputs = watcher.latest("TlIn"), sources = watcher.latest("TlSr")
	let input = inputs.flatMap { Int(source) + 1 < $0.count ? $0[Int(source) + 1] : nil }
	// In steps with a stated type: as one expression it can take the compiler too long.
	let bySource = sources.flatMap { data -> UInt8? in
		let high = UInt8(source >> 8), low = UInt8(source & 0xFF)
		let entry = stride(from: 2, to: data.count - 2, by: 3).first { data[$0] == high && data[$0 + 1] == low }
		return entry.map { data[$0 + 2] }
	}
	return (input, bySource)
}
watcher.wait(5, "tally after the cut (TlIn \(watcher.latest("TlIn").map { $0.map { String(format: "%02x", $0) }.joined() } ?? "-")): \(preview) is \(tally(preview)), \(program) is \(tally(program))") {
	tally(preview) == (1, 1) && tally(program) == (2, 2)
}

// Frames keep time whatever their work takes: 40 of 5 ms with 4 ms of work each last 0.2 s, not 0.36 s or more. The best
// of three, for a busy computer.
let frameLoops = MultiThreadedEventLoopGroup(numberOfThreads: 1)
func secondsOf40Frames() -> Double {
	let done = DispatchSemaphore(value: 0), start = Date()
	frameLoops.next().execute {
		var frames = 0
		_ = FrameTimer(every: .milliseconds(5)) { timer in
			let worked = Date() + 0.004
			while Date() < worked {}
			frames += 1
			if frames == 40 { timer.cancel(); done.signal() }
		}
	}
	done.wait()
	return Date().timeIntervalSince(start)
}
let framesSeconds = (0 ..< 3).map { _ in secondsOf40Frames() }.min()!
check(framesSeconds > 0.19 && framesSeconds < 0.3, "40 frames of 5 ms took \(framesSeconds) s")

// Auto runs 10 frames of TrPs, then swaps back.
let positionsBefore = watcher.messages("TrPs").count
let autoStart = Date()
watcher.send(Watcher.DAut.self, [0, 0, 0, 0])
watcher.wait(5, "auto never finished") { source(watcher.latest("PrgI")) == program }
let autoSeconds = Date().timeIntervalSince(autoStart)
let inTransition = watcher.messages("TrPs").dropFirst(positionsBefore).filter { $0[1] == 1 }
check(inTransition.count >= 8, "auto sent \(inTransition.count) in-transition positions, wanted about 9")
// The last TrPs can come just after the program change.
watcher.wait(1, "TrPs after auto: \(watcher.latest("TrPs")!)") { watcher.latest("TrPs").map { $0[1] == 0 && $0[4] == 0 && $0[5] == 0 } ?? false }
check(autoSeconds > 0.25 && autoSeconds < 1.5, "10-frame auto took \(autoSeconds) s")

// A 3-frame wipe with flip-flop on (CTWp: mask 0x201, mix effect, rate, …, flip-flop at 19) runs the other way each
// time: TWpP's reverse (at 16) turns on after one auto and off after the next, leaving program where it was.
watcher.send(Watcher.CTWp.self, [0x02, 0x01, 0, 3] + [UInt8](repeating: 0, count: 15) + [1])
watcher.send(Watcher.CTTp.self, [1, 0, 2, 0])
for reversed in [1, 0] as [UInt8] {
	watcher.send(Watcher.DAut.self, [0, 0, 0, 0])
	watcher.wait(5, "a flip-flop wipe left reverse at \(watcher.latest("TWpP").map { $0[16] } ?? 9)") { watcher.latest("TWpP").map { $0[16] == reversed } ?? false }
	watcher.wait(5, "the flip-flop wipe never finished") { watcher.latest("TrPs").map { $0[1] == 0 } ?? false }
}
watcher.send(Watcher.CTTp.self, [1, 0, 0, 0])

// Fade to black at 5 frames.
watcher.send(Watcher.FtbC.self, [1, 0, 5, 0])
watcher.send(Watcher.FtbA.self, [0, 0, 0, 0])
watcher.wait(5, "never faded to black") { watcher.latest("FtbS").map { $0[1] == 1 && $0[2] == 0 } ?? false }
watcher.send(Watcher.FtbA.self, [0, 0, 0, 0])
watcher.wait(5, "never faded back up") { watcher.latest("FtbS").map { $0[1] == 0 && $0[2] == 0 } ?? false }
// Fade to black cut: mix effect, fully black.
watcher.send(Watcher.FCut.self, [0, 1, 0, 0])
watcher.wait(5, "never cut to black") { watcher.latest("FtbS").map { $0[1] == 1 && $0[2] == 0 } ?? false }
watcher.send(Watcher.FCut.self, [0, 0, 0, 0])
watcher.wait(5, "never cut back from black") { watcher.latest("FtbS").map { $0[1] == 0 && $0[2] == 0 } ?? false }

// Downstream key 1 Auto, on air (protocol 2.29+ layout: flag, keyer, towards on air).
watcher.send(Watcher.DDsA.self, [1, 0, 1, 0])
watcher.wait(5, "downstream key 1 never went on air, with its next transition off air") { watcher.latest("DskS").map { $0[1] == 1 && $0[2] == 0 && $0[4] == 0 } ?? false }

// Input rename: mask 1 (long name), input 1, long name.
let newName = Array("Check camera".utf8)
watcher.send(Watcher.CInL.self, [1, 0, 0, 1] + newName + Array(repeating: 0, count: 28 - newName.count))
func name(of message: [UInt8]) -> String { String(decoding: message[2 ..< 22].prefix { $0 != 0 }, as: UTF8.self) }
watcher.wait(5, "input 1 was never renamed") { watcher.messages("InPr").contains { $0[1] == 1 && name(of: $0) == "Check camera" } }

// A controller that connects now gets the current state, not the recording.
let latecomer = try Watcher()
latecomer.wait(10, "a new controller got program \(source(latecomer.latest("PrgI"))), not \(program), or the old input name") {
	source(latecomer.latest("PrgI")) == program && latecomer.messages("InPr").contains { $0[1] == 1 && name(of: $0) == "Check camera" }
}
// Reset input 1's names: back to the recorded ones.
let recordedName = name(of: watcher.messages("InPr").first { $0[1] == 1 }!)
watcher.send(Watcher.RInL.self, [0, 1, 0, 0])
watcher.wait(5, "input 1's name was never reset to \(recordedName)") { watcher.messages("InPr").last { $0[1] == 1 }.map { name(of: $0) == recordedName } ?? false }
// Route audio output 2001, channels 1 and 2 (0x07d10000, recorded with source 0x08fd0000) to another source (AROC: mask,
// -, -, -, output, source), then reset it (AROR: output): AROP (output, source) is back to the recorded source.
func routedSource() -> [UInt8]? { watcher.messages("AROP").last { Array($0[0 ..< 4]) == [0x07, 0xd1, 0, 0] }.map { Array($0[4 ..< 8]) } }
watcher.send(Watcher.AROC.self, [1, 0, 0, 0, 0x07, 0xd1, 0, 0, 0x03, 0xe9, 0, 0] + [UInt8](repeating: 0, count: 64))
watcher.wait(5, "audio output 2001 was never routed to source 0x03e90000") { routedSource() == [0x03, 0xe9, 0, 0] }
watcher.send(Watcher.AROR.self, [0x07, 0xd1, 0, 0])
watcher.wait(5, "audio output 2001's source was never reset") { routedSource() == [0x08, 0xfd, 0, 0] }
// Fairlight analog input 1001's mic pad (CF2P: mask, -, input, pad on → FI2P: input, -, -, pad, pad on at 8).
watcher.send(Watcher.CF2P.self, [1, 0, 0x03, 0xe9, 1, 0, 0, 0])
watcher.wait(5, "input 1001's mic pad never turned on") { watcher.messages("FI2P").last { $0[0] == 0x03 && $0[1] == 0xe9 }?[8] == 1 }
try checkRemoteSources(watcher)
checkVisca(watcher)

// Macros: record macro 8 (preview, 5-frame pause, cut), switch away, run it, then rename it.
func padded(_ bytes: [UInt8]) -> [UInt8] { bytes + Array(repeating: 0, count: (4 - bytes.count % 4) % 4) }
func macro(_ message: [UInt8]) -> (index: UInt16, used: Bool, name: String) {
	(UInt16(message[0]) << 8 | UInt16(message[1]), message[2] != 0, String(decoding: message[8 ..< 8 + Int(message[5])], as: UTF8.self))
}
let macroSource = [UInt16(1), 2, 3, 4].first { $0 != program && $0 != preview }!
watcher.send(Watcher.MSRc.self, padded([0, 7, 0, 11, 0, 0] + Array("Check macro".utf8)))
watcher.wait(5, "macro 8 never started recording") { watcher.messages("MRcS").last.map { $0[0] == 1 && $0[3] == 7 } ?? false }
watcher.send(Watcher.CPvI.self, [0, 0, 0, UInt8(macroSource)])
watcher.send(Watcher.MSlp.self, [0, 0, 0, 5])
watcher.send(Watcher.DCut.self, [0, 0, 0, 0])
watcher.send(Watcher.MAct.self, [0xff, 0xff, 2, 0])
watcher.wait(5, "macro 8 was never saved") { watcher.messages("MPrp").last.map { macro($0) == (7, true, "Check macro") } ?? false && watcher.messages("MRcS").last?[0] == 0 }
check(source(watcher.latest("PrgI")) == macroSource, "commands didn't take effect while recording")
watcher.send(Watcher.DCut.self, [0, 0, 0, 0])
watcher.send(Watcher.CPvI.self, [0, 0, 0, UInt8(preview)])
watcher.wait(5, "couldn't switch away from the macro's source") { source(watcher.latest("PrgI")) == program && source(watcher.latest("PrvI")) == preview }
let macroStart = Date()
watcher.send(Watcher.MAct.self, [0, 7, 0, 0])
watcher.wait(5, "macro 8 never ran") { watcher.messages("MRPr").contains { $0[0] == 1 && $0[3] == 7 } }
watcher.wait(5, "macro 8 never finished: program \(source(watcher.latest("PrgI"))), wanted \(macroSource)") {
	source(watcher.latest("PrgI")) == macroSource && watcher.messages("MRPr").last.map { $0[0] == 0 && $0[2] == 0xff } ?? false
}
let macroSeconds = Date().timeIntervalSince(macroStart)
check(macroSeconds > 0.15, "macro with a 5-frame pause ran in \(macroSeconds) s")
watcher.send(Watcher.CMPr.self, padded([1, 0, 0, 7, 0, 7, 0, 0] + Array("Renamed".utf8)))
watcher.wait(5, "macro 8 was never renamed") { watcher.messages("MPrp").last.map { macro($0) == (7, true, "Renamed") } ?? false }
let macroLatecomer = try Watcher()
macroLatecomer.wait(10, "a new controller didn't get the renamed macro 8") { macroLatecomer.messages("MPrp").contains { macro($0) == (7, true, "Renamed") } }
// Macros are kept through a restart: macro 8's line has its new name and its steps as a file.
let savedMacros = (try? String(contentsOf: startupStates.appending(path: "Macros/\(model.name).data"), encoding: .utf8)) ?? ""
let renamed = Array("Renamed".utf8).map { String(format: "%02x", $0) }.joined()
check(savedMacros.split(separator: "\n").contains { $0.hasPrefix("7 1 \(renamed) ") && !$0.hasSuffix(" ") }, "macro 8 wasn't saved with its name and steps")

// Macro files, as ATEM Software Control restores them: uploaded into store 0xffff, announced, run and downloaded as they
// came; a recorded macro downloads in Blackmagic's step format (length, id, fields, little-endian).
let recordedFile: [UInt8] = [8, 0, 3, 0, 0, 0, UInt8(macroSource), 0] + [8, 0, 7, 0, 5, 0, 0, 0] + [8, 0, 4, 0, 0, 0, 0, 0]
check(downloadFrame(store: 0xffff, slot: 7) == Data(recordedFile), "macro 8, recorded here, doesn't download as its steps: \(Array(downloadFrame(store: 0xffff, slot: 7)))")
// Program input, downstream key 1 rate 40, SuperSource box 2 input 4, an unknown step, then run macro 8, which takes over
// the player.
let macroFile = Data([8, 0, 2, 0, 0, 0, UInt8(preview), 0] + [8, 0, 0x98, 0, 0, 0, 40, 0] + [8, 0, 0xbd, 0, 1, 0, 4, 0]
	+ [8, 0, 0xff, 1, 1, 2, 3, 4] + [8, 0, 8, 0, 7, 0, 0, 0])
controller.uploadMacro(index: 9, data: macroFile, name: "Uploaded macro", description: "From a file")
watcher.wait(10, "uploaded macro 10 was never announced") { watcher.messages("MPrp").last.map { macro($0) == (9, true, "Uploaded macro") } ?? false }
check(watcher.messages("MPrp").last?[3] == 1, "uploaded macro 10's unknown step isn't reported as unsupported")
check(downloadFrame(store: 0xffff, slot: 9) == macroFile, "downloaded macro 10 isn't the uploaded one")
let programsBefore = watcher.messages("PrgI").count
watcher.send(Watcher.MAct.self, [0, 9, 0, 0])
watcher.wait(5, "uploaded macro 10 didn't put input \(preview) on program, then run macro 8 to put \(macroSource) there") {
	watcher.messages("PrgI").dropFirst(programsBefore).map { source($0) } == [preview, macroSource]
		&& watcher.messages("MRPr").last.map { $0[0] == 0 && $0[2] == 0xff } ?? false
}
watcher.wait(5, "uploaded macro 10 didn't set downstream key 1's rate to 40") { watcher.messages("DskP").last { $0[0] == 0 }?[2] == 40 }
watcher.wait(5, "uploaded macro 10 didn't put input 4 in SuperSource box 2") { watcher.messages("SSBP").last { $0[0] == 0 && $0[1] == 1 }?[5] == 4 }

// Recording and streaming (this model records and streams): start, count up, stop.
func status(_ title: String) -> UInt16 { watcher.messages(title).last.map { UInt16($0[0]) << 8 | UInt16($0[1]) } ?? 0 }
func seconds(_ title: String) -> Int { watcher.messages(title).last.map { Int($0[0]) * 3600 + Int($0[1]) * 60 + Int($0[2]) } ?? -1 }
watcher.send(Watcher.RcTM.self, [1, 0, 0, 0])
watcher.wait(5, "recording never started: RTMS \(status("RTMS"))") { status("RTMS") == 0b11 }
watcher.wait(5, "the active disk isn't marked as recording") { watcher.messages("RTMD").last.map { $0[9] & 0b1000 != 0 } ?? false }
watcher.wait(5, "the recording duration never reached 1 s") { seconds("RTMR") >= 1 }
watcher.send(Watcher.RcTM.self, [0, 0, 0, 0])
watcher.wait(5, "recording never stopped: RTMS \(status("RTMS"))") { status("RTMS") == 0b10 && watcher.messages("RTMD").last.map { $0[9] & 0b1000 == 0 } ?? false }
watcher.send(Watcher.StrR.self, [1, 0, 0, 0])
watcher.wait(5, "streaming never connected") { status("StRS") == 0b10 }
watcher.wait(5, "streaming never started: StRS \(status("StRS"))") { status("StRS") == 0b100 }
watcher.wait(5, "the streaming duration never reached 1 s") { seconds("SRST") >= 1 }
watcher.send(Watcher.StrR.self, [0, 0, 0, 0])
watcher.wait(5, "streaming never stopped: StRS \(status("StRS"))") { status("StRS") == 1 }
watcher.send(Watcher.STAB.self, [0, 1, 0xf4, 0, 0, 2, 0xee, 0])
watcher.wait(5, "audio bitrates never changed") { watcher.messages("STAB").last == [0, 1, 0xf4, 0, 0, 2, 0xee, 0] }

// Audio meters (Fairlight on this model): only after asking, about ten a second, for every source, until told to stop.
Thread.sleep(forTimeInterval: 0.3)
check(watcher.messages("FMLv").isEmpty, "levels were sent before they were asked for")
watcher.send(Watcher.SFLN.self, [1, 0, 0, 0])
Thread.sleep(forTimeInterval: 1.05)
watcher.send(Watcher.SFLN.self, [0, 0, 0, 0])
Thread.sleep(forTimeInterval: 0.3)
let meterTicks = watcher.messages("FDLv").count, sourceLevels = watcher.messages("FMLv")
let fairlightSources = Set(watcher.messages("FASP").map { Array($0[0 ..< 2] + $0[8 ..< 16]) })
check(meterTicks >= 8 && meterTicks <= 13, "\(meterTicks) master levels in a second, wanted about 10")
check(sourceLevels.count == meterTicks * fairlightSources.count, "\(sourceLevels.count) source levels for \(fairlightSources.count) sources over \(meterTicks) ticks")
check(Set(sourceLevels.map { Array($0[8 ..< 10] + $0[0 ..< 8]) }) == fairlightSources, "the source levels don't cover the sources")
let leftLevel = Int16(bitPattern: UInt16(sourceLevels.last![32]) << 8 | UInt16(sourceLevels.last![33]))
check(leftLevel > -4000 && leftLevel < 0, "a source's level is \(leftLevel) cB, wanted around -1800")
Thread.sleep(forTimeInterval: 0.3)
check(watcher.messages("FDLv").count == meterTicks, "levels kept coming after they were stopped")

// An audio source's on-air light (FMTl) follows its mix option: input 1 on AFV (CFSP mask 256, mix option 4) is on air
// while input 1 is on program. As dual mono (CFIP mask 1, configuration 4) it has two mono sources, each with a light.
let stereoSource: [UInt8] = [255, 255, 255, 255, 255, 255, 1, 0], leftSource: [UInt8] = [255, 255, 255, 255, 255, 255, 255, 0], rightSource: [UInt8] = [255, 255, 255, 255, 255, 255, 255, 1]
func light(_ source: [UInt8]) -> UInt8? {
	guard let tally = watcher.messages("FMTl").last else { return nil }
	return stride(from: 8, to: 8 + Int(tally[1]) * 11, by: 11).first { Array(tally[$0 ..< $0 + 10]) == source + [0, 1] }.map { tally[$0 + 10] }
}
watcher.send(Watcher.CFSP.self, [1, 0, 0, 1, 0, 0, 0, 0] + stereoSource + [UInt8](repeating: 0, count: 28) + [4, 0, 0, 0])
watcher.send(Watcher.CPgI.self, [0, 0, 0, 1])
watcher.wait(5, "input 1's audio isn't on air on AFV with input 1 on program") { light(stereoSource) == 1 }
watcher.send(Watcher.CPgI.self, [0, 0, 0, 2])
watcher.wait(5, "input 1's audio is still on air on AFV with input 2 on program") { light(stereoSource) == 0 }
watcher.send(Watcher.CFIP.self, [1, 0, 0, 1, 4, 0, 0, 0])
watcher.wait(5, "input 1 didn't get two mono sources as dual mono") {
	light(leftSource) == 0 && light(rightSource) == 0 && light(stereoSource) == nil && watcher.messages("FASD").contains { $0[1] == 1 && Array($0[8 ..< 16]) == stereoSource }
}
watcher.send(Watcher.CFIP.self, [1, 0, 0, 1, 2, 0, 0, 0])
watcher.wait(5, "input 1 didn't get its stereo source back") { light(leftSource) == nil && light(stereoSource) == 0 }

// Still capture into the first free slot, named as a switcher names it, then clearing it.
func stillSlots() -> [UInt16: [UInt8]] {
	var slots = [UInt16: [UInt8]]()
	for message in watcher.messages("MPfe") where message[0] == 0 { slots[UInt16(message[2]) << 8 | UInt16(message[3])] = message }
	return slots
}
let freeSlot = stillSlots().filter { $0.value[4] == 0 }.keys.min()!
watcher.send(Watcher.Capt.self, [])
watcher.wait(5, "no capture announced in still \(freeSlot + 1)") {
	stillSlots()[freeSlot].map { $0[4] == 1 && String(decoding: $0[24...].prefix { $0 != 0 }, as: UTF8.self) == "Capture \(freeSlot + 1)" } ?? false
}
watcher.send(Watcher.CSTL.self, [UInt8(freeSlot), 0, 0, 0])
watcher.wait(5, "still \(freeSlot + 1) was never cleared") { stillSlots()[freeSlot]?[4] == 0 }
// Rename still 4 (uploaded at the start), keeping its hash.
let stillName = Array("Renamed still".utf8), oldHash = stillSlots()[3].map { Array($0[5 ..< 21]) }
watcher.send(Watcher.SMPS.self, [3] + stillName + [UInt8](repeating: 0, count: 67 - stillName.count))
watcher.wait(5, "still 4 was never renamed") {
	stillSlots()[3].map { String(decoding: $0[24...].prefix { $0 != 0 }, as: UTF8.self) == "Renamed still" && Array($0[5 ..< 21]) == oldHash } ?? false
}

// Broken transfer messages, which anything can send to the port: too short, or with less data than they say, they're left
// out; a picture over 8K is refused; a run far longer than the picture ends with it, as does one cut short at the end.
watcher.send(Watcher.FTSD.self, []); watcher.send(Watcher.FTFD.self, []); watcher.send(Watcher.FTDa.self, []); watcher.send(Watcher.FTDa.self, [0x70, 1, 0xff, 0xff, 0])
let refusals = watcher.messages("FTDE").count
watcher.send(Watcher.FTSD.self, [0x70, 1, 0, 0, 0, 0, 0, UInt8(freeSlot), 0xff, 0xff, 0xff, 0xf8, 0, 1, 0, 0])
watcher.wait(5, "a 4 GB still wasn't refused") { watcher.messages("FTDE").count == refusals + 1 }
let marker = [UInt8](repeating: 0xfe, count: 8), endlessRun = marker + [UInt8](repeating: 0xff, count: 8) + [UInt8](repeating: 0x40, count: 8) + marker
watcher.send(Watcher.FTSD.self, [0x70, 1, 0, 0, 0, 0, 0, UInt8(freeSlot)] + withUnsafeBytes(of: UInt32(rgba.count).bigEndian, Array.init) + [0, 1, 0, 0])
watcher.send(Watcher.FTFD.self, [0x70, 1] + [UInt8](repeating: 0x41, count: 210))  // names that fill their fields
watcher.send(Watcher.FTDa.self, [0x70, 1, 0, UInt8(endlessRun.count)] + endlessRun)
watcher.wait(10, "a still with an endless run was never completed") { stillSlots()[freeSlot]?[4] == 1 && still!.slot == freeSlot }
check(still!.name == String(repeating: "A", count: 64) && still!.rgba.count == rgba.count, "a still with an endless run decoded to \(still!.rgba.count) bytes")
watcher.send(Watcher.CSTL.self, [UInt8(freeSlot), 0, 0, 0])
watcher.wait(5, "that still was never cleared") { stillSlots()[freeSlot]?[4] == 0 }

// Camera control: set camera 1's video parameter 13 (Int8) to 5, then adjust it by +3; also a new Float parameter.
func camera(_ source: UInt8, _ category: UInt8, _ parameter: UInt8) -> [UInt8]? { watcher.messages("CCdP").last { Array($0[0 ..< 3]) == [source, category, parameter] } }
watcher.send(Watcher.CCmd.self, [1, 1, 13, 0, 1, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 5, 0, 0, 0, 0, 0, 0, 0])
watcher.wait(5, "camera 1 parameter 1.13 never became 5") { camera(1, 1, 13).map { $0[3] == 1 && $0[5] == 1 && $0[16] == 5 } ?? false }
watcher.send(Watcher.CCmd.self, [1, 1, 13, 1, 1, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 3, 0, 0, 0, 0, 0, 0, 0])
watcher.wait(5, "camera 1 parameter 1.13 never became 8") { camera(1, 1, 13)?[16] == 8 }
watcher.send(Watcher.CCmd.self, [2, 0, 3, 0, 0x80, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0x04, 0x00, 0, 0, 0, 0, 0, 0])
watcher.wait(5, "camera 2's aperture never became 0.5") { camera(2, 0, 3).map { $0[3] == 0x80 && $0[7] == 1 && $0[16] == 4 && $0[17] == 0 } ?? false }

// A 64-bit parameter at its limit stays there when it's adjusted further.
let largest: [UInt8] = [0x7f] + [UInt8](repeating: 0xff, count: 7)
watcher.send(Watcher.CCmd.self, [1, 200, 200, 0, 4, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0] + largest)
watcher.send(Watcher.CCmd.self, [1, 200, 200, 1, 4, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0] + largest)
watcher.wait(5, "a 64-bit camera parameter didn't stay at its limit") { watcher.messages("CCdP").filter { Array($0[0 ..< 3]) == [1, 200, 200] }.map { Array($0[16...]) } == [largest, largest] }

// 600 more camera parameters, as when ATEM Software Control sets up a big switcher's cameras: the state a new
// controller gets has that many separate messages, which must still be packed into few enough packets to be sent.
for source in UInt8(10) ..< 25 {
	for parameter in UInt8(0) ..< 40 {
		watcher.send(Watcher.CCmd.self, [source, 200, parameter, 0, 1, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0])
	}
}
watcher.wait(10, "the 600 camera parameters were never all set") { camera(24, 200, 39) != nil }
let crowdedLatecomer = try Watcher()
crowdedLatecomer.wait(10, "a new controller never got the state with 600 camera parameters") {
	crowdedLatecomer.messages("CCdP").contains { Array($0[0 ..< 3]) == [24, 200, 39] }
}

// Clip upload, as ATEM Software Control does it: each frame into store clip + 1, then the clip's name and frame count.
var clipFrames = [Data]()
for (frame, colour) in [[200, 40, 40, 255], [40, 200, 40, 255], [40, 40, 200, 255]].enumerated() {
	let pixels = Data(Array([[UInt8]](repeating: colour.map(UInt8.init), count: 1920 * 1080).joined()))
	clipFrames.append(Media.encodeRunLength(rgbData: pixels))
	controller.uploadClipFrame(clip: 0, frame: UInt16(frame), data: clipFrames[frame], uncompressedSize: UInt32(pixels.count), name: "Check clip \(frame)")
	watcher.wait(30, "clip 1 frame \(frame + 1) was never announced") { watcher.messages("MPfe").contains { $0[0] == 1 && $0[3] == UInt8(frame) && $0[4] == 1 } }
}
let clipName = Array("Check clip".utf8)
watcher.send(Watcher.SMPC.self, [3, 0] + clipName + [UInt8](repeating: 0, count: 64 - clipName.count) + [0, 3])
watcher.wait(5, "clip 1 was never named") {
	watcher.messages("MPCS").last.map { $0[0] == 0 && $0[1] == 1 && Array($0[2 ..< 12]) == clipName && $0[66] == 0 && $0[67] == 3 } ?? false
}
check(downloadFrame(store: 1, slot: 1) == clipFrames[1], "downloaded clip frame 2 isn't the uploaded one")
// Clip 1's audio is renamed (SMPA: clip, name) and cleared (CMPA: clip); MPAS: clip + 1, has audio, hash, name at 18.
let audioName = Array("Check audio".utf8)
watcher.send(Watcher.SMPA.self, [0] + audioName + [UInt8](repeating: 0, count: 64 - audioName.count) + [0, 0, 0])
watcher.wait(5, "clip 1's audio was never named") { watcher.messages("MPAS").last { $0[0] == 1 }.map { Array($0[18 ..< 29]) == audioName } ?? false }
watcher.send(Watcher.CMPA.self, [0, 0, 0, 0])
watcher.wait(5, "clip 1's audio was never cleared") { watcher.messages("MPAS").last { $0[0] == 1 }.map { $0[1 ..< 82].allSatisfy { $0 == 0 } } ?? false }
// Input 1's camera model (InMp: input, -, -, model UInt32), sent with the title it's reported in.
watcher.send(Watcher.InMp.self, [0, 1, 0, 0, 0, 0, 0, 7])
watcher.wait(5, "input 1's camera model never became 7") { watcher.messages("InMp").last { $0[1] == 1 }.map { $0[7] == 7 } ?? false }

// Media player 1 plays the clip: RCPS advances a frame each frame, then stops on the last one, or loops to the first.
// MPSS: mask, player, type (2 clip), still, clip. SCPS: mask, player, playing, loop, at beginning, -, frame (UInt16).
watcher.send(Watcher.MPSS.self, [0x05, 0, 2, 0, 0, 0, 0, 0])
watcher.send(Watcher.SCPS.self, [0x0f, 0, 1, 0, 1, 0, 0, 0])
watcher.wait(5, "media player 1 never stopped on the clip's last frame") {
	watcher.messages("RCPS").last.map { $0[0] == 0 && $0[1] == 0 && $0[4] == 0 && $0[5] == 2 } ?? false
}
// Cueing it back is frame 0, without the command naming the frame.
watcher.send(Watcher.SCPS.self, [0x04, 0, 0, 0, 1, 0, 0, 0])
watcher.wait(5, "media player 1 never went back to the clip's first frame") {
	watcher.messages("RCPS").last.map { $0[0] == 0 && $0[3] == 1 && $0[4] == 0 && $0[5] == 0 } ?? false
}
watcher.send(Watcher.SCPS.self, [0x0f, 0, 1, 1, 1, 0, 0, 0])
watcher.wait(5, "media player 1 never looped the clip") {
	watcher.messages("RCPS").filter { $0[0] == 0 && $0[1] == 1 }.map { $0[5] }.drop { $0 != 2 }.contains(0)
}
watcher.send(Watcher.SCPS.self, [0x01, 0, 0, 0, 0, 0, 0, 0])
// Stopped before the stinger starts, so a late frame of the loop isn't taken for the stinger's.
watcher.wait(5, "media player 1 never stopped looping") { watcher.messages("RCPS").last { $0[0] == 0 }.map { $0[1] == 0 } ?? false }
// A stinger from media player 1 (CTSt: mask 0x61, mix effect, media player 1, preroll 1 at 12, clip duration 3 at 14)
// plays its clip from frame 2, as the preroll trims its start, and the player is cued back to the start when the
// transition ends.
watcher.send(Watcher.CTSt.self, [0, 0x61, 0, 1] + [UInt8](repeating: 0, count: 8) + [0, 1, 0, 3, 0, 0, 0, 0])
watcher.send(Watcher.CTTp.self, [1, 0, 4, 0])
let stingerFrom = watcher.messages("RCPS").count
watcher.send(Watcher.DAut.self, [0, 0, 0, 0])
watcher.wait(5, "the stinger never played media player 1 from its preroll") {
	watcher.messages("RCPS").dropFirst(stingerFrom).first { $0[0] == 0 && $0[1] == 1 }.map { $0[3] == 0 && $0[5] == 1 } ?? false
}
watcher.wait(5, "media player 1 wasn't cued back after the stinger") {
	watcher.latest("TrPs").map { $0[1] == 0 } ?? false && watcher.messages("RCPS").last { $0[0] == 0 }.map { $0[1] == 0 && $0[3] == 1 && $0[5] == 0 } ?? false
}
watcher.send(Watcher.CTTp.self, [1, 0, 0, 0])

// The media pool split gives clip 1 50 frames: frame 51 is refused (FTDE: transfer, error 2), and shrinking clip 1 to 2
// frames clears its 3.
watcher.uploadClipFrame(clip: 0, frame: 50, data: clipFrames[0], uncompressedSize: UInt32(1920 * 1080 * 4))
watcher.wait(10, "clip 1 frame 51 wasn't refused") { watcher.messages("FTDE").contains { $0[2] == 2 } }
check(!watcher.messages("MPfe").contains { $0[0] == 1 && $0[3] == 50 }, "clip 1 frame 51 was stored")
watcher.send(Watcher.CMPS.self, [0, 2, 0, 100, 0, 0, 0, 0])
watcher.wait(5, "shrinking clip 1 to 2 frames didn't clear it") { watcher.messages("MPCS").last { $0[0] == 0 }.map { $0[1] == 0 } ?? false }

// Clear the media pool: every still and the clip.
watcher.send(Watcher.CLMP.self, [])
watcher.wait(5, "the media pool was never cleared") {
	stillSlots().values.allSatisfy { $0[4] == 0 } && watcher.messages("MPCS").last { $0[0] == 0 }.map { $0[1] == 0 } ?? false
}
// The video standard: one the switcher doesn't have (720p50) is refused; a new one erases the media pool.
watcher.send(Watcher.Capt.self, [])
watcher.wait(5, "no capture announced in still 1") { stillSlots()[0]?[4] == 1 }
let videoMode = watcher.messages("VidM").last![0], videoModes = watcher.messages("VidM").count
watcher.send(Watcher.CVdM.self, [4, 0, 0, 0])
watcher.send(Watcher.CVdM.self, [videoMode == 12 ? 13 : 12, 0, 0, 0])
watcher.wait(5, "a new video standard didn't erase the media pool") { watcher.messages("VidM").last?[0] == (videoMode == 12 ? 13 : 12) && stillSlots()[0]?[4] == 0 }
check(watcher.messages("VidM").count == videoModes + 1, "the switcher took a video standard it doesn't have")
watcher.send(Watcher.CVdM.self, [videoMode, 0, 0, 0])

// HyperDeck 1 (connected in the recording, on input 8, auto roll on, 30 frames a second): choose clip 10 (26 s 22 f),
// cue it 12 frames before its end and play it as a single clip, so it stops on its last frame. Then jog back 5 frames.
let deckTime = { (m: [UInt8], at: Int) in Array(m[at + 1 ..< at + 5]) }
watcher.send(Watcher.CXSS.self, [2, 0, 0, 0, 0, 0, 0, 9])
watcher.wait(5, "HyperDeck 1 never chose clip 10") { watcher.messages("RXSS").last { $0[1] == 0 }?[8 ..< 12] == [0, 0, 0, 9] }
watcher.send(Watcher.CXCP.self, [27, 0, 0, 0, 0, 1, 0, 0, 0, 100, 0, 0, 0, 26, 10, 0, 0, 0, 0, 0])
watcher.wait(5, "HyperDeck 1 never played to the end of clip 10 and stopped") {
	watcher.messages("RXCP").last { $0[1] == 0 }.map { $0[2] == 1 && deckTime($0, 8) == [0, 0, 26, 21] } ?? false
}
check(watcher.messages("RXCP").contains { $0[1] == 0 && $0[2] == 0 && deckTime($0, 8) == [0, 0, 26, 15] }, "HyperDeck 1 didn't play frame by frame")
watcher.send(Watcher.CXCP.self, [32, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 5])
watcher.wait(5, "HyperDeck 1 never jogged back 5 frames") { watcher.messages("RXCP").last { $0[1] == 0 }.map { deckTime($0, 8) == [0, 0, 26, 16] } ?? false }
// Auto roll: cutting input 8 to program plays the deck; then stop it.
watcher.send(Watcher.CPgI.self, [0, 0, 0, 8])
watcher.wait(5, "HyperDeck 1 never rolled when its input went to program") {
	watcher.messages("RXCP").last { $0[1] == 0 }.map { $0[2] == 0 && $0[6 ..< 8] == [0, 100] } ?? false
}
watcher.send(Watcher.CXCP.self, [1, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
watcher.wait(5, "HyperDeck 1 never stopped") { watcher.messages("RXCP").last { $0[1] == 0 }?[2] == 1 }

// What the multiview draws of masks, crops and borders: a luma key's and a downstream key's mask, a DVE key's crop and
// dark red border, and SuperSource box 1's crop and cyan border.
watcher.send(Watcher.CKMs.self, [0x1f, 0, 0, 1, 0, 0, 0xdc, 0xd8, 0xc1, 0x80, 0xf0, 0x60])
watcher.send(Watcher.CDsM.self, [0x1f, 0, 1, 0, 0, 0, 0xdc, 0xd8, 0, 0, 0x3e, 0x80])
watcher.send(Watcher.CKTp.self, [1, 0, 1, 3, 0, 0, 0, 0])
var dve: [UInt8] = [0x03, 0xff, 0xff, 0xff, 0, 1] + [UInt8](repeating: 0, count: 58)
dve.replaceSubrange(8 ..< 16, with: [0, 0, 1, 0xf4, 0, 0, 1, 0xf4])  // half size
dve[28] = 1; dve[33] = 50; dve[40] = 100; dve.replaceSubrange(44 ..< 48, with: [3, 0xe8, 1, 0xf4])
dve[51] = 1; dve.replaceSubrange(52 ..< 58, with: [7, 0xd0, 0, 0, 0x0f, 0xa0])  // top 2000, left 4000
watcher.send(Watcher.CKDV.self, dve)
watcher.send(Watcher.CSBP.self, [1, 0x61, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0x0b, 0xb8, 0, 0, 0x17, 0x70, 0, 0])
watcher.send(Watcher.CSSB.self, [3, 0x87, 0, 0, 1, 0, 8, 0, 8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 7, 8, 3, 0xe8, 1, 0xf4])
func near(_ a: Double?, _ b: Double) -> Bool { a.map { abs($0 - b) < 0.001 } ?? false }
watcher.wait(5, "the picture never had the masks, crops and borders") {
	let picture = pictureLock.withLock { latestPicture }
	guard let keys = picture.keys[0], keys.count > 1, let superSource = picture.superSources[0], let box = superSource.boxes.first else { return false }
	return near(keys[0].mask?.bottom, -9) && near(keys[0].mask?.left, -16) && near(keys[0].mask?.right, -4)
		&& near(picture.downstreamKeys.first?.mask?.right, 16)
		&& near(keys[1].crop?.top, 2.0 / 18) && near(keys[1].crop?.left, 4.0 / 32)
		&& near(keys[1].border?.outer.sides, 0.5 / 18) && near(keys[1].border?.luma, 0.5)
		&& near(box.crop?.top, 3.0 / 18) && near(box.crop?.left, 6.0 / 32)
		&& near(box.border?.hue, 0.5) && near(box.border?.outer.ends, 0.5 / 18)
}
// A chroma key samples its key colour from under the box, then removes that colour and keeps others.
watcher.send(Watcher.CKTp.self, [1, 0, 0, 1, 0, 0, 0, 0])
watcher.send(Watcher.CACC.self, [1, 0, 0, 1] + [UInt8](repeating: 0, count: 16))
watcher.wait(5, "the sample box never set the key colour to green") {
	watcher.messages("KACC").last { $0[0] == 0 && $0[1] == 0 }?[10 ..< 16] == [0x1b, 0xf0, 0x04, 0x7a, 0x01, 0xca]
}
watcher.wait(5, "the picture never had the sampled chroma key") {
	guard let key = pictureLock.withLock({ latestPicture }).keys[0]?.first, let chroma = key.chroma, key.sample != nil else { return false }
	return chroma.apply(red: 0, green: 1, blue: 0).alpha < 0.01 && chroma.apply(red: 0.1, green: 0.7, blue: 0.2).alpha < 0.5
		&& chroma.apply(red: 0.8, green: 0.6, blue: 0.5).alpha > 0.99 && chroma.apply(red: 0.5, green: 0.5, blue: 0.5).alpha > 0.99
}

// The browser viewer serves its page, the picture as JSON (with the key and SuperSource above) and stills, shrunk.
let web = WebViewer(model: model)
web.show(pictureLock.withLock { latestPicture })
web.store(Still(slot: 5, name: "Web", width: 1920, height: 1080, rgba: Data(repeating: 200, count: 1920 * 1080 * 4)))
let (pageStatus, _, page) = web.respond(to: "/")
check(pageStatus == .ok && String(decoding: page, as: UTF8.self).contains("viewer.js"), "the browser viewer's page isn't served")
check(web.respond(to: "/viewer.js").0 == .ok, "the browser viewer's script isn't served")
let (jsonStatus, _, json) = web.respond(to: "/picture")
let served = try? JSONSerialization.jsonObject(with: Data(json)) as? [String: Any]
let servedKeys = (served?["keys"] as? [String: Any])?["0"] as? [[String: Any]]
check(jsonStatus == .ok && (served?["multiviews"] as? [Any])?.count == 1 && servedKeys?.first?["chroma"] != nil
	&& (served?["superSources"] as? [String: Any])?["0"] != nil && (served?["stills"] as? [String: Any])?["5"] != nil,
      "the browser viewer's picture is missing parts: \(String(decoding: json.prefix(300), as: UTF8.self))")
let (stillStatus, _, served5) = web.respond(to: "/still/5")
check(stillStatus == .ok && served5.count == 8 + 960 * 540 * 4 && served5[0 ..< 8] == [0, 0, 3, 0xc0, 0, 0, 2, 0x1c] && served5[8] == 200,
      "the browser viewer's still isn't 960x540 RGBA")
check(web.respond(to: "/still/6").0 == .notFound, "the browser viewer serves a still that isn't there")
// An input's file comes in byte ranges (browsers play video that way).
let inputFile = startupStates.appending(path: "input.mp4")
try? FileManager.default.createDirectory(at: startupStates, withIntermediateDirectories: true)
try Data("0123456789".utf8).write(to: inputFile)
web.setInputs([3: inputFile])
func request(_ method: HTTPMethod, _ uri: String, headers: [(String, String)] = [], body: [UInt8] = []) -> WebViewer.Response {
	web.respond(to: HTTPRequestHead(version: .http1_1, method: method, uri: uri, headers: HTTPHeaders(headers)), body: body)
}
let part = request(.GET, "/input/3?v=1", headers: [("Range", "bytes=2-5")])
check(part.status == .partialContent && part.body == Array("2345".utf8) && part.type == "video/mp4"
	&& part.headers.contains { $0 == ("Content-Range", "bytes 2-5/10") }, "an input file's byte range isn't served")
check(request(.GET, "/input/4").status == .notFound, "the browser viewer serves an input that has no file")
// Still capture and chroma sampling go to an open page (one asked for the picture just now) and come back by POST.
let (frameWidth, frameHeight) = pictureLock.withLock { latestPicture.frameSize }
var captured: Data??, sampled: (red: Double, green: Double, blue: Double)??
web.capture { captured = $0 }
web.sample(4, in: SwitcherPicture.Sample(x: 0, y: 0, size: 0.1)) { sampled = $0 }
let requests = (try? JSONSerialization.jsonObject(with: Data(web.respond(to: "/picture").2)) as? [String: Any])?["requests"] as? [String: Any]
let captureID = (requests?["captures"] as? [Int])?.first, sampleID = ((requests?["samples"] as? [[String: Any]])?.first?["id"] as? Int)
check(captureID != nil && sampleID != nil, "the picture doesn't carry the capture and sample requests: \(String(describing: requests))")
check(request(.POST, "/capture/\(captureID!)", body: [1, 2, 3]).status == .badRequest, "a capture of the wrong size was taken")
check(request(.POST, "/capture/\(captureID!)", body: [UInt8](repeating: 7, count: frameWidth * frameHeight * 4)).status == .noContent
	&& captured??.count == frameWidth * frameHeight * 4, "a page's capture didn't reach the simulator")
check(request(.POST, "/sample/\(sampleID!)", body: Array("[0.25, 0.5, 0.75]".utf8)).status == .noContent
	&& sampled??.green == 0.5, "a page's sampled colour didn't reach the simulator")
check(request(.POST, "/capture/\(captureID!)", body: [UInt8](repeating: 7, count: frameWidth * frameHeight * 4)).status == .notFound,
      "a capture was answered twice")

// And over a real socket: two requests on one kept-alive connection, then a POST body.
try web.start()
func fetch(_ path: String, method: String = "GET", headers: [String: String] = [:], body: Data? = nil) -> (status: Int, body: Data)? {
	var request = URLRequest(url: URL(string: "http://127.0.0.1:\(WebViewer.port)\(path)")!)
	request.httpMethod = method
	request.httpBody = body
	for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
	let done = DispatchSemaphore(value: 0)
	var result: (Int, Data)?
	URLSession.shared.dataTask(with: request) { data, response, _ in
		if let status = (response as? HTTPURLResponse)?.statusCode { result = (status, data ?? Data()) }
		done.signal()
	}.resume()
	wait(done, 10, "the browser viewer didn't answer \(method) \(path)")
	return result
}
let servedPicture = fetch("/picture"), servedScript = fetch("/viewer.js")
check(servedPicture?.status == 200 && (try? JSONSerialization.jsonObject(with: servedPicture!.body)) != nil, "the browser viewer doesn't serve the picture over TCP")
check(servedScript?.status == 200 && servedScript!.body.count > 1000, "the browser viewer doesn't serve its script over TCP")
check(fetch("/sample/999999", method: "POST", body: Data("[0, 0, 0]".utf8))?.status == 404, "a POST over TCP wasn't answered")
web.stop()

// MARK: Control page
// Where there's no app window, the browser page powers the switcher, picks its model and takes input files.
try switcher.close().wait()
let controlFolder = startupStates.appending(path: "Control")
let control = SimulatorControl(folder: controlFolder)
control.change {
	$0.model = "ATEM Mini Pro ISO"
	$0.on = true
}
control.start()
check(control.lastError == nil, "the control page's switcher didn't start: \(control.lastError ?? "")")
/// A request to the control page from `peer`, with the page's header and this computer's Host unless told otherwise.
func api(_ method: HTTPMethod, _ path: String, peer: String = "127.0.0.1", host: String = "127.0.0.1:9910", fromPage: Bool = true,
         headers: [(String, String)] = [], body: [UInt8] = []) -> WebViewer.Response {
	let head = HTTPRequestHead(version: .http1_1, method: method, uri: path,
	                           headers: HTTPHeaders([("Host", host)] + (fromPage ? [("X-ATEM-Simulator", "control")] : []) + headers))
	switch control.web.receive(head, peer: peer) {
	case .memory: return control.web.respond(to: head, body: body, peer: peer)
	case .file(let url):
		try? Data(body).write(to: url)
		return control.web.respond(to: head, body: [], peer: peer, file: url)
	case .refused(let refusal): return refusal
	}
}
func controlState() -> [String: Any] {
	(try? JSONSerialization.jsonObject(with: Data(api(.GET, "/api/state").body))) as? [String: Any] ?? [:]
}
/// Waits up to 10 seconds for the control page's state to settle as `condition` wants.
func waitForControl(_ what: String, _ condition: ([String: Any]) -> Bool) {
	let until = Date() + 10
	while Date() < until {
		let state = controlState()
		if state["busy"] as? Bool == false, condition(state) { return }
		Thread.sleep(forTimeInterval: 0.1)
	}
	check(false, "the control page never \(what): \(controlState())")
}
func controlInputs() -> [[String: Any]] { controlState()["inputs"] as? [[String: Any]] ?? [] }
waitForControl("showed the Mini Pro ISO's 4 inputs") {
	$0["on"] as? Bool == true && $0["model"] as? String == "ATEM Mini Pro ISO" && ($0["models"] as? [String])?.count == 15
		&& ($0["inputs"] as? [Any])?.count == 4
}
check(api(.GET, "/control").status == .ok, "the control page isn't served")
check(api(.POST, "/api/power", fromPage: false, body: Array(#"{"on": false}"#.utf8)).status == .forbidden, "a change without the page's header was taken")
check(api(.POST, "/api/power", host: "attacker.example", body: Array(#"{"on": false}"#.utf8)).status == .forbidden,
      "a change for another host name was taken (DNS rebinding)")
check(api(.POST, "/api/power", peer: "192.0.2.7", body: Array(#"{"on": false}"#.utf8)).status == .forbidden, "another computer changed settings")
check(api(.POST, "/api/input/2", headers: [("X-File-Name", "setup.exe")], body: [1]).status == .badRequest, "an input took a file it can't play")
check(api(.POST, "/api/model", body: Array(#"{"model": "ATEM Mini"}"#.utf8)).status == .noContent, "the model change wasn't taken")
waitForControl("switched to the ATEM Mini") { $0["model"] as? String == "ATEM Mini" && $0["on"] as? Bool == true }
// A file dropped on an input is kept (named safely) and served to output pages.
check(api(.POST, "/api/input/2", headers: [("X-File-Name", "..%2Fclip%20one.mp4")], body: Array("0123456789".utf8)).status == .noContent,
      "an input file wasn't taken")
waitForControl("showed input 2's file") { _ in controlInputs().contains { $0["id"] as? Int == 2 && $0["file"] as? String == "clip one.mp4" } }
check(control.web.respond(to: HTTPRequestHead(version: .http1_1, method: .GET, uri: "/input/2", headers: ["Range": "bytes=0-3"]), body: []).body
	== Array("0123".utf8), "an input file from the control page isn't served")
check(api(.POST, "/api/access", peer: "192.0.2.7", body: Array(#"{"allow": true}"#.utf8)).status == .forbidden, "another computer let itself in")
check(api(.POST, "/api/access", body: Array(#"{"allow": true}"#.utf8)).status == .noContent, "other computers couldn't be allowed")
waitForControl("allowed other computers") { $0["allowOtherComputers"] as? Bool == true }
// Opening it for real isn't checked: it would start on the screen of whoever runs this.
check(api(.POST, "/api/software-control", peer: "192.0.2.7").status == .forbidden, "another computer opened ATEM Software Control on this one")
let programFiles = controlFolder.appending(path: "Program Files (x86)")
let installed = programFiles.appending(path: "Blackmagic Design/Blackmagic ATEM Switchers/ATEM Software Control/ATEM Software Control.exe")
check(SoftwareControl.find(in: [programFiles.path]) == nil, "ATEM Software Control was found where it isn't installed")
try FileManager.default.createDirectory(at: installed.deletingLastPathComponent(), withIntermediateDirectories: true)
try Data().write(to: installed)
check(SoftwareControl.find(in: [controlFolder.path, programFiles.path])?.lastPathComponent == "ATEM Software Control.exe", "an installed ATEM Software Control wasn't found")
check(api(.POST, "/api/power", peer: "192.0.2.7", body: Array(#"{"on": false}"#.utf8)).status == .noContent, "an allowed computer couldn't change settings")
waitForControl("switched off") { $0["on"] as? Bool == false }
let reopened = SimulatorControl(folder: controlFolder).current
check(reopened.model == "ATEM Mini" && reopened.inputs["2"].map { FileManager.default.fileExists(atPath: $0) } == true && reopened.allowOtherComputers,
      "the control page's settings weren't kept: \(reopened)")
check(api(.POST, "/api/input/2/clear").status == .noContent, "an input file couldn't be cleared")
waitForControl("cleared input 2") { _ in true }
check(!FileManager.default.fileExists(atPath: reopened.inputs["2"]!), "a cleared input's file was left behind")
// Over a real socket, so the upload goes through the platform's server, written to disk as it arrives.
try control.web.start()
let bigFile = Data((0 ..< 3_000_000).map { UInt8(truncatingIfNeeded: $0 * 7) })
let servedControl = fetch("/control"); check(servedControl?.status == 200, "the control page isn't served over TCP: \(servedControl.map { "\($0.status) \(String(decoding: $0.body.prefix(200), as: UTF8.self))" } ?? "no answer")")
check(fetch("/api/input/1", method: "POST", headers: ["X-ATEM-Simulator": "control", "X-File-Name": "logo.png"], body: bigFile)?.status == 204,
      "an input file wasn't taken over TCP")
waitForControl("showed input 1's file") { _ in SimulatorControl(folder: controlFolder).current.inputs["1"] != nil }
let keptFile = SimulatorControl(folder: controlFolder).current.inputs["1"].flatMap { FileManager.default.contents(atPath: $0) }
check(keptFile == bigFile, "an input file sent over TCP wasn't kept whole (\(keptFile?.count ?? 0) of \(bigFile.count) bytes)")
check(fetch("/api/power", method: "POST", headers: ["X-File-Name": "x"], body: Data(#"{"on": true}"#.utf8))?.status == 403,
      "a change over TCP without the page's header was taken")
control.web.stop()
control.stop()

print("PASS: \(SwitcherModel.all.count) recordings load; as \(model.name): 1920x1080 still uploaded, decoded, announced and downloaded (\(String(format: "%.1f", downloadSeconds)) s), a download cancelled; clip placeholder downloaded; multiview source, layout and overlay changes applied and broadcast; settings (SuperSource boxes, media pool split, video mode, Fairlight input and master properties, loudness, talkback microphone gain, tally config, key type and fill, fade to black enabled, Fairlight aux outputs and analog inputs and aux shadow included), timecode, display clock, fly keys, resets, startup state save and clear, cut and tally, \(String(format: "%.2f", autoSeconds)) s auto, a flip-flop wipe, fade to black and cut, downstream key auto, input rename and name reset, macro record, upload, download (as steps), run (\(String(format: "%.2f", macroSeconds)) s), rename and saving work, recording and streaming start, count and stop, audio meters (\(meterTicks)/s for \(fairlightSources.count) sources) start and stop, still \(freeSlot + 1) captured and cleared, still 4 renamed, broken transfer messages left out, an audio routing output reset, a Fairlight mic pad turned on, remote sources added, set, rekeyed and removed, a VISCA IP camera added, set, pinged and removed, camera control set and adjusted (and 600 parameters reach a new controller), a 3-frame clip uploaded, named, downloaded, played and looped and run by a stinger from its preroll, its audio renamed and cleared, a camera model set, kept within the media pool split; key, downstream key and SuperSource masks, crops and borders reach the picture; a chroma key samples and removes its key colour, the media pool cleared, a HyperDeck clip chosen, played, stopped at its end, jogged and auto rolled, the browser viewer serves its page, picture, stills and input files and takes captures and samples from a page (also over TCP), the control page powers the switcher, changes its model, keeps input files (also over TCP), refuses changes from other sites and computers until allowed and keeps its settings, and new controllers get the current state")
exit(0)
