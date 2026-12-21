@testable import Simulation

/// Applies every settings command to every recorded message it can change, on every model, and returns what a real
/// switcher would never send: a state message at a length no recording has for its title (the model's own recording,
/// or any recording when the model's lacks the title). ATEM Software Control drops the connection on one.
/// Needs a debug build (`@testable`).
func everySettingsCommandProblems() -> [String] {
	// A field the command sends wider than its state keeps loses its high bytes (a dip source of 1000 became 59601).
	var problems = Set((SettingCommand.generated + SettingCommand.handWritten).flatMap { command in
		command.fields.filter { $0.set.size > $0.state.size }.map { "\(command.title) → \(command.state): field at \($0.set.offset) is cut to \($0.state.size) byte(s)" }
	})
	for model in SwitcherModel.all {
		let state = SwitcherState(recording: model.initialState, protocolVersion: model.protocolNumber)
		var lengths = [String: Set<Int>]()
		for command in SwitcherModel.commands(in: model.initialState) {
			lengths[command.title, default: []].insert(command.data.count)
		}
		let commands = (SettingCommand.generated + SettingCommand.handWritten).filter { $0.protocols.contains(state.protocolVersion) }
		for command in commands {
			// One command per recorded message of its state (index copied across), or one at index 0 if there's none.
			let slots = state.indexSlots(command.state)
			let targets = state.all(command.state).map { message in slots.map { message.integer(at: $0) } }
			for index in targets.isEmpty ? [slots.map { _ in UInt64(0) }] : targets {
				let size = ([command.mask].compactMap { $0 } + command.fields.map(\.set)).map(\.end).max() ?? 0
				var data = [UInt8](repeating: 0, count: max(size, command.index.map { $0.set + $0.size }.max() ?? 0))
				if let mask = command.mask { data.write(.max >> (64 - 8 * UInt64(mask.size)), at: mask) }
				for (slot, value) in zip(slots, index) {
					guard let pair = command.index.first(where: { $0.state == slot.offset }) else { continue }
					data.write(value, at: Slot(pair.set, pair.size))
				}
				guard let message = state.apply(command, data) else { continue }
				let recorded = lengths[command.state] ?? SwitcherState.recordedLengths[command.state].map { [$0] } ?? []
				if !recorded.contains(message.count) {
					problems.insert("\(model.name): \(command.title) → \(command.state) is \(message.count) bytes, recorded \(recorded.sorted())")
				}
			}
		}
	}
	return problems.sorted()
}
