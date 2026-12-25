import Atem
import Foundation
import NIOCore
import NIOPosix

/// The switcher's clocks: its timecode, free running or following the time of day (`TCCc`), and the display clock it can
/// show on its outputs (`DCPV`), counting down, counting up or showing the time of day. Times are hours, minutes, seconds
/// and frames at the video standard's rate, rounded to whole frames a second (drop frame isn't simulated). Layouts follow
/// Sofie atem-connection. Only touched from the switcher's event loop.
final class Clocks {
	private let controllers: SwitcherConnections
	private let state: SwitcherState
	private var fps: Int { max(1, Int(state.frameRate.rounded())) }
	private let onChange: () -> Void
	/// Free-running timecode: its value in seconds at `since`.
	private var timecode = (seconds: 0.0, since: Date())
	/// The display clock's value in seconds, at `since` while it runs (nil while stopped).
	private var display = (seconds: 0.0, since: Date?.none)

	/// DCPC: mask (UInt16), -, enabled, -, size, -, opacity, x, y (Int16), auto hide, start from (hours, minutes, seconds,
	/// frames), -, start from in frames (UInt32), clock mode → DCPV: -, enabled, -, size, -, opacity, x, y, auto hide,
	/// start from, clock mode, clock state. The start from in frames (mask 128) is converted to hours … frames.
	private static let properties = SettingCommand("DCPC", state: "DCPV", protocols: 0 ..< 0xffff_ffff, mask: Slot(0, 2), index: [],
		fields: [Field(bit: 1, set: Slot(3, 1), state: Slot(1, 1)), Field(bit: 2, set: Slot(5, 1), state: Slot(3, 1)),
		         Field(bit: 4, set: Slot(7, 1), state: Slot(5, 1)), Field(bit: 8, set: Slot(8, 2), state: Slot(6, 2)),
		         Field(bit: 16, set: Slot(10, 2), state: Slot(8, 2)), Field(bit: 32, set: Slot(12, 1), state: Slot(10, 1)),
		         Field(bit: 64, set: Slot(13, 4), state: Slot(11, 4)), Field(bit: 256, set: Slot(24, 1), state: Slot(15, 1))])

	init(_ controllers: SwitcherConnections, state: SwitcherState, onChange: @escaping () -> Void) {
		(self.controllers, self.state, self.onChange) = (controllers, state, onChange)
		display.seconds = startFrom

		// TiRq: a controller asks for the timecode. Time: hours, minutes, seconds, frames, -, drop frame, -, -; a controller
		// sends it to set the free-running timecode.
		controllers.when(title: "TiRq") { [self] _, context in
			context.send(title: "Time", data: time(currentTimecode) + [0, 0, 0, 0])
		}
		controllers.when(title: "Time") { [self] data, _ in
			let data = Array(data)
			guard data.count >= 4 else { return }
			timecode = (seconds(data[0 ..< 4]), Date())
		}
		// CTCC: mode (0 free run, 1 time of day) → TCCc.
		controllers.when(title: "CTCC") { [self] data, _ in
			guard let mode = data.first, state["TCCc"] != nil else { return }
			send("TCCc", state.update("TCCc", index: [], length: 4) { $0[0] = mode })
		}

		guard state["DCPV"] != nil else { return }
		controllers.when(title: "DCPC") { [self] data, _ in
			let data = Array(data)
			guard var message = state.apply(Self.properties, data) else { return }
			let mask = data.integer(at: Slot(0, 2))
			if mask & 128 != 0, data.count >= 24 {
				message = state.update("DCPV", index: [], length: 20) { $0.replaceSubrange(11 ..< 15, with: self.time(Double(data.integer(at: Slot(20, 4))) / Double(self.fps))) }
			}
			if mask & (64 | 128 | 256) != 0, display.since == nil { display.seconds = startFrom }
			send("DCPV", message)
			sendDisplayTime()
		}
		// DCSC: -, state (0 stopped, 1 running, 2 reset: stopped at the start, or at zero when counting up).
		controllers.when(title: "DCSC") { [self] data, _ in
			let data = Array(data)
			guard data.count >= 2 else { return }
			switch data[1] {
			case 1 where display.since == nil: display.since = Date()
			case 0: display = (currentDisplay, nil)
			case 2: display = (mode == 1 ? 0 : startFrom, nil)
			default: break
			}
			send("DCPV", state.update("DCPV", index: [], length: 20) { $0[16] = data[1] })
			sendDisplayTime()
		}
		// DSTR: a controller asks for the display clock's time.
		controllers.when(title: "DSTR") { [self] _, context in
			context.send(title: "DSTV", data: displayTime)
		}
	}

	private func send(_ title: String, _ data: [UInt8]) {
		controllers.send(title: title, data: data)
		onChange()
	}

	// MARK: Times

	private func seconds(_ time: ArraySlice<UInt8>) -> Double {
		let t = Array(time)
		return Double((Int(t[0]) * 60 + Int(t[1])) * 60 + Int(t[2])) + Double(t[3]) / Double(fps)
	}

	/// Hours (wrapping at 24), minutes, seconds, frames.
	private func time(_ time: Double) -> [UInt8] {
		let frames = Int(time * Double(fps) + 0.001), seconds = frames / fps
		return [UInt8(seconds / 3600 % 24), UInt8(seconds / 60 % 60), UInt8(seconds % 60), UInt8(frames % fps)]
	}

	private var timeOfDay: Double {
		let now = Date(), parts = Calendar.current.dateComponents([.hour, .minute, .second, .nanosecond], from: now)
		return Double((parts.hour! * 60 + parts.minute!) * 60 + parts.second!) + Double(parts.nanosecond!) / 1_000_000_000
	}

	private var currentTimecode: Double {
		state["TCCc"]?.first == 1 ? timeOfDay : timecode.seconds + Date().timeIntervalSince(timecode.since)
	}

	// MARK: Display clock

	/// 0 counting down, 1 counting up, 2 time of day.
	private var mode: UInt8 { state["DCPV"].map { $0.count > 15 ? $0[15] : 0 } ?? 0 }
	private var startFrom: Double { state["DCPV"].flatMap { $0.count >= 15 ? seconds($0[11 ..< 15]) : nil } ?? 0 }

	private var currentDisplay: Double {
		let elapsed = display.since.map { Date().timeIntervalSince($0) } ?? 0
		switch mode {
		case 0: return max(0, display.seconds - elapsed)
		case 1: return display.seconds + elapsed
		default: return timeOfDay
		}
	}

	/// DSTV: -, hours, minutes, seconds, frames, -, -, -.
	private var displayTime: [UInt8] { [0] + time(currentDisplay) + [0, 0, 0] }

	private func sendDisplayTime() {
		send("DSTV", state.update("DSTV", index: [], length: 8) { $0 = displayTime })
	}
}

/// Calls `step` once a frame until cancelled, each frame counted from the start. NIO's repeated tasks wait a frame after
/// each call has finished instead, which made a 20-frame mix at 50 frames a second take 24.
final class FrameTimer {
	private let loop: EventLoop
	private let frame: () -> TimeAmount
	private let step: (FrameTimer) -> Void
	private var next: Scheduled<Void>?
	private var isCancelled = false

	init(on loop: EventLoop = MultiThreadedEventLoopGroup.currentEventLoop!, every frame: @autoclosure @escaping () -> TimeAmount, _ step: @escaping (FrameTimer) -> Void) {
		(self.loop, self.frame, self.step) = (loop, frame, step)
		schedule(.now() + frame())
	}

	func cancel() {
		isCancelled = true
		next?.cancel()
	}

	/// Frames that are late are caught up, 10 at most, always leaving the event loop a millisecond for its connections.
	private func schedule(_ due: NIODeadline) {
		next = loop.scheduleTask(deadline: max(due, .now() + .milliseconds(1))) { [self] in
			step(self)
			if !isCancelled { schedule(max(due + frame(), .now() - frame() * 10)) }
		}
	}
}
