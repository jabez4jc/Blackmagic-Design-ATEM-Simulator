import Atem
import Foundation
import NIOPosix

/// VISCA over IP: adding and removing cameras and pinging an address. A device's settings are in the settings table.
/// Layouts read from BMDSwitcherAPI's CBMDSwitcherVisca. Only touched from the switcher's event loop.
func simulateVisca(_ controllers: SwitcherConnections, state: SwitcherState, onChange: @escaping () -> Void) {
	/// The URL in a command, up to its terminating zero.
	func url(_ data: [UInt8]) -> String { String(decoding: data[0 ..< 64].prefix { $0 != 0 }, as: UTF8.self) }

	// vsIP: URL (64), name (64). Adds an IP camera as vsDp (device UInt32, enabled, connection 0 IP, state 0
	// disconnected, name at 7, URL at 71) with the lowest free device number, up to vscp's maximum (flags, max IP
	// devices UInt32, max serial devices UInt32). Nothing answers VISCA here, so it stays disconnected.
	controllers.when(title: "vsIP") { data, _ in
		let data = Array(data)
		let devices = Set(state.all("vsDp").map { $0.integer(at: Slot(0, 4)) })
		guard data.count >= 128, let capabilities = state["vscp"], capabilities.count >= 8,
		      devices.count < Int(capabilities.integer(at: Slot(4, 4))) else { return }
		let device = (0 ... UInt64(devices.count)).first { !devices.contains($0) }!
		controllers.send(title: "vsDp", data: state.update("vsDp", index: [device], length: 136) {
			$0[4] = 1
			$0.replaceSubrange(7 ..< 71, with: data[64 ..< 128])
			$0.replaceSubrange(71 ..< 135, with: data[0 ..< 64])
		})
		onChange()
	}
	// vscR: device (UInt32). Removes it (and tells controllers with vscR); inputs using it (InVs) go back to none.
	controllers.when(title: "vscR") { data, _ in
		let data = Array(data)
		guard data.count >= 4, state["vsDp", data.integer(at: Slot(0, 4))] != nil else { return }
		let device = data.integer(at: Slot(0, 4))
		state.remove("vsDp", index: [device])
		controllers.send(title: "vscR", data: Array(data[0 ..< 4]))
		for input in state.all("InVs") where input.count >= 8 && input.integer(at: Slot(4, 4)) == device {
			controllers.send(title: "InVs", data: state.update("InVs", index: [input.integer(at: Slot(0, 2))], length: input.count) {
				$0.write(0xffff_ffff, at: Slot(4, 4))
			})
		}
		onChange()
	}
	// vsPG: URL (64) → vspg to the asking controller: URL (64), result (UInt16: 0 success, 1 timeout, 2 unreachable,
	// 3 address conflict). The Mac really pings the address; one a camera already has is a conflict.
	controllers.when(title: "vsPG") { data, connection in
		let data = Array(data)
		guard data.count >= 64, let loop = MultiThreadedEventLoopGroup.currentEventLoop else { return }
		let address = url(data)
		let reply = { (result: UInt8) in loop.execute { connection.send(title: "vspg", data: Array(data[0 ..< 64]) + [0, result, 0, 0]) } }
		if state.all("vsDp").contains(where: { $0.count >= 135 && url(Array($0[71 ..< 135])) == address }) { return reply(3) }
		// Only something that looks like an address goes to ping, never an option.
		guard address.first.map({ $0.isLetter || $0.isNumber }) ?? false,
		      address.allSatisfy({ $0.isLetter || $0.isNumber || ".-:".contains($0) }) else { return reply(2) }
		DispatchQueue.global().async {
			// One ping, waiting up to 2 seconds. The exit status that means "no answer" differs by platform.
			#if os(Windows)
			let (path, arguments, noAnswer) = ("C:\\Windows\\System32\\PING.EXE", ["-n", "1", "-w", "2000", address], Int32(1))
			#elseif os(Linux)
			let (path, arguments, noAnswer) = ("/bin/ping", ["-c", "1", "-W", "2", address], Int32(1))
			#else
			// macOS ping exits 2 when not answered, and 68 or 1 for an address it can't use.
			let (path, arguments, noAnswer) = ("/sbin/ping", ["-c", "1", "-t", "2", address], Int32(2))
			#endif
			let ping = Process()
			ping.executableURL = URL(fileURLWithPath: path)
			ping.arguments = arguments
			ping.standardOutput = FileHandle.nullDevice
			ping.standardError = FileHandle.nullDevice
			guard (try? ping.run()) != nil else { return reply(2) }
			ping.waitUntilExit()
			reply(ping.terminationStatus == 0 ? 0 : ping.terminationStatus == noAnswer ? 1 : 2)
		}
	}
}
