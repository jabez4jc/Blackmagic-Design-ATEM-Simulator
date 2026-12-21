import Foundation
import Atem
import Simulation

extension Watcher {
	enum CF2P: Title { static let title = Message.Title(string: "CF2P") }
	enum FI2P: Title { static let title = Message.Title(string: "FI2P") }
	enum vsIP: Title { static let title = Message.Title(string: "vsIP") }
	enum vsDP: Title { static let title = Message.Title(string: "vsDP") }
	enum vsDp: Title { static let title = Message.Title(string: "vsDp") }
	enum vscR: Title { static let title = Message.Title(string: "vscR") }
	enum vsPG: Title { static let title = Message.Title(string: "vsPG") }
	enum vspg: Title { static let title = Message.Title(string: "vspg") }
	enum InVs: Title { static let title = Message.Title(string: "InVs") }
}

/// VISCA over IP on the Mini Extreme ISO G2 (no cameras recorded): add a camera at 127.0.0.1, turn it off, give input 1
/// to it, ping its address (a conflict) and remove it (input 1 goes back to none), then ping again (answered).
func checkVisca(_ watcher: Watcher) {
	func padded(_ string: String) -> [UInt8] { Array(string.utf8) + [UInt8](repeating: 0, count: 64 - string.utf8.count) }
	func text(_ bytes: [UInt8], _ at: Int) -> String { String(decoding: bytes[at ..< at + 64].prefix { $0 != 0 }, as: UTF8.self) }
	func device() -> [UInt8]? { watcher.messages("vsDp").last { $0[0 ..< 4] == [0, 0, 0, 0] } }

	// vsIP: URL, name → vsDp: device, enabled, connection, state, name at 7, URL at 71.
	watcher.send(Watcher.vsIP.self, padded("127.0.0.1") + padded("Check VISCA"))
	watcher.wait(5, "the VISCA camera was never added") { device().map { $0[4] == 1 && text($0, 7) == "Check VISCA" && text($0, 71) == "127.0.0.1" } ?? false }
	// vsDP: mask, -, -, -, device, enabled, name, URL.
	watcher.send(Watcher.vsDP.self, [1, 0, 0, 0, 0, 0, 0, 0, 0] + padded("") + padded("") + [0, 0, 0])
	watcher.wait(5, "the VISCA camera was never turned off") { device()?[4] == 0 }
	// InVs: input, -, -, device.
	watcher.send(Watcher.InVs.self, [0, 1, 0, 0, 0, 0, 0, 0])
	watcher.wait(5, "input 1 never got VISCA camera 0") { watcher.messages("InVs").last { $0[1] == 1 }.map { $0[4 ..< 8] == [0, 0, 0, 0] } ?? false }
	// vsPG: URL → vspg: URL, result (UInt16).
	func ping(_ expected: UInt8, _ what: String) {
		let before = watcher.messages("vspg").count
		watcher.send(Watcher.vsPG.self, padded("127.0.0.1"))
		watcher.wait(5, "pinging 127.0.0.1 \(what) didn't answer \(expected)") {
			watcher.messages("vspg").dropFirst(before).contains { text($0, 0) == "127.0.0.1" && $0[65] == expected }
		}
	}
	ping(3, "while a camera has it")
	watcher.send(Watcher.vscR.self, [0, 0, 0, 0])
	watcher.wait(5, "the VISCA camera was never removed, or input 1 kept it") {
		watcher.messages("vscR").contains { $0 == [0, 0, 0, 0] } && watcher.messages("InVs").last { $0[1] == 1 }.map { $0[4 ..< 8] == [0xff, 0xff, 0xff, 0xff] } ?? false
	}
	ping(0, "once free")
}
