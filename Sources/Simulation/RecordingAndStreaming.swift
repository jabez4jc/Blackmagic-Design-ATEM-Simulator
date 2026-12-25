import Atem
import Foundation
import NIOCore
import NIOPosix

/// Recording to disk and streaming, on models whose recording has their state messages. Starting and stopping go through
/// the same states as on a switcher, and the durations count up once a second. No file is written and nothing is sent.
/// Byte layouts follow Sofie atem-connection (`src/commands/Recording`, `src/commands/Streaming`, `src/enums`).
/// Only touched from the switcher's event loop.
final class RecordingAndStreaming {
	// RTMS status: state bits | error bits. RTMD disk status bits. StRS status.
	static let recording: UInt16 = 1, recordingStopping: UInt16 = 1 << 7, noError: UInt16 = 1 << 1
	static let diskIdle: UInt16 = 1, diskActive: UInt16 = 1 << 2, diskRecording: UInt16 = 1 << 3
	static let streamIdle: UInt16 = 1, streamConnecting: UInt16 = 1 << 1, streaming: UInt16 = 1 << 2, streamStopping: UInt16 = 1 << 5
	/// Recording time on the disk added for models recorded without one, in seconds.
	static let simulatedDiskSeconds: UInt64 = 10 * 60 * 60

	private let controllers: SwitcherConnections
	private let state: SwitcherState
	private let onChange: () -> Void
	/// When the recording and the stream started, and once stopped how many seconds they took.
	private var recorded = (since: Date?.none, seconds: 0.0), streamed = (since: Date?.none, seconds: 0.0)
	private var clock: RepeatedTask?
	private var streamChange: Scheduled<Void>?

	init(_ controllers: SwitcherConnections, state: SwitcherState, onChange: @escaping () -> Void) {
		(self.controllers, self.state, self.onChange) = (controllers, state, onChange)
		if state["RTMS"] != nil { simulateRecording() }
		if state["StRS"] != nil { simulateStreaming() }
		// Set with the same message they're reported in: ISOi record all inputs, STAB low and high audio bitrates.
		for (title, size) in [("ISOi", 1), ("STAB", 8)] where state[title] != nil {
			controllers.when(title: title) { [self] data, _ in
				guard data.count >= size else { return }
				send(title, state.update(title, index: [], length: 8) { $0.replaceSubrange(0 ..< size, with: data.prefix(size)) })
			}
		}
	}

	private func send(_ title: String, _ data: [UInt8]) {
		controllers.send(title: title, data: data)
		onChange()
	}

	private func status(_ title: String) -> UInt16 { UInt16(state[title]?.integer(at: Slot(0, 2)) ?? 0) }

	private func setStatus(_ title: String, _ status: UInt16) {
		send(title, state.update(title, index: [], length: 4) { $0.write(UInt64(status), at: Slot(0, 2)) })
	}

	/// RTMR (recording) and SRST (streaming): hours, minutes, seconds, frames, drop frame. RMRD and SRSD: the same in
	/// frames (UInt64), on models that have them. Not in atem-connection; read by BMDSwitcherAPI's GetDuration.
	private func sendDuration(_ timecode: String, _ duration: String, _ time: (since: Date?, seconds: Double)) {
		let frames = Int((time.since.map { Date().timeIntervalSince($0) } ?? time.seconds) * state.frameRate)
		let fps = max(1, Int(state.frameRate.rounded())), seconds = frames / fps
		send(timecode, state.update(timecode, index: [], length: 8) {
			$0.replaceSubrange(0 ..< 4, with: [UInt8(clamping: seconds / 3600), UInt8(seconds / 60 % 60), UInt8(seconds % 60), UInt8(frames % fps)])
		})
		if state[duration] != nil { send(duration, state.update(duration, index: [], length: 8) { $0.write(UInt64(frames), at: Slot(0, 8)) }) }
	}
	private func sendRecordingDuration() { sendDuration("RTMR", "RMRD", recorded) }
	private func sendStreamingDuration() { sendDuration("SRST", "SRSD", streamed) }

	/// Ticks once a second while recording or streaming.
	private func startClock() {
		guard clock == nil else { return }
		clock = MultiThreadedEventLoopGroup.currentEventLoop!.scheduleRepeatedTask(initialDelay: .seconds(1), delay: .seconds(1)) { [self] task in
			let recording = status("RTMS") & Self.recording != 0, streaming = status("StRS") & Self.streaming != 0
			if recording { tickRecording() }
			if streaming { sendStreamingDuration() }
			if !recording && !streaming { task.cancel(); clock = nil }
		}
	}

	// MARK: Recording

	/// RMSu: filename (128), working set 1 disk (UInt32), working set 2 disk (UInt32), record in all cameras.
	/// Working set 1 is the disk being recorded to; 0xffffffff is no disk.
	private var activeDisk: UInt64? {
		guard let settings = state["RMSu"], settings.count >= 136 else { return nil }
		let disk = settings.integer(at: Slot(128, 4))
		return disk != 0xffff_ffff && state["RTMD", disk] != nil ? disk : nil
	}

	/// RTMD: disk (UInt32), recording time available (UInt32, seconds), status (UInt16), volume name (64).
	private func setDisk(_ disk: UInt64, status: UInt16? = nil, secondsAvailable: UInt64? = nil) {
		send("RTMD", state.update("RTMD", index: [disk], length: 76) {
			if let status { $0.write(UInt64(status), at: Slot(8, 2)) }
			if let secondsAvailable { $0.write(secondsAvailable, at: Slot(4, 4)) }
		})
	}

	private func simulateRecording() {
		// ATEM Software Control disables REC while the filename has characters a file name can't (the Mini Extreme ISO
		// recording's is "File 00:06:11"), so those become "-".
		if let settings = state["RMSu"], settings.count >= 128 {
			let forbidden = Set("/\\:*?\"<>|".utf8)
			state.update("RMSu", index: [], length: settings.count) {
				for i in 0 ..< 128 where forbidden.contains($0[i]) { $0[i] = UInt8(ascii: "-") }
			}
		}
		// A disk to record to, for models recorded without one.
		if state.all("RTMD").isEmpty, state["RMSu"].map({ $0.count >= 136 }) == true {
			state.update("RTMD", index: [0], length: 76) {
				$0.write(Self.simulatedDiskSeconds, at: Slot(4, 4))
				$0.write(UInt64(Self.diskActive), at: Slot(8, 2))
				$0.replaceSubrange(10 ..< 19, with: "Simulator".utf8)
			}
			state.update("RMSu", index: [], length: 140) { $0.write(0, at: Slot(128, 4)) }
			state.update("RTMS", index: [], length: 8) {
				// Bytes 2-3 are 0x0800 in recordings made without a disk; ATEM Software Control shows no drive in its status bar.
				$0.write(UInt64(Self.noError) << 16, at: Slot(0, 4))
				$0.write(Self.simulatedDiskSeconds, at: Slot(4, 4))
			}
		}
		// RcTM: record (1) or stop (0).
		controllers.when(title: "RcTM") { [self] data, _ in
			guard let record = data.first else { return }
			if record != 0 { startRecording() } else { stopRecording() }
		}
		// RMDR asks for the recording duration.
		controllers.when(title: "RMDR") { [self] _, _ in sendRecordingDuration() }
		// RMSp: swap to the other working set's disk.
		controllers.when(title: "RMSp") { [self] _, _ in
			guard let settings = state["RMSu"], settings.count >= 136 else { return }
			let (first, second) = (settings.integer(at: Slot(128, 4)), settings.integer(at: Slot(132, 4)))
			guard second != 0xffff_ffff, state["RTMD", second] != nil else { return }
			let recording = status("RTMS") & Self.recording != 0
			send("RMSu", state.update("RMSu", index: [], length: 140) { $0.write(second, at: Slot(128, 4)); $0.write(first, at: Slot(132, 4)) })
			if state["RTMD", first] != nil { setDisk(first, status: Self.diskIdle) }
			setDisk(second, status: recording ? Self.diskActive | Self.diskRecording : Self.diskActive)
		}
	}

	private func startRecording() {
		guard status("RTMS") & (Self.recording | Self.recordingStopping) == 0, let disk = activeDisk else { return }
		recorded = (Date(), 0)
		setStatus("RTMS", Self.recording | Self.noError)
		setDisk(disk, status: Self.diskActive | Self.diskRecording)
		sendRecordingDuration()
		startClock()
	}

	private func tickRecording() {
		sendRecordingDuration()
		guard let disk = activeDisk, let available = state["RTMD", disk]?.integer(at: Slot(4, 4)), available > 0 else { return }
		setDisk(disk, secondsAvailable: available - 1)
		send("RTMS", state.update("RTMS", index: [], length: 8) { $0.write(available - 1, at: Slot(4, 4)) })
	}

	private func stopRecording() {
		guard status("RTMS") & Self.recording != 0 else { return }
		recorded = (nil, recorded.since.map { Date().timeIntervalSince($0) } ?? 0)
		setStatus("RTMS", Self.recordingStopping | Self.noError)
		MultiThreadedEventLoopGroup.currentEventLoop!.scheduleTask(in: .milliseconds(500)) { [self] in
			setStatus("RTMS", Self.noError)
			if let disk = activeDisk { setDisk(disk, status: Self.diskActive) }
		}
	}

	// MARK: Streaming

	private func simulateStreaming() {
		// StrR: stream (1) or stop (0). Connecting and stopping each take a second.
		controllers.when(title: "StrR") { [self] data, _ in
			guard let stream = data.first else { return }
			let current = status("StRS")
			if stream != 0, current & Self.streamIdle != 0 {
				setStatus("StRS", Self.streamConnecting)
				later { [self] in
					streamed = (Date(), 0)
					setStatus("StRS", Self.streaming)
					sendStreamingDuration()
					// SRSS: encoding bitrate (UInt32), cache used (UInt16). SRSU's high video bitrate is at 1092.
					let bitrate = state["SRSU"].flatMap { $0.count >= 1096 ? $0.integer(at: Slot(1092, 4)) : nil } ?? 0
					send("SRSS", state.update("SRSS", index: [], length: 8) { $0.write(bitrate, at: Slot(0, 4)); $0.write(0, at: Slot(4, 2)) })
					startClock()
				}
			} else if stream == 0, current & Self.streamConnecting != 0 {
				streamChange?.cancel()
				setStatus("StRS", Self.streamIdle)
			} else if stream == 0, current & Self.streaming != 0, current & Self.streamStopping == 0 {
				streamed = (nil, streamed.since.map { Date().timeIntervalSince($0) } ?? 0)
				setStatus("StRS", Self.streamStopping | Self.streaming)
				later { [self] in
					setStatus("StRS", Self.streamIdle)
					send("SRSS", state.update("SRSS", index: [], length: 8) { $0.write(0, at: Slot(0, 4)) })
				}
			}
		}
		// SRDR asks for the streaming duration.
		controllers.when(title: "SRDR") { [self] _, _ in sendStreamingDuration() }
	}

	private func later(_ work: @escaping () -> Void) {
		streamChange = MultiThreadedEventLoopGroup.currentEventLoop!.scheduleTask(in: .seconds(1), work)
	}
}
