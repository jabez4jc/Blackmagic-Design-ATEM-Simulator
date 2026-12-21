import Atem
import NIOCore
import NIOPosix

/// Cut, Auto and T-bar transitions, fade to black, and downstream keyer Auto, run frame by frame at the model's frame rate
/// the way a switcher does. Byte layouts follow Sofie atem-connection (`src/commands/MixEffects`, `src/commands/DownstreamKey`).
/// Only touched from the switcher's event loop.
final class Transitions {
	private let controllers: SwitcherConnections
	private let state: SwitcherState
	private let frame: TimeAmount
	private let onChange: () -> Void
	/// Transitions in progress, by what they move: "me0", "ftb0", "dsk1" …
	private var running = [String: RepeatedTask]()

	init(_ controllers: SwitcherConnections, state: SwitcherState, frameRate: Double, onChange: @escaping () -> Void) {
		(self.controllers, self.state, self.onChange) = (controllers, state, onChange)
		frame = .nanoseconds(Int64(1_000_000_000 / frameRate))

		controllers.when(title: "DCut") { [self] data, _ in
			guard let me = data.first else { return }
			stop("me\(me)")
			complete(me)
		}
		controllers.when(title: "DAut") { [self] data, _ in
			guard let me = data.first else { return }
			auto(me)
		}
		controllers.when(title: "CTPs") { [self] data, _ in
			let data = Array(data)
			guard data.count >= 4, running["me\(data[0])"] == nil else { return }
			handle(data[0], position: UInt16(data[2]) << 8 | UInt16(data[3]))
		}
		controllers.when(title: "FtbA") { [self] data, _ in
			guard let me = data.first else { return }
			fadeToBlack(me)
		}
		// FCut: mix effect, fully black. Cuts straight to (or out of) black. Not in atem-connection; read from
		// BMDSwitcherAPI's CBMDSwitcherMixEffectBlock::SetFadeToBlackFullyBlack.
		controllers.when(title: "FCut") { [self] data, _ in
			let data = Array(data)
			guard data.count >= 2, running["ftb\(data[0])"] == nil else { return }
			let index = UInt64(data[0]), frames = max(1, state["FtbP", index].map { Int($0[1]) } ?? 25)
			send("FtbS", state.update("FtbS", index: [index], length: 4) {
				$0[1] = data[1] != 0 ? 1 : 0
				$0[2] = 0
				$0[3] = UInt8(clamping: frames)
			})
		}
		controllers.when(title: "FtbC") { [self] data, _ in // mask, mix effect, rate
			let data = Array(data)
			guard data.count >= 3 else { return }
			send("FtbP", state.update("FtbP", index: [UInt64(data[1])], length: 4) { $0[1] = data[2] })
		}
		controllers.when(title: "DDsA") { [self] data, _ in
			let data = Array(data)
			// From protocol 2.29: flag, keyer, towards on air (used when flag bit 0 is set). Before: keyer.
			if state.protocolVersion >= 0x0002_001D {
				guard data.count >= 3 else { return }
				downstreamAuto(data[1], towardsOnAir: data[0] & 1 != 0 ? data[2] != 0 : nil)
			} else if let keyer = data.first {
				downstreamAuto(keyer, towardsOnAir: nil)
			}
		}
		// Downstream key fill and cut sources: keyer, -, source (UInt16) → DskB: keyer, -, fill (UInt16), cut (UInt16).
		for (title, offset) in [("CDsF", 2), ("CDsC", 4)] {
			controllers.when(title: title) { [self] data, _ in
				let data = Array(data)
				guard data.count >= 4 else { return }
				send("DskB", state.update("DskB", index: [UInt64(data[0])], length: 8) { $0.write(data.integer(at: Slot(2, 2)), at: Slot(offset, 2)) })
			}
		}
	}

	private func send(_ title: String, _ data: [UInt8]) {
		controllers.send(title: title, data: data)
		onChange()
	}

	private func stop(_ name: String) {
		running.removeValue(forKey: name)?.cancel()
	}

	/// Calls `step` once a frame with the frame number (1 …), and stops after frame `frames`.
	private func run(_ name: String, frames: Int, _ step: @escaping (Int) -> Void) {
		stop(name)
		var count = 0
		running[name] = MultiThreadedEventLoopGroup.currentEventLoop!.scheduleRepeatedTask(initialDelay: frame, delay: frame) { [self] task in
			count += 1
			if count >= frames { task.cancel(); running[name] = nil }
			step(count)
		}
	}

	// MARK: Mix effect transitions

	/// Frames the next transition takes: the rate of its style (mix, dip, wipe, DVE), or a stinger's clip duration.
	private func rate(_ me: UInt8) -> Int {
		let style = state["TrSS", UInt64(me)].map { $0[3] } ?? 0
		let index = UInt64(me)
		let frames: Int? = switch style {
		case 0: state["TMxP", index].map { Int($0[1]) }
		case 1: state["TDpP", index].map { Int($0[1]) }
		case 2: state["TWpP", index].map { Int($0[1]) }
		case 3: state["TDvP", index].map { Int($0[1]) }
		case 4: state["TStP", index].flatMap { $0.count >= 14 ? Int($0.integer(at: Slot(12, 2))) : nil }
		default: nil
		}
		return frames ?? 25
	}

	/// Out of a transition, a switcher's remaining frames are the next transition's rate (ATEM Software Control shows
	/// them as the transition rate), so they follow changes to the style and its rate.
	func settle() {
		for positions in state.all("TrPs") where positions.count >= 3 && positions[1] == 0 && running["me\(positions[0])"] == nil {
			let me = positions[0]
			if Int(positions[2]) != min(rate(me), 0xff) { position(me, inTransition: false, remaining: rate(me), position: 0) }
		}
	}

	/// TrPs: mix effect, in transition, remaining frames, -, handle position (UInt16, 0 … 10000).
	private func position(_ me: UInt8, inTransition: Bool, remaining: Int, position: Int) {
		send("TrPs", state.update("TrPs", index: [UInt64(me)], length: 8) {
			$0[1] = inTransition ? 1 : 0
			$0[2] = UInt8(clamping: remaining)
			$0.write(UInt64(position), at: Slot(4, 2))
		})
	}

	private func auto(_ me: UInt8) {
		guard running["me\(me)"] == nil else { return }
		stinger(me, play: true)
		let frames = rate(me)
		guard frames > 0 else { return complete(me) }
		run("me\(me)", frames: frames) { [self] count in
			if count < frames {
				position(me, inTransition: true, remaining: frames - count, position: 10000 * count / frames)
			} else {
				complete(me)
			}
		}
	}

	/// The T-bar: the transition follows the handle and completes when it reaches the end.
	private func handle(_ me: UInt8, position handle: UInt16) {
		let frames = rate(me)
		if handle > 0, state["TrPs", UInt64(me)].map({ $0.count > 1 && $0[1] == 0 }) ?? true { stinger(me, play: true) }
		if handle >= 10000 {
			complete(me)
		} else {
			position(me, inTransition: handle > 0, remaining: frames - frames * Int(handle) / 10000, position: Int(handle))
		}
	}

	/// Ends a transition: swaps program and preview and toggles the keyers in the next-transition selection (unless
	/// it is a preview transition), and makes the next transition's style and selection current.
	private func complete(_ me: UInt8) {
		let index = UInt64(me)
		let previewOnly = state["TrPr", index].map { $0.count > 1 && $0[1] != 0 } ?? false
		let selection = state["TrSS", index].map { $0.count > 4 ? $0[4] : 1 } ?? 1
		if !previewOnly {
			if selection & 1 != 0, let program = state["PrgI", index], let preview = state["PrvI", index], program.count >= 4, preview.count >= 4 {
				let (onProgram, onPreview) = (program.integer(at: Slot(2, 2)), preview.integer(at: Slot(2, 2)))
				send("PrgI", state.update("PrgI", index: [index], length: 4) { $0.write(onPreview, at: Slot(2, 2)) })
				send("PrvI", state.update("PrvI", index: [index], length: 8) { $0.write(onProgram, at: Slot(2, 2)) })
			}
			for keyer in 0 ..< 4 where selection & (2 << keyer) != 0 {
				guard state["KeOn", index, UInt64(keyer)] != nil else { continue }
				send("KeOn", state.update("KeOn", index: [index, UInt64(keyer)], length: 4) { $0[2] = $0[2] == 0 ? 1 : 0 })
			}
			// Downstream keyers tied to the program transition change with it.
			if me == 0 {
				for properties in state.all("DskP") where properties.count > 1 && properties[1] != 0 {
					let keyer = properties[0]
					setDownstream(keyer, onAir: !(state["DskS", UInt64(keyer)].map { $0[1] != 0 } ?? false), inTransition: false, towardsOnAir: false, remaining: downstreamRate(keyer))
				}
			}
		}
		stinger(me, play: false)
		// Flip-flop: a wipe (TWpP: reverse at 16, flip-flop at 17) or DVE (TDvP: reverse at 15, flip-flop at 16) runs the
		// other way next time.
		let style = state["TrSS", index].map { $0.count > 1 ? $0[1] : 0 } ?? 0
		for (title, reverse) in [("TWpP", 16), ("TDvP", 15)] where (title == "TWpP" ? 2 : 3) == style {
			guard let settings = state[title, index], settings.count > reverse + 1, settings[reverse + 1] != 0 else { continue }
			send(title, state.update(title, index: [index], length: settings.count) { $0[reverse] = $0[reverse] == 0 ? 1 : 0 })
		}
		if let styles = state["TrSS", index], styles.count >= 5 {
			send("TrSS", state.update("TrSS", index: [index], length: 8) { $0[1] = styles[3]; $0[2] = styles[4] })
		}
		position(me, inTransition: false, remaining: rate(me), position: 0)
	}

	/// A stinger plays its media player's clip from its preroll frame, which trims the clip's start (TStP: mix effect,
	/// media player, 1 being the first, …, preroll frames at 10), and cues it back to the start when it ends. RCPS: player,
	/// playing, loop, at beginning, clip frame (UInt16).
	private func stinger(_ me: UInt8, play: Bool) {
		let index = UInt64(me)
		guard let styles = state["TrSS", index], styles.count >= 4, styles[play ? 3 : 1] == 4,
			  let settings = state["TStP", index], settings.count >= 2, settings[1] >= 1 else { return }
		let player = UInt64(settings[1] - 1)
		guard state["MPCE", player].map({ $0.count >= 2 && $0[1] == 2 }) ?? false, let status = state["RCPS", player], status.count >= 6 else { return }
		// A preroll past the clip's end starts on its last frame (MPCS: clip, used, name, frame count at 66).
		let clip = state["MPCE", player].flatMap { $0.count >= 4 ? UInt64($0[3]) : nil }.flatMap { state["MPCS", $0] }
		let last = clip.flatMap { $0.count >= 68 && $0[1] != 0 ? Int($0.integer(at: Slot(66, 2))) - 1 : nil } ?? .max
		let start = play && settings.count >= 12 ? min(Int(settings.integer(at: Slot(10, 2))), max(0, last)) : 0
		send("RCPS", state.update("RCPS", index: [player], length: status.count) {
			$0[1] = play ? 1 : 0
			$0[2] = 0
			$0[3] = start == 0 ? 1 : 0
			$0.write(UInt64(start), at: Slot(4, 2))
		})
	}

	// MARK: Fade to black

	/// FtbS: mix effect, fully black, in transition, remaining frames.
	private func fadeToBlack(_ me: UInt8) {
		guard running["ftb\(me)"] == nil else { return }
		let index = UInt64(me)
		let frames = max(1, state["FtbP", index].map { Int($0[1]) } ?? 25)
		let black = state["FtbS", index].map { $0[1] != 0 } ?? false
		run("ftb\(me)", frames: frames) { [self] count in
			send("FtbS", state.update("FtbS", index: [index], length: 4) {
				let done = count >= frames
				$0[1] = done ? (black ? 0 : 1) : (black ? 1 : 0)
				$0[2] = done ? 0 : 1
				$0[3] = UInt8(clamping: done ? frames : frames - count)
			})
		}
	}

	// MARK: Downstream keyers

	private func downstreamRate(_ keyer: UInt8) -> Int {
		state["DskP", UInt64(keyer)].map { $0.count > 2 ? Int($0[2]) : 25 } ?? 25
	}

	/// DskS: keyer, on air, in transition, auto, then (from protocol 2.29) towards on air, remaining frames.
	private func setDownstream(_ keyer: UInt8, onAir: Bool, inTransition: Bool, towardsOnAir: Bool, remaining: Int) {
		let newLayout = state.protocolVersion >= 0x0002_001D
		send("DskS", state.update("DskS", index: [UInt64(keyer)], length: 8) {
			$0[1] = onAir ? 1 : 0
			$0[2] = inTransition ? 1 : 0
			$0[3] = inTransition ? 1 : 0
			if newLayout { $0[4] = towardsOnAir ? 1 : 0 }
			$0[newLayout ? 5 : 4] = UInt8(clamping: remaining)
		})
	}

	private func downstreamAuto(_ keyer: UInt8, towardsOnAir requested: Bool?) {
		guard running["dsk\(keyer)"] == nil else { return }
		let onAir = state["DskS", UInt64(keyer)].map { $0[1] != 0 } ?? false
		let towards = requested ?? !onAir
		guard towards != onAir else { return }
		let frames = max(1, downstreamRate(keyer))
		run("dsk\(keyer)", frames: frames) { [self] count in
			let done = count >= frames
			// The key is on air for the whole transition, both ways.
			setDownstream(keyer, onAir: done ? towards : true, inTransition: !done, towardsOnAir: towards, remaining: done ? frames : frames - count)
		}
	}
}
