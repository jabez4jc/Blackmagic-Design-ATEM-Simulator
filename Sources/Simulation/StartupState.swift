import Foundation

/// A model's startup state: the switcher state a controller saved (SRsv), used instead of the model's recording when the
/// simulator starts as that model, until a controller clears it (SRcl). Kept as hex lines, like the recordings, one file
/// per model.
public struct StartupState {
	public static let defaultFolder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
		.appending(path: "AtemSimulator/Startup State", directoryHint: .isDirectory)
	/// Where macros are kept, one file a model (see Macros).
	public static let macrosFolder = defaultFolder.deletingLastPathComponent().appending(path: "Macros", directoryHint: .isDirectory)

	/// Status that isn't a setting, saved as the recording has it: recording, streaming, macros running or recording,
	/// tally, clocks, transition and fade-to-black progress, media players playing.
	static let status: Set<String> = ["RTMS", "RTMR", "RMRD", "RTMD", "StRS", "SRST", "SRSD", "MRPr", "MRcS", "TlIn", "TlSr", "FMTl", "AMTl", "Time", "DSTV",
	                                  "TrPs", "FtbS", "RCPS", "KeFS"]

	let file: URL

	init(folder: URL, model: SwitcherModel) {
		file = folder.appending(path: model.name + ".data")
	}

	/// The saved packets, or nil when there are none (or they can't be read).
	func load() -> [[UInt8]]? {
		try? String(contentsOf: file, encoding: .utf8).split(whereSeparator: \.isNewline).map { try SwitcherModel.bytes(hex: $0) }
	}

	func save(_ state: SwitcherState) throws {
		try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
		let lines = state.packets(keepingRecorded: Self.status).map { $0.map { String(format: "%02x", $0) }.joined() }
		try (lines.joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)
	}

	func clear() {
		try? FileManager.default.removeItem(at: file)
	}
}
