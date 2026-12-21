import Foundation
import Atem
import Simulation

extension Watcher {
	enum RIMa: Title { static let title = Message.Title(string: "RIMa") }
	enum RIMd: Title { static let title = Message.Title(string: "RIMd") }
	enum RIGk: Title { static let title = Message.Title(string: "RIGk") }
	enum RIMs: Title { static let title = Message.Title(string: "RIMs") }
	enum RILo: Title { static let title = Message.Title(string: "RILo") }
	enum RISs: Title { static let title = Message.Title(string: "RISs") }
	enum RSDs: Title { static let title = Message.Title(string: "RSDs") }
	enum RSis: Title { static let title = Message.Title(string: "RSis") }
	enum RSip: Title { static let title = Message.Title(string: "RSip") }
	enum RSpr: Title { static let title = Message.Title(string: "RSpr") }
}

/// Remote sources on the Mini Extreme ISO G2 (recorded with 4 external sources, 8 at most): add one, enable and link it,
/// rename it, give it a new key, change discoverable and the internet settings, probe, then remove the new source and a
/// recorded one, which a controller connecting afterwards doesn't get.
func checkRemoteSources(_ watcher: Watcher) throws {
	func text(_ bytes: [UInt8], _ range: Range<Int>) -> String { String(decoding: bytes[range].prefix { $0 != 0 }, as: UTF8.self) }
	func padded(_ string: String, _ length: Int) -> [UInt8] { Array(string.utf8) + [UInt8](repeating: 0, count: length - string.utf8.count) }
	func source(_ id: [UInt8], _ title: String) -> [UInt8]? { watcher.messages(title).last { Array($0[0 ..< 4]) == id } }

	// RIMa: key (empty: a new one), name, enabled → RIMs: ID, key, name; RILo: ID, …, enabled at 133, linked input at 134.
	let before = Set(watcher.messages("RIMs").map { Array($0[0 ..< 4]) })
	watcher.send(Watcher.RIMa.self, [UInt8](repeating: 0, count: 64) + padded("Check remote", 64) + [1, 0, 0, 0])
	watcher.wait(5, "a remote source was never added") { watcher.messages("RIMs").contains { !before.contains(Array($0[0 ..< 4])) && text($0, 68 ..< 132) == "Check remote" } }
	let added = watcher.messages("RIMs").last { !before.contains(Array($0[0 ..< 4])) }!
	let id = Array(added[0 ..< 4]), key = text(added, 4 ..< 68)
	check(key.range(of: "^[a-z0-9]{4}(-[a-z0-9]{4}){3}$", options: .regularExpression) != nil, "the new remote source's key is \(key)")
	watcher.wait(5, "the new remote source has no enabled, unlinked RILo") { source(id, "RILo").map { $0[133] == 1 && $0[134] == 0xff && $0[135] == 0xff } ?? false }

	// RISs: ID, enabled, -, linked input. RIMs: ID, key, name, sent as a setting.
	watcher.send(Watcher.RISs.self, id + [0, 0, 0, 5])
	watcher.wait(5, "the remote source was never disabled and linked to input 5") { source(id, "RILo").map { $0[133] == 0 && $0[135] == 5 } ?? false }
	watcher.send(Watcher.RIMs.self, id + padded(key, 64) + padded("Renamed remote", 64))
	watcher.wait(5, "the remote source was never renamed") { source(id, "RIMs").map { text($0, 68 ..< 132) == "Renamed remote" } ?? false }
	watcher.send(Watcher.RIGk.self, id)
	watcher.wait(5, "the remote source never got a new key") { source(id, "RIMs").map { text($0, 4 ..< 68) != key } ?? false }

	// RSDs: discoverable. RSis: address (256), port (UInt16). RSip: probe → RSpr reports testing (1), then the result.
	watcher.send(Watcher.RSDs.self, [0, 0, 0, 0])
	watcher.wait(5, "remote sources never stopped being discoverable") { watcher.messages("RSDs").last?[0] == 0 }
	watcher.send(Watcher.RSis.self, padded("10.0.0.1", 256) + [0x04, 0xd2, 0, 0])
	watcher.wait(5, "the remote source internet settings never changed") {
		watcher.messages("RSis").last.map { text($0, 0 ..< 256) == "10.0.0.1" && $0[256] == 0x04 && $0[257] == 0xd2 } ?? false
	}
	let probes = watcher.messages("RSpr").count
	watcher.send(Watcher.RSip.self, [])
	watcher.wait(5, "the internet probe never reported testing") { watcher.messages("RSpr").dropFirst(probes).contains { $0[1] == 1 } }

	// RIMd: ID. The new source and the recorded 0x3fada86e go.
	let recorded: [UInt8] = [0x3f, 0xad, 0xa8, 0x6e]
	for removed in [id, recorded] { watcher.send(Watcher.RIMd.self, removed) }
	watcher.wait(5, "the remote sources were never removed") { [id, recorded].allSatisfy { removed in watcher.messages("RIMd").contains { $0 == removed } } }
	let latecomer = try Watcher()
	latecomer.wait(10, "a new controller still got the removed remote sources, or not the renamed internet address") {
		!latecomer.messages("RIMs").isEmpty && latecomer.messages("RIMs").allSatisfy { ![id, recorded].contains(Array($0[0 ..< 4])) }
			&& latecomer.messages("RILo").allSatisfy { ![id, recorded].contains(Array($0[0 ..< 4])) }
			&& latecomer.messages("RSis").last.map { text($0, 0 ..< 256) == "10.0.0.1" } ?? false
	}
}
