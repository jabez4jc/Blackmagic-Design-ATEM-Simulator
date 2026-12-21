// The simulator without a window: answers ATEM Software Control on UDP 9910 as the chosen switcher model until stopped.
// Usage: AtemSimulatorHeadless ["model name"]   (--list prints the models)
import Foundation
import Atem
import Simulation

let arguments = CommandLine.arguments.dropFirst()
if arguments.first == "--list" || arguments.first == "-h" || arguments.first == "--help" {
	print("Usage: AtemSimulatorHeadless [\"model name\"]\nModels:")
	for model in SwitcherModel.all { print("  \(model.name)") }
	exit(0)
}
let name = arguments.first ?? "ATEM Mini Extreme ISO G2"
guard let model = SwitcherModel.all.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
	print("No model called \"\(name)\". Run with --list to see the models.")
	exit(1)
}

let web = WebViewer(model: model)
let switcher = Switcher(initialState: model.initialState) {
	simulateSwitcher($0, model: model, onStill: { still in
		web.store(still)
		guard still.clip == nil else { return }  // clips arrive a frame at a time
		print(still.isCleared ? "Cleared media pool slot \(still.slot + 1)" : "Received \"\(still.name)\" in media pool slot \(still.slot + 1)")
	}, onPicture: web.show)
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
} catch {
	print("No browser view: couldn't listen on TCP port \(WebViewer.port): \(error)")
}
print("Press Ctrl-C to stop.")
try switcher.channel.wait().closeFuture.wait()
withExtendedLifetime(advertisement) {}
