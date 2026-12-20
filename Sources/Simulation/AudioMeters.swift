import Foundation
import Atem
import NIOCore
import NIOPosix

/// Audio level meters, sent ten times a second to each controller that asks for them (SFLN on Fairlight models, SALN on
/// the classic audio mixer). Every source carries a simulated programme-like signal around -18 dBFS; its meter follows its
/// gain and fader, and the master sums the sources that are on (or follow video and are on program), after the master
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

	private var program: UInt64? { state["PrgI", 0].map { $0.integer(at: Slot(2, 2)) } }

	private var fadedToBlack: Bool { state["FtbS", 0].map { $0.count > 1 && $0[1] != 0 } ?? false }

	// MARK: Fairlight

	/// FMLv per source: source (Int64), input (UInt16), then Int16 levels in 0.01 dB: input L, R, peak L, R; expander,
	/// compressor and limiter gain reduction; output L, R, peak L, R; level L, R, peak L, R. FDLv for the master: the same
	/// without source, input and expander.
	private func fairlightLevels() -> [(String, [UInt8])] {
		var messages = [(String, [UInt8])](), toMaster = [[Double]]()
		for source in state.all("FASP") where source.count >= 50 {
			let input = source.integer(at: Slot(0, 2)), id = source.integer(at: Slot(8, 8))
			let name = "\(input).\(id)"
			let inputLevels = (0 ..< 2).map { signal(Int(input) + Int(id & 0xff), $0) }
			let gain = Double(Int32(truncatingIfNeeded: source.integer(at: Slot(20, 4)))) / 100
			let fader = Double(Int32(truncatingIfNeeded: source.integer(at: Slot(44, 4)))) / 100
			let output = inputLevels.map { $0 + gain }
			let level = output.map { fader <= -100 ? Self.silence : $0 + fader }
			let mix = source[49]
			if mix == 2 || (mix == 4 && program == input) { toMaster.append(level) }
			let data = Array(source[8 ..< 16]) + Array(source[0 ..< 2])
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
		let inputs = state.all("AMIP").filter { $0.count >= 12 }
		var ids = [UInt8](), levels = [UInt8](), toMaster = [[Double]]()
		for input in inputs {
			let id = input.integer(at: Slot(0, 2))
			let gain = Self.decibels(input.integer(at: Slot(10, 2)))
			let level = (0 ..< 2).map { signal(Int(id), $0) + gain }
			if input[8] == 1 || (input[8] == 2 && program == id) { toMaster.append(level) }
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
