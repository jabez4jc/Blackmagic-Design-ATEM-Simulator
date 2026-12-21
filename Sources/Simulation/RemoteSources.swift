import Atem

/// Adding and removing external remote sources, new keys and internet probes. Their settings are in the settings table.
/// Layouts read from BMDSwitcherAPI's CBMDSwitcherRemoteSourceConfiguration and CBMDSwitcherRemoteSourceExternal.
/// Only touched from the switcher's event loop.
func simulateRemoteSources(_ controllers: SwitcherConnections, state: SwitcherState, onChange: @escaping () -> Void) {
	/// A key as switchers make them: four groups of four lowercase letters and digits.
	func newKey() -> [UInt8] {
		let characters = Array("abcdefghijklmnopqrstuvwxyz0123456789".utf8)
		return Array((0 ..< 4).map { _ in String(decoding: (0 ..< 4).map { _ in characters.randomElement()! }, as: UTF8.self) }
			.joined(separator: "-").utf8)
	}
	func padded(_ bytes: some Collection<UInt8>, to length: Int) -> [UInt8] {
		Array(bytes.prefix(length - 1)) + [UInt8](repeating: 0, count: length - min(bytes.count, length - 1))
	}

	// RIMa: key (64), name (64), enabled. Adds an external source: RIMs (ID, key, name) and RILo (ID, name, model,
	// connected, enabled, linked input), with a fresh ID, up to RSca's maximum number of sources. An empty key gets a
	// new one.
	controllers.when(title: "RIMa") { data, _ in
		let data = Array(data)
		let maximum = state["RSca"].map { Int($0[0]) } ?? 0
		guard data.count >= 129, state.all("RIMs").count < maximum else { return }
		var id: UInt32
		repeat { id = .random(in: 1 ... .max) } while state["RILo", UInt64(id)] != nil
		let key = data[0] == 0 ? padded(newKey(), to: 64) : Array(data[0 ..< 64])
		controllers.send(title: "RIMs", data: state.update("RIMs", index: [UInt64(id)], length: 132) {
			$0.replaceSubrange(4 ..< 68, with: key)
			$0.replaceSubrange(68 ..< 132, with: data[64 ..< 128])
		})
		controllers.send(title: "RILo", data: state.update("RILo", index: [UInt64(id)], length: 136) {
			$0[133] = data[128]
			$0.write(0xffff, at: Slot(134, 2))
		})
		onChange()
	}
	// RIMd: source ID (UInt32). Removes the source and tells controllers with RIMd.
	controllers.when(title: "RIMd") { data, _ in
		let data = Array(data)
		guard data.count >= 4 else { return }
		let id = data.integer(at: Slot(0, 4))
		guard state["RIMs", id] != nil else { return }
		state.remove("RIMs", index: [id])
		state.remove("RILo", index: [id])
		controllers.send(title: "RIMd", data: Array(data[0 ..< 4]))
		onChange()
	}
	// RIGk: source ID (UInt32). Gives the external source a new key.
	controllers.when(title: "RIGk") { data, _ in
		let data = Array(data)
		guard data.count >= 4, let source = state["RIMs", data.integer(at: Slot(0, 4))], source.count >= 132 else { return }
		controllers.send(title: "RIMs", data: state.update("RIMs", index: [data.integer(at: Slot(0, 4))], length: 132) {
			$0.replaceSubrange(4 ..< 68, with: padded(newKey(), to: 64))
		})
		onChange()
	}
	// RSip: no fields. Probes the internet connection; RSpr (internet status UInt16: 0 accessible, 1 testing, 2 offline,
	// 3 inaccessible; port status UInt16) reports testing, then the recorded result: the simulator can't be reached.
	controllers.when(title: "RSip") { _, _ in
		guard let status = state["RSpr"], status.count >= 2 else { return }
		var testing = status
		testing.write(1, at: Slot(0, 2))
		controllers.send(title: "RSpr", data: testing)
		controllers.send(title: "RSpr", data: status)
	}
}
