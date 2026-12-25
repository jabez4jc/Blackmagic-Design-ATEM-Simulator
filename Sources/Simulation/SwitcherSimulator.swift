import Atem
import Foundation
import NIOCore
import NIOPosix

/// A still, or a frame of a clip, that a controller uploaded into the media pool (or the switcher captured), decoded to
/// 8-bit RGBA (R, G, B, A byte order).
public struct Still {
	/// The still slot, or for a clip frame the frame number.
	public let slot: UInt16
	public let name: String
	public let width: Int
	public let height: Int
	public let rgba: Data
	/// The clip (0 …) this is a frame of, or nil for a still.
	public var clip: Int? = nil
	/// The slot was cleared: the still is gone, or for a clip frame the whole clip is.
	public var isCleared: Bool { width == 0 }
}

/// Answers ATEM Software Control the way the chosen switcher model would: settings commands change the switcher state
/// (starting as the model's recording) and are broadcast back, transitions run frame by frame, stills can be uploaded
/// and downloaded, and controllers that connect later get the current state. A startup state saved in `startupStates`
/// replaces the recording. Macros are kept in `savedMacros`, one file a model, through restarts.
public func simulateSwitcher(
	_ controllers: SwitcherConnections,
	model: SwitcherModel,
	startupStates: URL = StartupState.defaultFolder,
	savedMacros: URL = StartupState.macrosFolder,
	onStill: @escaping (Still) -> Void,
	onPicture: @escaping (SwitcherPicture) -> Void = { _ in },
	captureProgram: ((_ done: @escaping (_ rgba: Data?) -> Void) -> Void)? = nil,
	sampleColour: ((_ fill: UInt16, _ box: SwitcherPicture.Sample, _ done: @escaping (_ red: Double, _ green: Double, _ blue: Double) -> Void) -> Void)? = nil
) {
	let startup = StartupState(folder: startupStates, model: model)
	let recording = startup.load() ?? model.initialState
	let state = SwitcherState(recording: recording, protocolVersion: model.protocolNumber, hasOneDVE: model.hasOneDVE)
	assert(state.packets == recording, "the untouched state must replay the recording byte for byte")
	controllers.sendOnConnect { state.packets }
	// SRsv / SRcl: mode (always 0). Save or clear the startup state.
	controllers.when(title: "SRsv") { _, _ in try? startup.save(state) }
	controllers.when(title: "SRcl") { _, _ in startup.clear() }
	var mediaPlayers = false
	var transitions: Transitions?
	var hyperDecks: HyperDecks?
	var changed: () -> Void = {}
	// Where each sampling chroma keyer last took its colour from, by mix effect and keyer.
	var sampled = [[UInt64]: (fill: UInt16, box: SwitcherPicture.Sample)]()
	changed = {
		// Setup isn't on the event loop, so the media players start with the first change, which is.
		if !mediaPlayers, let loop = MultiThreadedEventLoopGroup.currentEventLoop {
			simulateMediaPlayers(controllers, state: state, on: loop, onChange: changed)
			mediaPlayers = true
		}
		transitions?.settle()
		let picture = SwitcherPicture.of(state)
		hyperDecks?.programChanged(picture.onProgram)
		// An advanced chroma key that's sampling takes its key colour from under the box whenever the box or fill changes.
		if let sampleColour, let loop = MultiThreadedEventLoopGroup.currentEventLoop {
			for (me, keys) in picture.keys {
				for (keyer, key) in keys.enumerated() {
					let index = [UInt64(me), UInt64(keyer)]
					guard let box = key.sample else { sampled[index] = nil; continue }
					guard sampled[index]?.fill != key.fill || sampled[index]?.box != box else { continue }
					sampled[index] = (key.fill, box)
					sampleColour(key.fill, box) { red, green, blue in
						loop.execute {
							let colour = ChromaKey.yCbCr(red: red, green: green, blue: blue)
							guard let length = state["KACC", index[0], index[1]]?.count, length >= 16 else { return }
							controllers.send(title: "KACC", data: state.update("KACC", index: index, length: length) {
								for (at, value) in [(10, colour.y), (12, colour.cb + 0.5), (14, colour.cr + 0.5)] {
									$0.write(UInt64((min(1, max(0, value)) * 10000).rounded()), at: Slot(at, 2))
								}
							})
							changed()
						}
					}
				}
			}
		}
		updateTally(controllers, state: state, picture: picture)
		updateAudioTally(controllers, state: state, onProgram: picture.onProgram)
		onPicture(picture)
	}
	changed()
	simulateSettings(controllers, state: state, onChange: changed)
	simulateMultiview(controllers, state: state, onChange: changed)
	transitions = Transitions(controllers, state: state, onChange: changed)
	let macros = Macros(controllers, state: state,
	                    saved: savedMacros.appending(path: model.name + ".data"), onChange: changed)
	_ = RecordingAndStreaming(controllers, state: state, onChange: changed)
	_ = AudioMeters(controllers, state: state)
	simulateCameraControl(controllers, state: state, onChange: changed)
	simulateResets(controllers, state: state, onChange: changed)
	simulateRemoteSources(controllers, state: state, onChange: changed)
	simulateVisca(controllers, state: state, onChange: changed)
	_ = Clocks(controllers, state: state, onChange: changed)
	_ = FlyKeys(controllers, state: state, onChange: changed)
	hyperDecks = HyperDecks(controllers, state: state, onChange: changed)

	// Media pool upload: lock the store, request chunks until the image is complete, then announce the filled slot.
	controllers.when { (request: Do.RequestLockPosition, connection) in
		connection.send(Did.ObtainLock(store: request.store))
		controllers.send(Did.ChangeLock(store: request.store, isLocked: true))
	}
	controllers.when { (request: Do.RequestLock, connection) in
		let locking = request.state != 0
		if locking { connection.send(Did.ObtainLock(store: request.store)) }
		controllers.send(Did.ChangeLock(store: request.store, isLocked: locking))
	}
	let uploads = StillUploads(state: state, onStill: onStill, macros: macros)
	controllers.when { (start: Do.StartDataTransfer, connection) in
		uploads.start(start, from: connection)
	}
	controllers.when { (file: Do.SetFileDescription, _) in
		uploads.describe(file)
	}
	controllers.when { (chunk: Do.TransferData, connection) in
		uploads.receive(chunk, from: connection, broadcastTo: controllers)
	}
	// Media pool download, which ATEM Software Control uses for its thumbnails.
	controllers.when { (request: Raw<Titles.FTSU>, connection) in
		uploads.download(request.data, to: connection)
	}
	controllers.when { (ack: Raw<Titles.FTUA>, connection) in
		uploads.acknowledge(ack.data, from: connection)
	}
	// FTAD: transfer ID (UInt16). Stops a download; the rest of it isn't sent.
	controllers.when(title: "FTAD") { data, _ in
		guard data.count >= 2 else { return }
		uploads.cancelDownload(UInt16(data[data.startIndex]) << 8 | UInt16(data[data.startIndex + 1]))
	}
	simulateMediaPool(controllers, state: state, uploads: uploads, captureProgram: captureProgram, onChange: changed)
}

/// Still capture, clearing stills and clips, and the video standard, which erases them. `captureProgram` supplies the
/// program picture as RGBA at the frame size, from any thread; without one a capture is mid grey.
func simulateMediaPool(_ controllers: SwitcherConnections, state: SwitcherState, uploads: StillUploads,
                       captureProgram: ((@escaping (Data?) -> Void) -> Void)?, onChange: @escaping () -> Void) {
	// Capt: capture program into the first free still slot, named as a switcher names it.
	controllers.when(title: "Capt") { _, _ in
		let loop = MultiThreadedEventLoopGroup.currentEventLoop!
		let store = { (rgba: Data?) in
			loop.execute {
				guard let slot = uploads.freeSlot else { return }
				let (width, height) = state.frameSize
				let grey = [UInt32](repeating: UInt32(littleEndian: 0xff80_8080), count: width * height).withUnsafeBytes { Data($0) }
				uploads.store(slot: slot, name: "Capture \(slot + 1)", rgba: rgba ?? grey, broadcastTo: controllers)
			}
		}
		if let captureProgram { captureProgram(store) } else { store(nil) }
	}
	// CSTL: still slot.
	controllers.when(title: "CSTL") { data, _ in
		guard let slot = data.first else { return }
		uploads.clear(slot: UInt16(slot), broadcastTo: controllers)
	}
	// SMPS: still slot, name (64). Renames a still, keeping its hash. Not in atem-connection; read from BMDSwitcherAPI's
	// CBMDSwitcherStills::SetName.
	controllers.when(title: "SMPS") { data, _ in
		let data = Array(data)
		guard data.count >= 65, let still = state["MPfe", 0, UInt64(data[0])], still.count >= 21, still[4] != 0 else { return }
		let name = String(decoding: data[1 ..< 65].prefix { $0 != 0 }, as: UTF8.self)
		let announcement = MediaPoolStill(slot: UInt16(data[0]), name: name, hash: Array(still[5 ..< 21])).dataBytes
		controllers.send(title: "MPfe", data: state.update("MPfe", index: [0, UInt64(data[0])], length: announcement.count) { $0 = announcement })
	}
	// CMPC: clip. MPCS: clip, used, name (64), frame count (UInt16). Its frames are MPfe in bank clip + 1.
	func clear(clip: UInt8) {
		guard state["MPCS", UInt64(clip)] != nil else { return }
		uploads.clear(clip: Int(clip))
		controllers.send(title: "MPCS", data: state.update("MPCS", index: [UInt64(clip)], length: 68) {
			$0.replaceSubrange(1 ..< min($0.count, 68), with: [UInt8](repeating: 0, count: min($0.count, 68) - 1))
		})
		for frame in state.all("MPfe") where frame.count >= 5 && frame[0] == clip + 1 && frame[4] != 0 {
			controllers.send(title: "MPfe", data: state.update("MPfe", index: [UInt64(frame[0]), frame.integer(at: Slot(2, 2))], length: 24) { $0[4] = 0 })
		}
	}
	controllers.when(title: "CMPC") { data, _ in
		guard let clip = data.first else { return }
		clear(clip: clip)
	}
	// SMPA: clip, name (64) → MPAS: the clip's audio renamed. CMPA: clip → MPAS: the clip's audio cleared. Not in
	// atem-connection; read from BMDSwitcherAPI's CBMDSwitcherClip::SetAudioName and SetAudioInvalid.
	controllers.when(title: "SMPA") { data, _ in
		let data = Array(data)
		guard data.count >= 65 else { return }
		clipAudio(state, controllers, clip: data[0]) { $0.replaceSubrange(18 ..< 82, with: data[1 ..< 65]) }
	}
	controllers.when(title: "CMPA") { data, _ in
		guard let clip = data.first else { return }
		clipAudio(state, controllers, clip: clip) { $0.replaceSubrange(1 ..< 82, with: [UInt8](repeating: 0, count: 81)) }
	}
	// CLMP: no fields. Empties every still and clip. Not in atem-connection; read from BMDSwitcherAPI's
	// CBMDSwitcherMediaPool::Clear.
	func clearAll() {
		for still in state.all("MPfe") where still.count >= 5 && still[0] == 0 && still[4] != 0 {
			uploads.clear(slot: UInt16(still.integer(at: Slot(2, 2))), broadcastTo: controllers)
		}
		for clip in state.all("MPCS") where clip.count >= 2 && clip[1] != 0 { clear(clip: clip[0]) }
	}
	controllers.when(title: "CLMP") { _, _ in clearAll() }
	// CVdM: video mode → VidM, when the switcher has it (_VMC: count (UInt16), -, -, then 13 bytes a mode, the mode
	// first). It erases the media pool on switchers with clips, and on the others when the picture size or scan changes,
	// as BMDSwitcherAPI's DoesVideoModeChangeClearMediaPool answers for every model.
	controllers.when(title: "CVdM") { data, _ in
		guard let mode = data.first, let current = state["VidM"]?.first, mode != current, let modes = state["_VMC"], modes.count >= 4,
		      stride(from: 4, to: min(modes.count, 4 + 13 * Int(modes.integer(at: Slot(0, 2)))), by: 13).contains(where: { modes[$0] == mode }) else { return }
		let old = state.frameSize, interlaced: Set<UInt8> = [6, 7, 29]
		controllers.send(title: "VidM", data: state.update("VidM", index: [], length: 4) { $0[0] = mode })
		if !state.all("MPCS").isEmpty || state.frameSize != old || interlaced.contains(mode) != interlaced.contains(current) { clearAll() }
		onChange()
	}
	// SMPC: mask, clip, name (64), frame count (UInt16) → MPCS. A frame count over the clip's share of the media pool
	// split (MPSp) is refused.
	controllers.when(title: "SMPC") { data, _ in
		let data = Array(data)
		guard data.count >= 68, state["MPCS", UInt64(data[1])] != nil,
			  data.integer(at: Slot(66, 2)) <= UInt64(clipLength(state, clip: Int(data[1])) ?? .max) else { return }
		controllers.send(title: "MPCS", data: state.update("MPCS", index: [UInt64(data[1])], length: 68) {
			$0[1] = 1
			$0.replaceSubrange(2 ..< 68, with: data[2 ..< 68])
		})
	}
	// CMPS: frames for clips 1 to 4 (UInt16 each) → MPSp: the same, then the frames left unassigned (UInt16). The total
	// stays the recording's; a split that doesn't fit is refused. A clip left shorter than its frames is cleared.
	controllers.when(title: "CMPS") { data, _ in
		let data = Array(data)
		guard data.count >= 8, let current = state["MPSp"], current.count >= 10 else { return }
		let frames = { (bytes: [UInt8]) in (0 ..< 4).reduce(0) { $0 + Int(bytes.integer(at: Slot($1 * 2, 2))) } }
		let total = frames(current) + Int(current.integer(at: Slot(8, 2)))
		guard frames(data) <= total else { return }
		controllers.send(title: "MPSp", data: state.update("MPSp", index: [], length: current.count) {
			$0.replaceSubrange(0 ..< 8, with: data[0 ..< 8])
			$0.write(UInt64(total - frames(data)), at: Slot(8, 2))
		})
		for clip in state.all("MPCS") where clip.count >= 68 && clip[1] != 0 && clip.integer(at: Slot(66, 2)) > data.integer(at: Slot(Int(clip[0]) * 2, 2)) {
			clear(clip: clip[0])
		}
	}
}

/// MPAS: clip + 1, has audio, hash (16), name (64). Read from BMDSwitcherAPI's
/// CBMDSwitcherClip::HandleAtomMediaPlayerAudioEntry. Changes a clip's audio and tells the controllers.
func clipAudio(_ state: SwitcherState, _ controllers: SwitcherConnections, clip: UInt8, _ change: (inout [UInt8]) -> Void) {
	guard let audio = state["MPAS", UInt64(clip) + 1], audio.count >= 82 else { return }
	controllers.send(title: "MPAS", data: state.update("MPAS", index: [UInt64(clip) + 1], length: audio.count, change))
}

/// The frames the media pool split (MPSp: frames for clips 1 to 4, UInt16 each) gives a clip; nil when there's no split.
func clipLength(_ state: SwitcherState, clip: Int) -> Int? {
	guard (0 ..< 4).contains(clip), let split = state["MPSp"], split.count >= clip * 2 + 2 else { return nil }
	return Int(split.integer(at: Slot(clip * 2, 2)))
}

/// Tally as a switcher's tally output gives it. TlIn: count, then per input bit 0 program, bit 1 preview. TlSr: count, then
/// source (UInt16) and the same bits per source. Sent only when they change.
func updateTally(_ controllers: SwitcherConnections, state: SwitcherState, picture: SwitcherPicture) {
	let flags = { (source: UInt16) -> UInt8 in (picture.onProgram.contains(source) ? 1 : 0) | (picture.onPreview.contains(source) ? 2 : 0) }

	if let inputs = state["TlIn"], inputs.count >= 2 {
		let count = Int(inputs.integer(at: Slot(0, 2)))
		var data = inputs
		for i in 0 ..< min(count, data.count - 2) { data[2 + i] = flags(UInt16(i + 1)) }
		if data != inputs { controllers.send(title: "TlIn", data: state.update("TlIn", index: [], length: data.count) { $0 = data }) }
	}
	if let sources = state["TlSr"], sources.count >= 2 {
		let count = Int(sources.integer(at: Slot(0, 2)))
		var data = sources
		for i in 0 ..< count where 4 + i * 3 < data.count { data[4 + i * 3] = flags(UInt16(data.integer(at: Slot(2 + i * 3, 2)))) }
		if data != sources { controllers.send(title: "TlSr", data: state.update("TlSr", index: [], length: data.count) { $0 = data }) }
	}
}

/// Media players playing a clip advance a frame each frame, then loop or stop at its last frame, and tell controllers.
/// RCPS: player, playing, loop, at beginning, clip frame (UInt16). MPCE: player, type (2 clip), still, clip.
/// MPCS: clip, used, name (64), frame count (UInt16).
func simulateMediaPlayers(_ controllers: SwitcherConnections, state: SwitcherState, on loop: EventLoop, onChange: @escaping () -> Void) {
	_ = FrameTimer(on: loop, every: state.frame) { _ in
		var changed = false
		for status in state.all("RCPS") where status.count >= 6 && status[1] != 0 {
			let player = UInt64(status[0])
			guard let source = state["MPCE", player], source.count >= 4, source[1] == 2,
				  let clip = state["MPCS", UInt64(source[3])], clip.count >= 68 else { continue }
			let count = Int(clip.integer(at: Slot(66, 2)))
			var next = Int(status.integer(at: Slot(4, 2))) + 1
			var playing = true
			if count > 0 && next > count {
				next = 0 // left at a frame of an earlier, longer clip
			} else if next >= count {
				if status[2] != 0 { next = 0 } else { (next, playing) = (max(0, count - 1), false) }
			}
			controllers.send(title: "RCPS", data: state.update("RCPS", index: [player], length: 8) {
				$0[1] = playing ? 1 : 0
				$0[3] = next == 0 ? 1 : 0
				$0.write(UInt64(next), at: Slot(4, 2))
			})
			changed = true
		}
		if changed { onChange() }
	}
}

/// Still, clip and macro uploads and downloads. Only touched from the switcher's event loop.
final class StillUploads {
	static let chunkSize: UInt16 = 1396
	static let chunksPerRequest: UInt16 = 20

	struct Upload {
		let start: Do.StartDataTransfer
		var name = "", description = ""
		var hash = [UInt8](repeating: 0, count: 16)
		var data = Data()
		/// What the received run-length encoded bytes expand to. The upload is done when this reaches `start.size`.
		var decodedSize = 0
		var scannedBytes = 0
		var chunksPending = StillUploads.chunksPerRequest
		/// A clip's audio: raw, not run-length encoded.
		var isAudio: Bool { start.store != 0 && start.mode == .write2 }
		/// A macro, into store 0xffff: raw too.
		var isMacro: Bool { start.store == StillUploads.macroStore }

		mutating func append(_ body: [UInt8]) {
			data.append(contentsOf: body)
			if isAudio || isMacro { return decodedSize = data.count }
			var offset = scannedBytes, size = decodedSize
			data.withUnsafeBytes { buffer in
				while offset + 8 <= buffer.count {
					if buffer.loadUnaligned(fromByteOffset: offset, as: UInt64.self) == Media.repeatMarker {
						guard offset + 24 <= buffer.count else { break } // run split across chunks: wait for the rest
						// A run longer than the picture completes it.
						size += Int(min(UInt64(bigEndian: buffer.loadUnaligned(fromByteOffset: offset + 8, as: UInt64.self)), UInt64(start.size))) * 8
						offset += 24
					} else {
						size += 8
						offset += 8
					}
				}
			}
			(scannedBytes, decodedSize) = (offset, size)
		}
	}

	private var uploads = [UInt16: Upload]()
	/// Run-length encoded data of uploaded stills and clip frames, by store and slot, to send back when a controller
	/// downloads them.
	private var stored = [Key: Data]()
	struct Key: Hashable { let store: UInt16, slot: UInt16 }
	/// Downloads in flight, by transfer ID: the chunks still to send, and how many sent chunks await an acknowledgement.
	private var downloads = [UInt16: (chunks: ArraySlice<[UInt8]>, unacknowledged: Int)]()
	private let onStill: (Still) -> Void
	private let macros: Macros

	private let state: SwitcherState

	/// Macros upload to and download from this store, by macro index.
	static let macroStore: UInt16 = 0xffff

	init(state: SwitcherState, onStill: @escaping (Still) -> Void, macros: Macros) {
		(self.state, self.onStill, self.macros) = (state, onStill, macros)
	}

	func start(_ start: Do.StartDataTransfer, from connection: ConnectionState) {
		// Store 0 is stills; store n is clip n - 1, with frames written in mode 1 and its audio in mode 256; store 0xffff
		// is macros, written in mode 768.
		if start.store == Self.macroStore {
			guard start.mode == .writeMacro else { return }
		} else {
			// A still slot or clip the switcher doesn't have, or a frame past the clip's share of the media pool split, is
			// refused, as is anything else not uploadable, a picture larger than 8K included.
			let clip = Int(start.store) - 1, frame = Int(start.frameNumber)
			let picture = start.mode == .write || clip < 0
			guard start.mode == .write || start.mode == .write2, !picture || (start.size > 0 && start.size % 8 == 0 && start.size <= 7680 * 4320 * 4), clip < 0 || state["MPCS", UInt64(clip)] != nil,
				  clip >= 0 || state["MPfe", 0, UInt64(frame)] != nil, clip < 0 || frame < clipLength(state, clip: clip) ?? .max else {
				// FTDE: transfer ID (UInt16), error (2: not found).
				return connection.send(title: "FTDE", data: [UInt8(start.transferID >> 8), UInt8(start.transferID & 0xff), 2, 0])
			}
		}
		uploads[start.transferID] = Upload(start: start)
		requestChunks(start.transferID, from: connection)
	}

	func describe(_ file: Do.SetFileDescription) {
		uploads[file.transferID]?.name = file.name
		uploads[file.transferID]?.description = file.description
		uploads[file.transferID]?.hash = Array(file.hash)
	}

	func receive(_ chunk: Do.TransferData, from connection: ConnectionState, broadcastTo controllers: SwitcherConnections) {
		guard var upload = uploads[chunk.transferID] else { return }
		upload.append(chunk.body)
		upload.chunksPending -= 1

		guard upload.decodedSize >= Int(upload.start.size) else {
			if upload.chunksPending == 0 {
				upload.chunksPending = Self.chunksPerRequest
				requestChunks(chunk.transferID, from: connection)
			}
			uploads[chunk.transferID] = upload
			return
		}

		uploads[chunk.transferID] = nil
		connection.send(Did.FinishDataTransfer(id: chunk.transferID))
		// ponytail: the sound itself is dropped; nothing plays it.
		guard !upload.isAudio else {
			let name = Array(upload.name.utf8.prefix(63)) + [UInt8](repeating: 0, count: 64 - min(upload.name.utf8.count, 63))
			return clipAudio(state, controllers, clip: UInt8(upload.start.store - 1)) {
				$0[1] = 1
				$0.replaceSubrange(2 ..< 18, with: upload.hash)
				$0.replaceSubrange(18 ..< 82, with: name)
			}
		}
		guard !upload.isMacro else {
			return macros.uploaded(upload.start.frameNumber, name: upload.name, description: upload.description, bytes: [UInt8](upload.data))
		}
		stored[Key(store: upload.start.store, slot: upload.start.frameNumber)] = upload.data
		guard upload.start.store == 0 else { return receivedClipFrame(upload, broadcastTo: controllers) }
		// Kept in the state too, so controllers that connect later see the still.
		let announcement = MediaPoolStill(slot: upload.start.frameNumber, name: upload.name, hash: upload.hash).dataBytes
		controllers.send(title: "MPfe", data: state.update("MPfe", index: [0, UInt64(upload.start.frameNumber)], length: announcement.count) { $0 = announcement })

		let pixels = Int(upload.start.size) / 4
		let width = Self.width(forPixelCount: pixels)
		onStill(Still(
			slot: upload.start.frameNumber,
			name: upload.name,
			width: width,
			height: pixels / width,
			rgba: Media.decodeRunLength(yuvData: upload.data, uncompressedByteCount: Int(upload.start.size))
		))
	}

	/// A clip frame is announced like a still, in its clip's bank, and kept for the app to play.
	private func receivedClipFrame(_ upload: Upload, broadcastTo controllers: SwitcherConnections) {
		let (bank, frame) = (UInt8(upload.start.store), upload.start.frameNumber)
		var announcement = MediaPoolStill(slot: frame, name: upload.name, hash: upload.hash).dataBytes
		announcement[0] = bank
		controllers.send(title: "MPfe", data: state.update("MPfe", index: [UInt64(bank), UInt64(frame)], length: announcement.count) { $0 = announcement })
		let pixels = Int(upload.start.size) / 4
		let width = Self.width(forPixelCount: pixels)
		onStill(Still(slot: frame, name: upload.name, width: width, height: pixels / width,
		              rgba: Media.decodeRunLength(yuvData: upload.data, uncompressedByteCount: Int(upload.start.size)), clip: Int(bank) - 1))
	}

	/// Drops a clip's frames.
	func clear(clip: Int) {
		stored = stored.filter { $0.key.store != clip + 1 }
		onStill(Still(slot: 0, name: "", width: 0, height: 0, rgba: Data(), clip: clip))
	}

	/// The first still slot nothing is in.
	var freeSlot: UInt16? {
		state.all("MPfe").first { $0.count >= 5 && $0[0] == 0 && $0[4] == 0 }.map { UInt16($0.integer(at: Slot(2, 2))) }
	}

	/// Stores a still made on the switcher (a capture) as if it had been uploaded, and announces it. A fresh hash, so
	/// controllers don't show a cached thumbnail.
	func store(slot: UInt16, name: String, rgba: Data, broadcastTo controllers: SwitcherConnections) {
		stored[Key(store: 0, slot: slot)] = Media.encodeRunLength(rgbData: rgba)
		let announcement = MediaPoolStill(slot: slot, name: name, hash: (0 ..< 16).map { _ in .random(in: 0 ... 255) }).dataBytes
		controllers.send(title: "MPfe", data: state.update("MPfe", index: [0, UInt64(slot)], length: announcement.count) { $0 = announcement })
		let width = Self.width(forPixelCount: rgba.count / 4)
		onStill(Still(slot: slot, name: name, width: width, height: rgba.count / 4 / width, rgba: rgba))
	}

	/// Empties a still slot: bank, -, slot (UInt16), unused, no hash or name.
	func clear(slot: UInt16, broadcastTo controllers: SwitcherConnections) {
		guard state["MPfe", 0, UInt64(slot)] != nil else { return }
		stored[Key(store: 0, slot: slot)] = nil
		let empty = [0, 0, UInt8(slot >> 8), UInt8(slot & 0xff)] + [UInt8](repeating: 0, count: 20)
		controllers.send(title: "MPfe", data: state.update("MPfe", index: [0, UInt64(slot)], length: empty.count) { $0 = empty })
		onStill(Still(slot: slot, name: "", width: 0, height: 0, rgba: Data()))
	}

	/// `FTSU`: transfer ID (UInt16), store (UInt16), 2 unused bytes, slot or clip frame (UInt16), type (UInt16).
	/// Answered with one `FTDa` chunk per `FTUA` acknowledgement, then `FTDC`.
	func download(_ request: [UInt8], to connection: ConnectionState) {
		guard request.count >= 8 else { return }
		let id = UInt16(request[0]) << 8 | UInt16(request[1])
		let store = UInt16(request[2]) << 8 | UInt16(request[3])
		let slot = UInt16(request[6]) << 8 | UInt16(request[7])
		// Store 0 is the stills; store n is clip n's frames, which are never uploaded here, so they always get a placeholder.
		// (Answering "not found" instead makes ATEM Software Control retry without end.)
		// Store 0xffff is macros: the bytes of one uploaded here, or none for others (their steps aren't in Blackmagic's format).
		let uploaded = stored[Key(store: store, slot: slot)]
		let data = store == Self.macroStore ? macros.file(slot)
			: [UInt8](uploaded ?? Self.placeholder(colour: Int(store) + Int(slot), pixels: state.frameSize.width * state.frameSize.height))
		guard !data.isEmpty else { return connection.send(Did.FinishDataTransfer(id: id)) }
		downloads[id] = (stride(from: 0, to: data.count, by: Self.downloadChunkSize)
			.map { Array(data[$0 ..< min($0 + Self.downloadChunkSize, data.count)]) }[...], 0)
		for _ in 0 ..< Self.downloadWindow { sendNextChunk(id, to: connection) }
	}

	/// `FTUA`: transfer ID (UInt16), slot (UInt8).
	func acknowledge(_ ack: [UInt8], from connection: ConnectionState) {
		guard ack.count >= 2 else { return }
		let id = UInt16(ack[0]) << 8 | UInt16(ack[1])
		guard var download = downloads[id] else { return }
		download.unacknowledged -= 1
		downloads[id] = download
		if download.chunks.isEmpty && download.unacknowledged == 0 {
			downloads[id] = nil
			connection.send(Did.FinishDataTransfer(id: id))
		} else {
			sendNextChunk(id, to: connection)
		}
	}

	func cancelDownload(_ id: UInt16) { downloads[id] = nil }

	/// Keeps `downloadWindow` chunks in flight: one chunk per acknowledgement is one chunk per round trip, minutes for a busy 1080p still.
	private func sendNextChunk(_ id: UInt16, to connection: ConnectionState) {
		guard let chunk = downloads[id]?.chunks.first else { return }
		downloads[id]!.chunks.removeFirst()
		downloads[id]!.unacknowledged += 1
		connection.send(Do.TransferData(transferID: id, data: chunk))
	}

	static let downloadWindow = 20
	static let downloadChunkSize = 1380

	/// A frame in one solid colour, for stills and clips that only exist in the recording.
	static func placeholder(colour index: Int, pixels: Int) -> Data {
		let colours: [[UInt8]] = [[200, 60, 60, 255], [60, 160, 80, 255], [60, 90, 200, 255], [200, 160, 40, 255], [140, 70, 180, 255], [40, 160, 170, 255]]
		let colour = colours[index % colours.count]
		// Two identical pixel pairs encode without a run, giving one pair's 8-byte YUV value.
		let pair = Media.encodeRunLength(rgbData: Data(colour + colour + colour + colour)).prefix(8)
		var data = Data()
		withUnsafeBytes(of: Media.repeatMarker) { data.append(contentsOf: $0) }
		withUnsafeBytes(of: UInt64(pixels / 2).bigEndian) { data.append(contentsOf: $0) }
		data.append(pair)
		return data
	}

	private func requestChunks(_ transferID: UInt16, from connection: ConnectionState) {
		connection.send(Do.RequestDataChunks(transferID: transferID, chunkSize: Self.chunkSize, chunkCount: Self.chunksPerRequest))
	}

	/// Stills are sent at the switcher's video resolution; only the pixel count is known, so map it back to a width.
	static func width(forPixelCount pixels: Int) -> Int {
		let known = [3840 * 2160: 3840, 1920 * 1080: 1920, 1280 * 720: 1280, 720 * 576: 720, 720 * 486: 720]
		return known[pixels] ?? max(1, Int((Double(pixels) * 16 / 9).squareRoot()))
	}
}

/// `MPfe`: tells controllers what is in a media pool still slot.
/// Byte layout matches the `MPfe` frames captured from a real switcher in Swift-Atem's initial state:
/// bank, pad, slot (UInt16), isUsed, hash (16), pad, name length (UInt16), name.
struct MediaPoolStill: SerializableMessage {
	static let title = Message.Title(string: "MPfe")

	let slot: UInt16
	let name: String
	let hash: [UInt8]

	init(slot: UInt16, name: String, hash: [UInt8]) {
		(self.slot, self.name, self.hash) = (slot, name, hash)
	}

	init(with bytes: ArraySlice<UInt8>) throws {
		let parsed = try Did.ChangeMediaPlayerFrameDescription(with: bytes)
		let start = bytes.startIndex
		self.init(slot: UInt16(bytes[start + 2]) << 8 | UInt16(bytes[start + 3]), name: parsed.name, hash: Array(bytes[start + 5 ..< start + 21]))
	}

	var dataBytes: [UInt8] {
		let nameBytes = Array(name.utf8.prefix(64))
		let hashBytes = Array((hash + Array(repeating: 0, count: 16)).prefix(16))
		var bytes: [UInt8] = [0, 0, UInt8(slot >> 8), UInt8(slot & 0xff), 1] + hashBytes + [0]
		bytes += [UInt8(nameBytes.count >> 8), UInt8(nameBytes.count & 0xff)] + nameBytes
		bytes += Array(repeating: 0, count: (4 - bytes.count % 4) % 4)
		return bytes
	}

	var debugDescription: String { "Media pool still \(slot): '\(name)'" }
}
