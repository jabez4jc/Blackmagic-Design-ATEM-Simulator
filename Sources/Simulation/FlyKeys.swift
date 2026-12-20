import Atem
import NIOCore
import NIOPosix

/// Flying keys: an upstream key's DVE settings (`KeDV`) can be stored as keyframe A or B (`KKFP`), and the key can run to
/// A, B, full screen or off screen in a direction, moving frame by frame over the key's DVE rate. `KeFS` says which
/// keyframes are stored and which one the key is at. Layouts follow Sofie atem-connection; positions are in thousandths of
/// a screen unit (x ±16, y ±9). Only touched from the switcher's event loop.
final class FlyKeys {
	private let controllers: SwitcherConnections
	private let state: SwitcherState
	private let frame: TimeAmount
	private let onChange: () -> Void
	private var running = [[UInt64]: RepeatedTask]()

	/// Where KeDV and KKFP keep the same settings (KeDV offset, KKFP offset, size): size, position and rotation; border
	/// widths; border softness, bevel and opacity; border colour; light source; mask.
	private static let keyframeFields = [(4, 4, 20), (28, 24, 4), (32, 28, 5), (38, 34, 6), (44, 40, 2), (46, 42, 1), (48, 44, 8)]

	init(_ controllers: SwitcherConnections, state: SwitcherState, frameRate: Double, onChange: @escaping () -> Void) {
		(self.controllers, self.state, self.onChange) = (controllers, state, onChange)
		frame = .nanoseconds(Int64(1_000_000_000 / frameRate))

		// SFKF: mix effect, keyer, keyframe (1 A, 2 B).
		controllers.when(title: "SFKF") { [self] data, _ in
			let data = Array(data)
			guard data.count >= 3, (1 ... 2).contains(data[2]), let dve = state["KeDV", UInt64(data[0]), UInt64(data[1])], dve.count >= 56 else { return }
			send("KKFP", state.update("KKFP", index: [UInt64(data[0]), UInt64(data[1]), UInt64(data[2])], length: 52) { keyframe in
				for (from, to, size) in Self.keyframeFields { keyframe.replaceSubrange(to ..< to + size, with: dve[from ..< from + size]) }
			})
			send("KeFS", flyState(data[0], data[1]) { $0[Int(data[2]) + 1] = 1 })
		}
		// RFKF: mix effect, keyer, keyframe (1 A, 2 B): clears a stored keyframe. Not in atem-connection; read from
		// BMDSwitcherAPI's CBMDSwitcherKeyFlyParameters::ClearKeyFrame.
		controllers.when(title: "RFKF") { [self] data, _ in
			let data = Array(data)
			guard data.count >= 3, (1 ... 2).contains(data[2]) else { return }
			send("KeFS", flyState(data[0], data[1]) { $0[Int(data[2]) + 1] = 0 })
		}
		// RFlK: -, mix effect, keyer, -, keyframe (1 A, 2 B, 3 full, 4 infinity), direction (for infinity).
		controllers.when(title: "RFlK") { [self] data, _ in
			let data = Array(data)
			guard data.count >= 6 else { return }
			run(data[1], data[2], to: data[4], direction: data[5])
		}
	}

	private func send(_ title: String, _ data: [UInt8]) {
		controllers.send(title: title, data: data)
		onChange()
	}

	/// KeFS: mix effect, keyer, A stored, B stored, -, -, at keyframe (1 A, 2 B, 4 full, 8 infinity), infinity direction.
	/// The at-keyframe bits are as BMDSwitcherAPI's CBMDSwitcherKeyFlyParameters::IsAtKeyFrames reads them.
	private func flyState(_ me: UInt8, _ keyer: UInt8, _ change: (inout [UInt8]) -> Void) -> [UInt8] {
		state.update("KeFS", index: [UInt64(me), UInt64(keyer)], length: 8, change)
	}

	private func run(_ me: UInt8, _ keyer: UInt8, to keyframe: UInt8, direction: UInt8) {
		let index = [UInt64(me), UInt64(keyer)]
		guard let start = state["KeDV", UInt64(me), UInt64(keyer)], start.count >= 57 else { return }
		var target = start
		switch keyframe {
		case 1, 2:
			guard state["KeFS", UInt64(me), UInt64(keyer)].map({ $0.count > 3 && $0[Int(keyframe) + 1] != 0 }) == true,
			      let stored = state["KKFP", UInt64(me), UInt64(keyer), UInt64(keyframe)], stored.count >= 52 else { return }
			for (from, to, size) in Self.keyframeFields { target.replaceSubrange(from ..< from + size, with: stored[to ..< to + size]) }
		case 3:
			target.write(1000, at: Slot(4, 4)); target.write(1000, at: Slot(8, 4))
			target.write(0, at: Slot(12, 4)); target.write(0, at: Slot(16, 4)); target.write(0, at: Slot(20, 4))
		case 4:
			// Off the screen's edge in the direction (1 top left … 9 bottom right, rows of three); centre of key (0) and
			// centre (5) shrink the key to nothing there instead.
			let width = Int(start.integer(at: Slot(4, 4))) * 16, height = Int(start.integer(at: Slot(8, 4))) * 9
			if direction == 0 || direction == 5 {
				target.write(0, at: Slot(4, 4)); target.write(0, at: Slot(8, 4))
				if direction == 5 { target.write(0, at: Slot(12, 4)); target.write(0, at: Slot(16, 4)) }
			} else {
				let column = Int(direction - 1) % 3 - 1, row = 1 - Int(direction - 1) / 3
				if column != 0 { target.write(UInt64(bitPattern: Int64(column * (16000 + width))), at: Slot(12, 4)) }
				if row != 0 { target.write(UInt64(bitPattern: Int64(row * (9000 + height))), at: Slot(16, 4)) }
			}
		default: return
		}
		running[index]?.cancel()
		let frames = max(1, Int(start[56]))
		let at: UInt8 = [1: 1, 2: 2, 3: 4, 4: 8][keyframe] ?? 0
		send("KeFS", flyState(me, keyer) { $0[6] = 0 })
		var step = 0
		running[index] = MultiThreadedEventLoopGroup.currentEventLoop!.scheduleRepeatedTask(initialDelay: frame, delay: frame) { [self] task in
			step += 1
			send("KeDV", state.update("KeDV", index: index, length: start.count) { dve in
				// Size, position and rotation move a step at a time; the other settings change at the end.
				for offset in stride(from: 4, to: 24, by: 4) {
					let from = Int64(Int32(truncatingIfNeeded: start.integer(at: Slot(offset, 4))))
					let to = Int64(Int32(truncatingIfNeeded: target.integer(at: Slot(offset, 4))))
					dve.write(UInt64(bitPattern: from + (to - from) * Int64(step) / Int64(frames)), at: Slot(offset, 4))
				}
				if step >= frames { dve.replaceSubrange(24 ..< 56, with: target[24 ..< 56]) }
			})
			guard step >= frames else { return }
			task.cancel()
			running[index] = nil
			send("KeFS", flyState(me, keyer) { $0[6] = at; $0[7] = keyframe == 4 ? direction : 0 })
		}
	}
}
