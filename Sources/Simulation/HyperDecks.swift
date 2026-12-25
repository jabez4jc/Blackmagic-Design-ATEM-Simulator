import Atem
import NIOCore
import NIOPosix

/// HyperDeck control: choosing a deck's disk and clip, playing (at shuttle speeds), stopping, recording, jogging and cueing
/// the decks the recording has connected, and auto roll when a deck's input is cut to program. Not in atem-connection;
/// layouts read from BMDSwitcherAPI's CBMDSwitcherHyperDeck and its atoms, and checked against the recordings.
///
/// - RXSS (current source): deck (UInt16), -, disk (Int32), clip (Int32), …, frame rate (UInt32, ×1000) at 20.
/// - RXCP (play status): deck, state (0 playing at the shuttle speed, 1 stopped, 4 recording), single clip, loop, -,
///   speed (Int16, percent), clip time, timeline time (5 bytes each: -, hours, minutes, seconds, frames).
/// - RXCS (clip): deck, clip (UInt16), name (64), …, duration at 73 (5 bytes). RXCC: deck, clip count.
/// Only touched from the switcher's event loop.
final class HyperDecks {
	private let controllers: SwitcherConnections
	private let state: SwitcherState
	private let onChange: () -> Void
	private var playing = [UInt64: FrameTimer]()
	/// Hundredths of a frame not yet played, for speeds that aren't whole frames.
	private var remainder = [UInt64: Int]()
	/// The sources on program after the last change.
	private var program: Set<UInt16>?

	init(_ controllers: SwitcherConnections, state: SwitcherState, onChange: @escaping () -> Void) {
		(self.controllers, self.state, self.onChange) = (controllers, state, onChange)

		// CXSS: mask, -, deck (UInt16), disk (Int16), clip (Int16). A new clip is cued to its start.
		controllers.when(title: "CXSS") { [self] data, _ in
			let data = Array(data)
			guard data.count >= 8, let deck = deck(data) else { return }
			if data[0] & 1 != 0 { setSource(deck) { $0.write(UInt64(bitPattern: Int64(Int16(bitPattern: UInt16(data.integer(at: Slot(4, 2)))))), at: Slot(4, 4)) } }
			if data[0] & 2 != 0 {
				setSource(deck) { $0.write(UInt64(bitPattern: Int64(Int16(bitPattern: UInt16(data.integer(at: Slot(6, 2)))))), at: Slot(8, 4)) }
				cue(deck, to: 0)
			}
		}
		// CXCP: mask, -, deck, state, single clip, loop, -, speed (Int16), clip time (mask 16), jog (mask 32: sign, then
		// hours, minutes, seconds, frames to move by).
		controllers.when(title: "CXCP") { [self] data, _ in
			let data = Array(data)
			guard data.count >= 20, let deck = deck(data) else { return }
			let mask = data[0]
			send(status(deck) { status in
				for (bit, from, to, size) in [(1, 4, 2, 1), (2, 5, 3, 1), (4, 6, 4, 1), (8, 8, 6, 2)] where mask & UInt8(bit) != 0 {
					status.replaceSubrange(to ..< to + size, with: data[from ..< from + size])
				}
			})
			if mask & 16 != 0 { cue(deck, to: frames(data, at: 10, deck)) }
			if mask & 32 != 0 { cue(deck, to: position(deck) + (data[15] != 0 ? -1 : 1) * frames(data, at: 15, deck)) }
			run(deck)
		}
		for deck in state.all("RXCP").map({ $0.integer(at: Slot(0, 2)) }) { run(deck) }
	}

	/// Auto roll: a deck whose input has just been tallied on program plays, if it's set to, after its frame delay.
	func programChanged(_ onProgram: Set<UInt16>) {
		defer { program = onProgram }
		guard let program, let loop = MultiThreadedEventLoopGroup.currentEventLoop else { return }
		let taken = onProgram.subtracting(program)
		guard !taken.isEmpty else { return }
		// RXMS: deck, …, input (UInt16) at 8, auto roll, -, frame delay (UInt16).
		for setup in state.all("RXMS") where setup.count >= 14 && setup[10] != 0 && taken.contains(UInt16(setup.integer(at: Slot(8, 2)))) {
			let deck = setup.integer(at: Slot(0, 2))
			guard state["RXCP", deck] != nil else { continue }
			loop.scheduleTask(in: state.frame * Int64(setup.integer(at: Slot(12, 2)))) { [self] in
				send(status(deck) { $0[2] = 0; $0.write(100, at: Slot(6, 2)) })
				run(deck)
			}
		}
	}

	private func deck(_ data: [UInt8]) -> UInt64? {
		let deck = data.integer(at: Slot(2, 2))
		return state["RXCP", deck] != nil && state["RXSS", deck] != nil ? deck : nil
	}

	private func send(_ message: (String, [UInt8])) {
		controllers.send(title: message.0, data: message.1)
		onChange()
	}

	private func status(_ deck: UInt64, _ change: (inout [UInt8]) -> Void) -> (String, [UInt8]) {
		("RXCP", state.update("RXCP", index: [deck], length: 20, change))
	}

	private func setSource(_ deck: UInt64, _ change: (inout [UInt8]) -> Void) {
		send(("RXSS", state.update("RXSS", index: [deck], length: 32, change)))
	}

	private func fps(_ deck: UInt64) -> Int {
		let rate = Int(state["RXSS", deck].map { $0.integer(at: Slot(20, 4)) } ?? 25)
		return max(1, rate >= 1000 ? rate / 1000 : rate)
	}

	private func clip(_ deck: UInt64) -> Int {
		Int(Int32(truncatingIfNeeded: state["RXSS", deck]?.integer(at: Slot(8, 4)) ?? 0))
	}

	/// A 5-byte time (-, hours, minutes, seconds, frames) in frames.
	private func frames(_ data: [UInt8], at offset: Int, _ deck: UInt64) -> Int {
		guard data.count >= offset + 5 else { return 0 }
		return ((Int(data[offset + 1]) * 60 + Int(data[offset + 2])) * 60 + Int(data[offset + 3])) * fps(deck) + Int(data[offset + 4])
	}

	private func time(_ frames: Int, _ deck: UInt64) -> [UInt8] {
		let fps = fps(deck), seconds = frames / fps
		return [0, UInt8(clamping: seconds / 3600), UInt8(seconds / 60 % 60), UInt8(seconds % 60), UInt8(frames % fps)]
	}

	private func duration(_ deck: UInt64, _ clip: Int) -> Int {
		guard clip >= 0, let message = state["RXCS", deck, UInt64(clip)] else { return 0 }
		return frames(message, at: 73, deck)
	}

	private func position(_ deck: UInt64) -> Int { state["RXCP", deck].map { frames($0, at: 8, deck) } ?? 0 }

	/// Puts the current clip at `frames` (kept within it). The timeline time is the same, as the recording has it:
	/// ATEM Software Control shows it as the time elapsed in the clip.
	private func cue(_ deck: UInt64, to frames: Int) {
		let at = max(0, min(frames, max(0, duration(deck, clip(deck)) - 1)))
		send(status(deck) {
			$0.replaceSubrange(8 ..< 13, with: time(at, deck))
			$0.replaceSubrange(13 ..< 18, with: time(at, deck))
		})
	}

	/// Plays a deck that's playing at a speed, frame by frame at its frame rate: at the end of a clip it loops (loop on),
	/// stops (single clip, or the last clip) or goes on to the next clip. Anything else stops the timer.
	private func run(_ deck: UInt64) {
		playing[deck]?.cancel()
		playing[deck] = nil
		guard let play = state["RXCP", deck], play.count >= 8, play[2] == 0, play.integer(at: Slot(6, 2)) != 0,
			  let loop = MultiThreadedEventLoopGroup.currentEventLoop else { return }
		let frame = TimeAmount.nanoseconds(1_000_000_000 / Int64(fps(deck)))
		playing[deck] = FrameTimer(on: loop, every: frame) { [self] _ in tick(deck) }
	}

	private func tick(_ deck: UInt64) {
		guard let play = state["RXCP", deck], play.count >= 18 else { return }
		let speed = Int(Int16(bitPattern: UInt16(play.integer(at: Slot(6, 2)))))
		let hundredths = (remainder[deck] ?? 0) + speed
		remainder[deck] = hundredths % 100
		let next = position(deck) + hundredths / 100, length = duration(deck, clip(deck))
		if next >= 0 && next < length { return cue(deck, to: next) }
		let count = Int(state["RXCC", deck].map { $0[2] } ?? 0), clip = clip(deck)
		if play[4] != 0 {
			cue(deck, to: next < 0 ? length - 1 : 0)
		} else if play[3] == 0, speed > 0 ? clip + 1 < count : clip > 0 {
			setSource(deck) { $0.write(UInt64(bitPattern: Int64(clip + (speed > 0 ? 1 : -1))), at: Slot(8, 4)) }
			cue(deck, to: speed > 0 ? 0 : duration(deck, self.clip(deck)) - 1)
		} else {
			cue(deck, to: next)
			send(status(deck) { $0[2] = 1; $0.write(0, at: Slot(6, 2)) })
			run(deck)
		}
	}
}
