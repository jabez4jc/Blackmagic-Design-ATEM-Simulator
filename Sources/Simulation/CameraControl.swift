import Atem

/// Camera control: a controller's CCmd sets a camera parameter (or, when relative, adjusts it), and the switcher reports
/// the parameter's new value as CCdP to every controller, as it would once the camera confirmed it. Values aren't
/// clamped to each parameter's range. Layouts follow Sofie atem-connection (`src/commands/CameraControlCommand.ts`).
func simulateCameraControl(_ controllers: SwitcherConnections, state: SwitcherState, onChange: @escaping () -> Void) {
	// CCmd: source, category, parameter, relative, type, -, counts of 8, 16, 32 and 64-bit values (UInt16 each), -, -, values.
	// CCdP: source, category, parameter, type, the same counts, periodic flush, -, -, -, values. Values are padded to 8 bytes.
	controllers.when(title: "CCmd") { data, _ in
		let command = Array(data)
		guard command.count >= 16 else { return }
		let (type, relative) = (command[4], command[3] != 0)
		let counts = (0 ..< 4).map { Int(command.integer(at: Slot(6 + 2 * $0, 2))) }
		// Types: 0 bool, 1 Int8, 2 Int16, 3 Int32, 4 Int64, 5 string, 0x80 5.11 fixed point (Int16).
		let (size, count): (Int, Int)
		switch type {
		case 0, 1, 5: (size, count) = (1, counts[0])
		case 2, 0x80: (size, count) = (2, counts[1])
		case 3: (size, count) = (4, counts[2])
		case 4: (size, count) = (8, counts[3])
		default: return
		}
		guard 16 + size * count <= command.count else { return }
		let index = command[0 ..< 3].map(UInt64.init)
		let old = state["CCdP", index[0], index[1], index[2]]
		var values = Array(command[16 ..< 16 + size * count])
		if relative, ![0, 5].contains(type), let old, old.count >= 16 + size * count, old[3] == type {
			for i in 0 ..< count {
				let slot = Slot(16 + i * size, size)
				let change = command.signed(at: slot), added = old.signed(at: slot).addingReportingOverflow(change)
				let sum = added.overflow ? (change < 0 ? .min : .max) : added.partialValue
				let limit = size == 8 ? Int64.max : Int64(1) << (size * 8 - 1) - 1
				values.write(UInt64(bitPattern: max(-limit - 1, min(limit, sum))), at: Slot(i * size, size))
			}
		}
		// Built in steps: as one expression it's too much for the type checker of older compilers.
		var message: [UInt8] = [command[0], command[1], command[2], type]
		message += command[6 ..< 14]
		message += [old.map { $0[12] } ?? 0, 0, 0, 0]
		message += values
		message += [UInt8](repeating: 0, count: (8 - values.count % 8) % 8)
		controllers.send(title: "CCdP", data: state.update("CCdP", index: index, length: message.count) { $0 = message })
		onChange()
	}
}

extension Array where Element == UInt8 {
	/// The big-endian signed integer in `slot` (at most 8 bytes).
	func signed(at slot: Slot) -> Int64 {
		let shift = UInt64(64 - slot.size * 8)
		return Int64(bitPattern: integer(at: slot) << shift) >> Int64(shift)
	}
}
