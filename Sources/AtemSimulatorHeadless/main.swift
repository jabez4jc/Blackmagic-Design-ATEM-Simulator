// The simulator without a window: answers ATEM Software Control on UDP 9910 as the chosen switcher model until stopped,
// and serves its outputs to web browsers on TCP 9910. An open browser page also plays the files given to inputs, renders
// still captures and samples chroma key colours.
// Usage: AtemSimulatorHeadless ["model name"] [--input <input>=<video or image file> …]   (--list prints the models)
import Foundation
import Atem
import Simulation

var arguments = Array(CommandLine.arguments.dropFirst())
if arguments.first == "--list" || arguments.first == "-h" || arguments.first == "--help" {
	print("""
	Usage: AtemSimulatorHeadless ["model name"] [--input <input>=<file> …]
	  --input 3=clip.mp4   shows a video (looping, muted) or image file on input 3 instead of its test picture,
	                       in the web browser view and in still captures. Repeat for more inputs.
	Models:
	""")
	for model in SwitcherModel.all { print("  \(model.name)") }
	exit(0)
}
var inputs = [UInt16: URL]()
while let at = arguments.firstIndex(of: "--input") {
	let value = at + 1 < arguments.count ? arguments[at + 1] : ""
	let parts = value.split(separator: "=", maxSplits: 1).map(String.init)
	guard parts.count == 2, let input = UInt16(parts[0]), (1 ... 999).contains(input), FileManager.default.isReadableFile(atPath: parts[1]) else {
		print("--input wants <input number>=<readable video or image file>, not \"\(value)\".")
		exit(1)
	}
	inputs[input] = URL(fileURLWithPath: parts[1])
	arguments.removeSubrange(at ... at + 1)
}
let name = arguments.first ?? "ATEM Mini Extreme ISO G2"
guard let model = SwitcherModel.all.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
	print("No model called \"\(name)\". Run with --list to see the models.")
	exit(1)
}

let web = WebViewer(model: model)
web.setInputs(inputs)
let grey = Data(Array([[UInt8]](repeating: [128, 128, 128, 255], count: model.frameSize.width * model.frameSize.height).joined()))
let switcher = Switcher(initialState: model.initialState) {
	simulateSwitcher($0, model: model, onStill: { still in
		web.store(still)
		guard still.clip == nil else { return }  // clips arrive a frame at a time
		print(still.isCleared ? "Cleared media pool slot \(still.slot + 1)" : "Received \"\(still.name)\" in media pool slot \(still.slot + 1)")
	}, onPicture: web.show, captureProgram: { done in
		web.capture { done($0 ?? grey) }  // mid grey with no browser page open, as before
	}, sampleColour: { fill, box, done in
		web.sample(fill, in: box) { if let colour = $0 { done(colour.red, colour.green, colour.blue) } }
	})
}
do {
	_ = try switcher.channel.wait()
} catch {
	print("Couldn't start on UDP port 9910: \(error). Is another simulator or switcher app using it?")
	exit(1)
}
let advertisement: Advertisement?
do {
	advertisement = try Advertisement(model: model, uniqueID: Advertisement.uniqueID(install: ProcessInfo.processInfo.hostName, model: model))
} catch {
	advertisement = nil
	print("\(error); connect by IP address.")
}
print("Simulating \(model.name) (firmware \(model.firmware)) on UDP port 9910.")
print("In ATEM Software Control, connect to this computer's IP address.")
do {
	try web.start()
	print("Multiview, program, preview and auxes in a web browser: http://<this computer's IP address>:\(WebViewer.port)")
	print("Keep a browser page open for input files, still captures and chroma key sampling.")
	for (input, url) in inputs.sorted(by: { $0.key < $1.key }) { print("Input \(input): \(url.lastPathComponent)") }
} catch {
	print("No browser view: couldn't listen on TCP port \(WebViewer.port): \(error)")
}
print("Press Ctrl-C to stop.")
try switcher.channel.wait().closeFuture.wait()
withExtendedLifetime(advertisement) {}
