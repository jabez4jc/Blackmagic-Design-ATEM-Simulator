import Atem


/// Commands that put settings back to their defaults: Fairlight equalisers and dynamics, and an advanced chroma key's
/// adjustments. The recording stands in for the defaults, so a reset puts back what the model's recording has.
/// Layouts follow Sofie atem-connection. Only touched from the switcher's event loop.
func simulateResets(_ controllers: SwitcherConnections, state: SwitcherState, onChange: @escaping () -> Void) {
	func restore(_ title: String, _ prefix: [UInt64] = [], _ slots: [Slot]? = nil) {
		for message in state.restore(title, prefix: prefix, slots: slots) { controllers.send(title: title, data: message) }
	}
	/// A Fairlight input source's index: input (UInt16), source (Int64).
	func source(_ data: [UInt8], input: Int) -> [UInt64] { [data.integer(at: Slot(input, 2)), data.integer(at: Slot(8, 8))] }

	// RICE: mask (1 equaliser, 2 band), -, input (UInt16), -, source (Int64), -, band. The equaliser is FASP's enabled
	// and gain fields and every band (AEBP: input, source, band).
	controllers.when(title: "RICE") { data, _ in
		let data = Array(data)
		guard data.count >= 18 else { return }
		let index = source(data, input: 2)
		if data[0] & 1 != 0 {
			restore("FASP", index, [Slot(29, 1), Slot(32, 4)])
			restore("AEBP", index)
		}
		if data[0] & 2 != 0 { restore("AEBP", index + [UInt64(data[17])]) }
		onChange()
	}
	// RICD: input (UInt16), -, source (Int64), -, what (1 dynamics: all of them and the make-up gain, 2 expander,
	// 4 compressor, 8 limiter).
	controllers.when(title: "RICD") { data, _ in
		let data = Array(data)
		guard data.count >= 18 else { return }
		let index = source(data, input: 0), what = data[17]
		if what & 1 != 0 { restore("FASP", index, [Slot(36, 4)]) }
		if what & 3 != 0 { restore("AIXP", index) }
		if what & 5 != 0 { restore("AICP", index) }
		if what & 9 != 0 { restore("AILP", index) }
		onChange()
	}
	// RMOE: mask (1 equaliser, 2 band), equaliser, band. The master equaliser is FAMP's enabled and gain fields and every
	// band (AMBP: band).
	controllers.when(title: "RMOE") { data, _ in
		let data = Array(data)
		guard data.count >= 3 else { return }
		if data[0] & 1 != 0 {
			restore("FAMP", [], [Slot(1, 1), Slot(4, 4)])
			restore("AMBP")
		}
		if data[0] & 2 != 0 { restore("AMBP", [UInt64(data[2])]) }
		onChange()
	}
	// RMOD: -, what (1 dynamics: all of them and the make-up gain, 4 compressor, 8 limiter). The master has no expander.
	controllers.when(title: "RMOD") { data, _ in
		let data = Array(data)
		guard data.count >= 2 else { return }
		let what = data[1]
		if what & 1 != 0 { restore("FAMP", [], [Slot(8, 4)]) }
		if what & 5 != 0 { restore("MOCP") }
		if what & 9 != 0 { restore("AMLP") }
		onChange()
	}
	// RACK: mix effect, keyer, -, what (1 key adjustments, 2 chroma correction, 4 colour adjustments) → KACk: mix effect,
	// keyer, foreground, background, key edge, spill, flare, brightness, contrast, saturation, red, green, blue (UInt16 each).
	controllers.when(title: "RACK") { data, _ in
		let data = Array(data)
		guard data.count >= 4 else { return }
		let parts = [(1, Slot(2, 6)), (2, Slot(8, 4)), (4, Slot(12, 12))].filter { data[3] & UInt8($0.0) != 0 }.map(\.1)
		if !parts.isEmpty { restore("KACk", [UInt64(data[0]), UInt64(data[1])], parts) }
		onChange()
	}
	// RInL: input (UInt16). Puts back the input's long and short names (InPr: input, long name, short name, ..., names are
	// the defaults at 26). Not in atem-connection; read from BMDSwitcherAPI's CBMDSwitcherInput::ResetNames.
	controllers.when(title: "RInL") { data, _ in
		let data = Array(data)
		guard data.count >= 2 else { return }
		restore("InPr", [data.integer(at: Slot(0, 2))], [Slot(2, 20), Slot(22, 4), Slot(26, 1)])
		onChange()
	}
	// AROR: audio routing output (UInt32). Puts back the output's source (AROP: output, source, … at 4). Not in
	// atem-connection; read from BMDSwitcherAPI's CBMDSwitcherAudioRoutingOutput::SetDefaultSource.
	controllers.when(title: "AROR") { data, _ in
		let data = Array(data)
		guard data.count >= 4 else { return }
		restore("AROP", [data.integer(at: Slot(0, 4))], [Slot(4, 4)])
		onChange()
	}
}
