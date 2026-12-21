// The simulator without an app window: answers ATEM Software Control on UDP 9910 as the chosen switcher model, and
// serves a control page (power, model, input files, addresses) and its outputs to web browsers on TCP 9910. An open
// browser page also plays the files given to inputs, renders still captures and samples chroma key colours.
// Settings changed on the page or here are saved for the next start.
// Usage: AtemSimulatorHeadless ["model name"] [--input <input>=<video or image file> …] [--no-browser]
import Foundation
import Simulation

var arguments = Array(CommandLine.arguments.dropFirst())
if arguments.first == "--list" || arguments.first == "-h" || arguments.first == "--help" {
	print("""
	Usage: AtemSimulatorHeadless ["model name"] [--input <input>=<file> …] [--no-browser]
	  Opens the control page in a web browser, where the model, power and input files can be changed instead.
	  --input 3=clip.mp4   shows a video (looping, muted) or image file on input 3 instead of its test picture,
	                       in the web browser view and in still captures. Repeat for more inputs.
	  --no-browser         doesn't open the control page.
	The last model and input files are used again when none are given.
	Models:
	""")
	for model in SwitcherModel.all { print("  \(model.name)") }
	exit(0)
}
let openBrowser = !arguments.contains("--no-browser")
arguments.removeAll { $0 == "--no-browser" }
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
var model: SwitcherModel?
if let name = arguments.first {
	model = SwitcherModel.named(name)
	if model == nil {
		print("No model called \"\(name)\". Run with --list to see the models.")
		exit(1)
	}
}

let controlPage = "http://127.0.0.1:\(WebViewer.port)/control"

/// Opens `url` in the default web browser.
func open(_ url: String) {
	let process = Process()
	#if os(Windows)
	let windows = ProcessInfo.processInfo.environment["SystemRoot"] ?? "C:\\Windows"
	process.executableURL = URL(fileURLWithPath: windows + "\\System32\\rundll32.exe")
	process.arguments = ["url.dll,FileProtocolHandler", url]
	#elseif os(macOS)
	process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
	process.arguments = [url]
	#else
	process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
	process.arguments = ["xdg-open", url]
	#endif
	do { try process.run() } catch { print("Open \(url) in a web browser.") }
}

let control = SimulatorControl()
control.change { settings in
	if let model { settings.model = model.name }
	for (input, url) in inputs { settings.inputs["\(input)"] = url.path }
	settings.on = true
}
do {
	try control.web.start()
} catch {
	// Most likely the simulator is already running: show its page rather than start a second one that can't work.
	print("Couldn't listen on TCP port \(WebViewer.port): \(error). Is the simulator already running?")
	if openBrowser { open(controlPage) }
	exit(1)
}
control.start()
if let error = control.lastError { print(error) }
print("Control page: \(controlPage)")
let addresses = SimulatorControl.addresses()
print("From other computers, connect ATEM Software Control to " + (addresses.isEmpty ? "this computer's IP address" : addresses.joined(separator: " or ")) + ",")
print("and see the multiview, program, preview and auxes at " + (addresses.first.map { "http://\($0):\(WebViewer.port)" } ?? "http://<IP address>:\(WebViewer.port)") + ".")
print("Keep a browser page open for input files, still captures and chroma key sampling.")
print("Press Ctrl-C or close this window to stop.")
if openBrowser { open(controlPage) }
dispatchMain()
