import Foundation
import Atem
import NIOCore
import NIOPosix

/// Each audio source's on-air light: whether it's in the master, because it's on, or follows video (AFV) and its video
/// is on program, also through a key. Every recording agrees. Sent only when it changes. FMTl (Fairlight): count
/// (UInt16), 6 unused bytes, then source (Int64), input (UInt16) and the light for each. AMTl (classic): count (UInt16),
/// then input (UInt16) and the light. Both are padded to 4 bytes.
func updateAudioTally(_ controllers: SwitcherConnections, state: SwitcherState, onProgram: Set<UInt16>) {
	/// Media players' and Thunderbolt's audio inputs have numbers of their own.
	func followsProgram(_ input: UInt64) -> Bool {
		let video = switch input {
		case 2001 ... 2050: 3010 + (input - 2001) * 10
		case 2051: UInt64(3210)
		default: input
		}
		return onProgram.contains(UInt16(video))
	}
	func update(_ title: String, header: Int, size: Int, _ entries: (_ inputs: [UInt64]) -> [[UInt8]]) {
		guard let tally = state[title], tally.count >= header else { return }
		let count = min(Int(tally.integer(at: Slot(0, 2))), (tally.count - header) / size)
		// The inputs in the switcher's order, once each.
		var inputs = [UInt64]()
		for i in 0 ..< count {
			let input = tally.integer(at: Slot(header + (i + 1) * size - 3, 2))
			if inputs.last != input { inputs.append(input) }
		}
		let new = entries(inputs), bytes = new.flatMap { $0 }
		guard new.count != count || bytes != Array(tally[header ..< header + count * size]) else { return }
		var data = [UInt8](repeating: 0, count: (header + bytes.count + 3) / 4 * 4)
		data.write(UInt64(new.count), at: Slot(0, 2))
		data.replaceSubrange(header ..< header + bytes.count, with: bytes)
		controllers.send(title: title, data: state.update(title, index: [], length: data.count) { $0 = data })
	}
	// FASP byte 49: 1 off, 2 on, 4 follows video.
	update("FMTl", header: 8, size: 11) { inputs in
		let sources = Dictionary(grouping: state.all("FASP").filter { $0.count >= 50 }) { $0.integer(at: Slot(0, 2)) }
		return inputs.flatMap { input -> [[UInt8]] in
			let follows = followsProgram(input)
			return (sources[input] ?? []).map { source -> [UInt8] in
				let on = source[49] == 2 || (source[49] == 4 && follows)
				return Array(source[8 ..< 16]) + Array(source[0 ..< 2]) + [on ? 1 : 0]
			}
		}
	}
	// AMIP byte 8: 0 off, 1 on, 2 follows video.
	update("AMTl", header: 2, size: 3) { inputs in
		inputs.map { input in
			let mix = state["AMIP", input].map { $0[8] } ?? 0
			return [UInt8(input >> 8), UInt8(input & 0xff), mix == 1 || mix == 2 && followsProgram(input) ? 1 : 0]
		}
	}
}

/// Gives a Fairlight input the sources its configuration has (FAIP byte 10: 1 mono, 2 stereo, 4 dual mono), as recorded
/// switchers do: one stereo source, or a mono one for each channel. The new ones start with the settings of the source
/// they replace. FASD: input (UInt16), -, source (Int64) at 8, removes a source with its equaliser and dynamics.
func updateAudioSources(_ controllers: SwitcherConnections, state: SwitcherState, input: UInt64) {
	guard let configuration = state["FAIP", input], configuration.count > 10 else { return }
	let left: UInt64 = 0xffff_ffff_ffff_ff00, right = left + 1, stereo: UInt64 = 0xffff_ffff_ffff_0100
	let wanted = switch configuration[10] {
	case 1: [left]
	case 4: [left, right]
	default: [stereo]
	}
	let source = Slot(8, 8), titles = ["FASP", "FASG", "AEBP", "AIXP", "AICP", "AILP"]
	func messages(_ title: String) -> [[UInt8]] { state.all(title).filter { $0.count >= 16 && $0.integer(at: Slot(0, 2)) == input } }
	let old = messages("FASP").map { $0.integer(at: source) }
	guard let first = old.first, old != wanted else { return }
	let settings = titles.flatMap { title in messages(title).filter { $0.integer(at: source) == first }.map { (title, $0) } }
	for id in old {
		for title in titles {
			for message in messages(title) where message.integer(at: source) == id {
				state.remove(title, index: state.indexSlots(title).map { message.integer(at: $0) })
			}
		}
		var removal = [UInt8](repeating: 0, count: 16)
		removal.write(input, at: Slot(0, 2))
		removal.write(id, at: source)
		controllers.send(title: "FASD", data: removal)
	}
	for id in wanted {
		for (title, message) in settings {
			var new = message
			new.write(id, at: source)
			if title == "FASP", new.count > 16 { new[16] = id == stereo ? 1 : 0 }
			controllers.send(title: title, data: state.update(title, index: state.indexSlots(title).map { new.integer(at: $0) }, length: new.count) { $0 = new })
		}
	}
}

/// Audio level meters, sent ten times a second to each controller that asks for them (SFLN on Fairlight models, SALN on
/// the classic audio mixer). Every source carries a simulated programme-like signal around -18 dBFS; its meter follows its
/// gain and fader, and the master sums the sources whose on-air light is on, after the master
/// fader, and goes silent with fade to black when it follows it. Layouts follow Sofie atem-connection
/// (`src/commands/Fairlight`, `src/commands/Audio`) and, for the classic AMLv, LibAtem. Only touched from the event loop.
final class AudioMeters {
	private let controllers: SwitcherConnections
	private let state: SwitcherState
	private let fairlight: Bool
	/// Controllers that asked for levels. Weak, so a controller that goes away just drops out.
	private var listeners = [Weak]()
	private var ticker: RepeatedTask?
	private var time = 0.0
	/// Peak hold per meter, in dB.
	private var peaks = [String: Double]()

	static let silence = -100.0
	static let period = 0.1

	private struct Weak { weak var connection: ConnectionState? }

	init(_ controllers: SwitcherConnections, state: SwitcherState) {
		(self.controllers, self.state) = (controllers, state)
		fairlight = state["FAMP"] != nil
		guard fairlight || state["AMMO"] != nil else { return }
		// SFLN / SALN: send levels (1) or stop (0).
		controllers.when(title: fairlight ? "SFLN" : "SALN") { [self] data, context in
			listeners.removeAll { $0.connection == nil || $0.connection === context }
			if data.first.map({ $0 != 0 }) == true { listeners.append(Weak(connection: context)) }
			listeners.isEmpty ? stop() : start()
		}
		// Peak resets (RFLP on Fairlight, RAMP on classic) clear every peak hold.
		controllers.when(title: fairlight ? "RFLP" : "RAMP") { [self] _, _ in peaks.removeAll() }
		// RFIP: input (UInt16), -, source (Int64), …: clears one Fairlight source's peak holds.
		controllers.when(title: "RFIP") { [self] data, _ in
			let data = Array(data)
			guard data.count >= 16 else { return }
			let name = "\(data.integer(at: Slot(0, 2))).\(data.integer(at: Slot(8, 8)))"
			peaks = peaks.filter { !$0.key.hasPrefix(name) || $0.key.dropFirst(name.count).first?.isNumber == true }
		}
	}

	private func start() {
		guard ticker == nil else { return }
		ticker = MultiThreadedEventLoopGroup.currentEventLoop!.scheduleRepeatedTask(initialDelay: .zero, delay: .milliseconds(Int64(Self.period * 1000))) { [self] _ in tick() }
	}

	private func stop() {
		ticker?.cancel()
		ticker = nil
	}

	private func tick() {
		listeners.removeAll { $0.connection == nil }
		guard !listeners.isEmpty else { return stop() }
		time += Self.period
		let messages = fairlight ? fairlightLevels() : classicLevels()
		for listener in listeners {
			for (title, data) in messages { listener.connection?.send(title: title, data: data) }
		}
	}

	// MARK: Signal

	/// The simulated signal of source `n`, channel `channel` (0 left, 1 right), in dBFS.
	private func signal(_ n: Int, _ channel: Int) -> Double {
		let k = Double(n % 97)
		return -18 + 5 * sin(2 * .pi * 0.31 * time + k) + 3 * sin(2 * .pi * 1.7 * time + 1.3 * k + Double(channel)) + Double.random(in: -1.5 ... 1.5)
	}

	/// Holds the highest level, falling 1 dB a tick.
	private func peak(_ name: String, _ level: Double) -> Double {
		let held = max(level, (peaks[name] ?? Self.silence) - 1)
		peaks[name] = held
		return held
	}

	/// Sums levels in dB as powers.
	private func sum(_ levels: [Double]) -> Double {
		let power = levels.filter { $0 > Self.silence }.reduce(0) { $0 + pow(10, $1 / 10) }
		return power > 0 ? 10 * log10(power) : Self.silence
	}

	/// The sources whose on-air light is on: FMTl's and AMTl's entries without the light.
	private func onAir(_ title: String, header: Int, size: Int) -> Set<ArraySlice<UInt8>> {
		guard let tally = state[title] else { return [] }
		return Set(stride(from: header, through: tally.count - size, by: size).prefix(Int(tally.integer(at: Slot(0, 2))))
			.filter { tally[$0 + size - 1] != 0 }.map { tally[$0 ..< $0 + size - 1] })
	}

	private var fadedToBlack: Bool { state["FtbS", 0].map { $0.count > 1 && $0[1] != 0 } ?? false }

	// MARK: Fairlight

	/// FMLv per source: source (Int64), input (UInt16), then Int16 levels in 0.01 dB: input L, R, peak L, R; expander,
	/// compressor and limiter gain reduction; output L, R, peak L, R; level L, R, peak L, R. FDLv for the master: the same
	/// without source, input and expander.
	private func fairlightLevels() -> [(String, [UInt8])] {
		var messages = [(String, [UInt8])](), toMaster = [[Double]]()
		let onAir = onAir("FMTl", header: 8, size: 11)
		for source in state.all("FASP") where source.count >= 50 {
			let input = source.integer(at: Slot(0, 2)), id = source.integer(at: Slot(8, 8))
			let name = "\(input).\(id)"
			let inputLevels = (0 ..< 2).map { signal(Int(input) + Int(id & 0xff), $0) }
			let gain = Double(Int32(truncatingIfNeeded: source.integer(at: Slot(20, 4)))) / 100
			let fader = Double(Int32(truncatingIfNeeded: source.integer(at: Slot(44, 4)))) / 100
			let output = inputLevels.map { $0 + gain }
			let level = output.map { fader <= -100 ? Self.silence : $0 + fader }
			let data = Array(source[8 ..< 16]) + Array(source[0 ..< 2])
			if onAir.contains(data[...]) { toMaster.append(level) }
			let values = [inputLevels[0], inputLevels[1], peak(name + "i0", inputLevels[0]), peak(name + "i1", inputLevels[1]), 0, 0, 0,
			              output[0], output[1], peak(name + "o0", output[0]), peak(name + "o1", output[1]),
			              level[0], level[1], peak(name + "l0", level[0]), peak(name + "l1", level[1])]
			messages.append(("FMLv", data + values.flatMap(Self.centibels)))
		}
		if let master = state["FAMP"], master.count >= 17 {
			let input = (0 ..< 2).map { channel in sum(toMaster.map { $0[channel] }) }
			let fader = Double(Int32(truncatingIfNeeded: master.integer(at: Slot(12, 4)))) / 100
			let silent = fader <= -100 || (master[16] != 0 && fadedToBlack)
			let level = input.map { silent || $0 <= Self.silence ? Self.silence : $0 + fader }
			let values = [input[0], input[1], peak("mi0", input[0]), peak("mi1", input[1]), 0, 0,
			              input[0], input[1], peak("mo0", input[0]), peak("mo1", input[1]),
			              level[0], level[1], peak("ml0", level[0]), peak("ml1", level[1])]
			messages.append(("FDLv", values.flatMap(Self.centibels)))
		}
		return messages
	}

	private static func centibels(_ dB: Double) -> [UInt8] {
		let value = UInt16(bitPattern: Int16(max(-10000, min(0, dB)) * 100))
		return [UInt8(value >> 8), UInt8(value & 0xff)]
	}

	// MARK: Classic

	/// AMLv: number of sources (UInt16) twice, master L, R, peak L, R, monitor L, R, peak L, R (UInt32), the sources' ids
	/// (UInt16) padded to 4 bytes, then each source's L, R, peak L, peak R (UInt32). Levels are linear, 0x800000 is 0 dB.
	private func classicLevels() -> [(String, [UInt8])] {
		let inputs = state.all("AMIP").filter { $0.count >= 12 }, onAir = onAir("AMTl", header: 2, size: 3)
		var ids = [UInt8](), levels = [UInt8](), toMaster = [[Double]]()
		for input in inputs {
			let id = input.integer(at: Slot(0, 2))
			let gain = Self.decibels(input.integer(at: Slot(10, 2)))
			let level = (0 ..< 2).map { signal(Int(id), $0) + gain }
			if onAir.contains(input[0 ..< 2]) { toMaster.append(level) }
			ids += [UInt8(id >> 8), UInt8(id & 0xff)]
			levels += [level[0], level[1], peak("\(id)l", level[0]), peak("\(id)r", level[1])].flatMap(Self.linear)
		}
		ids += [UInt8](repeating: 0, count: (4 - ids.count % 4) % 4)
		let masterSettings = state["AMMO"] ?? []
		let silent = masterSettings.count > 4 && masterSettings[4] != 0 && fadedToBlack
		let masterGain = masterSettings.count >= 2 ? Self.decibels(masterSettings.integer(at: Slot(0, 2))) : 0
		let master = (0 ..< 2).map { channel in silent ? Self.silence : sum(toMaster.map { $0[channel] }) + masterGain }
		let masterLevels = [master[0], master[1], peak("ml", master[0]), peak("mr", master[1])]
		let count = [UInt8(inputs.count >> 8), UInt8(inputs.count & 0xff)]
		let header = count + count + (masterLevels + masterLevels).flatMap(Self.linear)
		return [("AMLv", header + ids + levels)]
	}

	/// The classic mixer's gain: 32768 is 0 dB.
	private static func decibels(_ value: UInt64) -> Double { value == 0 ? silence : 20 * log10(Double(value) / 32768) }

	private static func linear(_ dB: Double) -> [UInt8] {
		let value = dB <= silence ? 0 : UInt32(min(0x7f_ffff, pow(10, dB / 20) * 0x80_0000))
		return [UInt8(value >> 24), UInt8(value >> 16 & 0xff), UInt8(value >> 8 & 0xff), UInt8(value & 0xff)]
	}
}
