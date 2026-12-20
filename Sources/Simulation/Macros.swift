import Foundation
import Atem
import NIOCore
import NIOPosix

/// Macro recording and playback. A macro recorded here is the commands controllers sent while it recorded, with timed
/// pauses and user waits; running it feeds those commands back in as if a controller had sent them. Macros that came
/// with the model's recording have names but no steps, so running one only shows it running for a frame. A macro uploaded
/// as a file (by ATEM Software Control restoring a switcher's settings) is kept as it came, to download again, and runs the
/// steps `MacroFormat` reads from it; a macro recorded here downloads as a file of the steps `MacroFormat` can write.
/// Byte layouts follow Sofie atem-connection (`src/commands/Macro`). Only touched from the switcher's event loop.
final class Macros {
	enum Step { case command(String, [UInt8]), pause(frames: Int), userWait }

	/// Macro commands themselves, and meter requests, are never recorded into a macro.
	static let control: Set<String> = ["MAct", "MSRc", "MSlp", "MRCP", "CMPr", "SFLN", "SALN", "RFLP", "RAMP"]

	private let controllers: SwitcherConnections
	private let state: SwitcherState
	private let frame: TimeAmount
	private let onChange: () -> Void
	private var steps = [UInt16: [Step]]()
	/// Uploaded macros, as they came.
	private var files = [UInt16: [UInt8]]()
	private var recorder: (index: UInt16, name: [UInt8], description: [UInt8], steps: [Step])?
	private var player: (index: UInt16, next: Int, waiting: Bool, context: ConnectionState)?
	private var resume: Scheduled<Void>?
	/// Set while a macro's command is being handled, so it isn't recorded again.
	private var replaying = false
	/// Counts runs, so a macro that runs another (or itself) stops stepping through its own steps.
	private var runs = 0

	/// Where the macros are kept between runs, as a switcher keeps them through a restart; nil keeps them in memory only.
	private let saved: URL?
	private var loading = false

	init(_ controllers: SwitcherConnections, state: SwitcherState, frameRate: Double, saved: URL? = nil, onChange: @escaping () -> Void) {
		(self.controllers, self.state, self.onChange, self.saved) = (controllers, state, onChange, saved)
		frame = .nanoseconds(Int64(1_000_000_000 / frameRate))
		load()

		controllers.observe { [self] title, data, _ in
			guard recorder != nil, !replaying, !Self.control.contains(title) else { return }
			recorder!.steps.append(.command(title, Array(data)))
		}
		// MSRc: macro (UInt16), name length (UInt16), description length (UInt16), name, description.
		controllers.when(title: "MSRc") { [self] data, _ in
			let data = Array(data)
			guard data.count >= 6, recorder == nil, player == nil else { return }
			let index = UInt16(data.integer(at: Slot(0, 2)))
			let nameEnd = 6 + Int(data.integer(at: Slot(2, 2)))
			let descriptionEnd = nameEnd + Int(data.integer(at: Slot(4, 2)))
			guard index < count, descriptionEnd <= data.count else { return }
			recorder = (index, Array(data[6 ..< nameEnd]), Array(data[nameEnd ..< descriptionEnd]), [])
			recordingStatus(index, recording: true)
		}
		// MSlp: -, -, frames (UInt16).
		controllers.when(title: "MSlp") { [self] data, _ in
			let data = Array(data)
			guard data.count >= 4, recorder != nil else { return }
			recorder!.steps.append(.pause(frames: Int(data.integer(at: Slot(2, 2)))))
		}
		// MAct: macro (UInt16, 0xffff when the action needs none), action.
		controllers.when(title: "MAct") { [self] data, context in
			let data = Array(data)
			guard data.count >= 3 else { return }
			let index = UInt16(data.integer(at: Slot(0, 2)))
			switch data[2] {
			case 0: run(index, from: context)
			case 1: stop()
			case 2: finishRecording()
			case 3: recorder?.steps.append(.userWait)
			case 4: if player?.waiting == true { player!.waiting = false; advance() }
			case 5: delete(index)
			default: break
			}
		}
		// CMPr: mask (1 name, 2 description), -, macro (UInt16), name length (UInt16), description length (UInt16), name, description.
		controllers.when(title: "CMPr") { [self] data, _ in
			let data = Array(data)
			guard data.count >= 8 else { return }
			let index = UInt16(data.integer(at: Slot(2, 2)))
			let nameEnd = 8 + Int(data.integer(at: Slot(4, 2)))
			let descriptionEnd = nameEnd + Int(data.integer(at: Slot(6, 2)))
			guard index < count, descriptionEnd <= data.count else { return }
			let old = properties(index)
			setProperties(index, used: old.used,
			              name: data[0] & 1 != 0 ? Array(data[8 ..< nameEnd]) : old.name,
			              description: data[0] & 2 != 0 ? Array(data[nameEnd ..< descriptionEnd]) : old.description)
		}
	}

	/// The number of macros (`_MAC`).
	private var count: UInt16 { state["_MAC"].map { UInt16($0[0]) } ?? 100 }

	private func send(_ title: String, _ data: [UInt8]) {
		controllers.send(title: title, data: data)
		onChange()
	}

	// MARK: Properties

	/// MPrp: macro (UInt16), used, has unsupported operations, name length (UInt16), description length (UInt16), name, description.
	private func properties(_ index: UInt16) -> (used: Bool, name: [UInt8], description: [UInt8]) {
		guard let data = state["MPrp", UInt64(index)], data.count >= 8 else { return (false, [], []) }
		let nameEnd = min(data.count, 8 + Int(data.integer(at: Slot(4, 2))))
		let descriptionEnd = min(data.count, nameEnd + Int(data.integer(at: Slot(6, 2))))
		return (data[2] != 0, Array(data[8 ..< nameEnd]), Array(data[nameEnd ..< descriptionEnd]))
	}

	private func setProperties(_ index: UInt16, used: Bool, name: [UInt8], description: [UInt8], unsupported: Bool = false) {
		var data = [UInt8(index >> 8), UInt8(index & 0xff), used ? 1 : 0, unsupported ? 1 : 0,
		            UInt8(name.count >> 8), UInt8(name.count & 0xff), UInt8(description.count >> 8), UInt8(description.count & 0xff)]
		data += name + description
		data += [UInt8](repeating: 0, count: (4 - data.count % 4) % 4)
		send("MPrp", state.update("MPrp", index: [UInt64(index)], length: data.count) { $0 = data })
		save()
	}

	// MARK: Keeping macros

	/// One line a macro: index, used (0 or 1), then name, description and file (its steps in Blackmagic's format) in hex,
	/// separated by spaces. Recorded commands the file format doesn't cover are left out.
	private func save() {
		guard let saved, !loading else { return }
		let lines = state.all("MPrp").compactMap { data -> String? in
			guard data.count >= 8 else { return nil }
			let index = UInt16(data.integer(at: Slot(0, 2))), macro = properties(index)
			return ["\(index)", macro.used ? "1" : "0", hex(macro.name), hex(macro.description), hex(file(index))].joined(separator: " ")
		}
		try? FileManager.default.createDirectory(at: saved.deletingLastPathComponent(), withIntermediateDirectories: true)
		try? (lines.joined(separator: "\n") + "\n").write(to: saved, atomically: true, encoding: .utf8)
	}

	private func load() {
		guard let saved, let text = try? String(contentsOf: saved, encoding: .utf8) else { return }
		loading = true
		defer { loading = false }
		for line in text.split(whereSeparator: \.isNewline) {
			let fields = line.split(separator: " ", omittingEmptySubsequences: false)
			guard fields.count == 5, let index = UInt16(fields[0]), index < count,
				  let name = try? SwitcherModel.bytes(hex: fields[2]), let description = try? SwitcherModel.bytes(hex: fields[3]),
				  let bytes = try? SwitcherModel.bytes(hex: fields[4]) else { continue }
			guard fields[1] == "1" else { delete(index); continue }
			let decoded = MacroFormat.decode(bytes, protocolVersion: state.protocolVersion)
			(steps[index], files[index]) = (bytes.isEmpty ? nil : decoded.steps, bytes.isEmpty ? nil : bytes)
			setProperties(index, used: true, name: name, description: description, unsupported: decoded.unsupported)
		}
	}

	private func hex(_ bytes: [UInt8]) -> String { bytes.map { String(format: "%02x", $0) }.joined() }

	private func delete(_ index: UInt16) {
		guard index < count, player?.index != index, recorder?.index != index else { return }
		steps[index] = nil
		files[index] = nil
		setProperties(index, used: false, name: [], description: [])
	}

	// MARK: Files

	/// Keeps an uploaded macro and announces it, unless that macro is running or recording. Steps that can't be read are
	/// skipped, and the macro is marked as having unsupported operations.
	func uploaded(_ index: UInt16, name: String, description: String, bytes: [UInt8]) {
		guard index < count, player?.index != index, recorder?.index != index else { return }
		let decoded = MacroFormat.decode(bytes, protocolVersion: state.protocolVersion)
		(steps[index], files[index]) = (decoded.steps, bytes)
		setProperties(index, used: true, name: Array(name.utf8), description: Array(description.utf8), unsupported: decoded.unsupported)
		onChange()
	}

	/// An uploaded macro's bytes as they came, or a recorded macro's steps as a file. Empty for macros that came with the
	/// model's recording.
	func file(_ index: UInt16) -> [UInt8] {
		files[index] ?? steps[index].map { MacroFormat.encode($0, protocolVersion: state.protocolVersion).bytes } ?? []
	}

	// MARK: Recording

	/// MRcS: recording, -, macro (UInt16).
	private func recordingStatus(_ index: UInt16, recording: Bool) {
		send("MRcS", state.update("MRcS", index: [], length: 4) { $0[0] = recording ? 1 : 0; $0.write(UInt64(index), at: Slot(2, 2)) })
	}

	private func finishRecording() {
		guard let recorder else { return }
		self.recorder = nil
		steps[recorder.index] = recorder.steps
		files[recorder.index] = nil
		setProperties(recorder.index, used: true, name: recorder.name, description: recorder.description)
		recordingStatus(recorder.index, recording: false)
	}

	// MARK: Playback

	private var loops: Bool { state["MRPr"].map { $0.count > 1 && $0[1] != 0 } ?? false }

	/// MRPr: running (bit 0) and waiting (bit 1), loop, macro (UInt16, 0xffff when none runs). Sent only when it changes.
	private func playerStatus() {
		let flags: UInt8 = player.map { $0.waiting ? 3 : 1 } ?? 0
		let index = player?.index ?? 0xffff
		let current = state["MRPr"]
		guard current.map({ $0.count < 4 || $0[0] != flags || $0.integer(at: Slot(2, 2)) != index }) ?? true else { return }
		send("MRPr", state.update("MRPr", index: [], length: 4) { $0[0] = flags; $0.write(UInt64(index), at: Slot(2, 2)) })
	}

	private func run(_ index: UInt16, from context: ConnectionState) {
		guard recorder == nil, index < count, properties(index).used else { return }
		resume?.cancel()
		runs += 1
		player = (index, 0, false, context)
		playerStatus()
		later(frames: 1)
	}

	private func stop() {
		resume?.cancel()
		player = nil
		playerStatus()
	}

	private func later(frames: Int) {
		resume = MultiThreadedEventLoopGroup.currentEventLoop!.scheduleTask(in: frame * Int64(frames)) { [self] in advance() }
	}

	/// Runs steps until a pause or user wait, then finishes, or starts again a frame later if the player loops.
	private func advance() {
		guard let player else { return }
		let macro = steps[player.index] ?? []
		let run = runs
		while let next = self.player?.next, next < macro.count {
			self.player!.next += 1
			switch macro[next] {
			case let .command(title, data):
				replaying = true
				controllers.receive(title: title, data: data, from: player.context)
				replaying = false
				if runs != run { return }
			case let .pause(frames):
				return later(frames: frames)
			case .userWait:
				self.player!.waiting = true
				return playerStatus()
			}
		}
		guard self.player != nil else { return }
		if loops {
			self.player!.next = 0
			later(frames: 1)
		} else {
			stop()
		}
	}
}
