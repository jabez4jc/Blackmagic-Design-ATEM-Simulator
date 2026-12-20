import SwiftUI
import Atem
import Simulation

@main
struct AtemSimulatorApp: App {
	@NSApplicationDelegateAdaptor private var delegate: AppDelegate
	@StateObject private var model = SimulatorModel()

	var body: some Scene {
		Window("ATEM Simulator", id: "main") {
			VStack(alignment: .leading, spacing: 12) {
				Picker("Model", selection: Binding(get: { model.switcherModel }, set: model.select)) {
					ForEach(SwitcherModel.all) { switcher in
						Text("\(switcher.name)  (firmware \(switcher.firmware))").tag(switcher)
					}
				}
				Toggle("Simulator", isOn: Binding(get: { model.isOn }, set: model.setPower))
					.toggleStyle(.switch)
				Text(model.isOn ? "Listening on UDP 9910. Connect ATEM Software Control to 127.0.0.1" : "Stopped")
					.font(.caption)
					.foregroundStyle(.secondary)
				if let error = model.error {
					Text(error).font(.caption).foregroundStyle(.red)
				}
				Divider()
				ScrollView {
					VStack(alignment: .leading, spacing: 12) {
						Text("Media pool stills").font(.headline)
						if model.stills.isEmpty {
							Text("Upload a still from ATEM Software Control's Media tab and it will appear here.")
								.font(.caption)
								.foregroundStyle(.secondary)
						}
						LazyVGrid(columns: [GridItem(.adaptive(minimum: 160))], alignment: .leading) {
							ForEach(model.stills.keys.sorted(), id: \.self) { slot in
								let still = model.stills[slot]!
								VStack(alignment: .leading, spacing: 4) {
									Image(nsImage: still.image)
										.resizable()
										.aspectRatio(contentMode: .fit)
										.background(Color.black)
									Text("\(slot + 1): \(still.name)").font(.caption).lineLimit(1)
									Text("\(still.width)×\(still.height)").font(.caption2).foregroundStyle(.secondary)
								}
							}
						}
						Divider()
						Text("Multiview").font(.headline)
						if model.multiviews.isEmpty {
							Text("This model has no multiview.").font(.caption).foregroundStyle(.secondary)
						}
						ForEach(model.multiviews) { multiview in
							MultiviewView(multiview: multiview, sourceNames: model.switcherModel.sourceNames)
						}
					}
					.frame(maxWidth: .infinity, alignment: .topLeading)
				}
			}
			.padding(24)
			.frame(minWidth: 560, minHeight: 600, alignment: .topLeading)
			.onAppear { model.setPower(true) }
		}
		.windowResizability(.contentMinSize)
	}
}

/// One multiview output: its layout and the source in each window, as ATEM Software Control last set them.
struct MultiviewView: View {
	let multiview: Multiview
	let sourceNames: [UInt16: String]

	var body: some View {
		VStack(alignment: .leading, spacing: 6) {
			Text("Multiview \(multiview.id + 1) · \(multiview.layoutName)\(multiview.programPreviewSwapped ? " · program/preview swapped" : "")")
				.font(.subheadline.weight(.medium))
			LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 4), spacing: 4) {
				ForEach(Array(multiview.windows.enumerated()), id: \.offset) { window, source in
					VStack(alignment: .leading, spacing: 2) {
						Text("Window \(window + 1)").font(.caption2).foregroundStyle(.secondary)
						Text(sourceNames[source] ?? "Source \(source)").font(.caption).lineLimit(1)
					}
					.frame(maxWidth: .infinity, alignment: .leading)
					.padding(6)
					.background(RoundedRectangle(cornerRadius: 4).fill(Color.secondary.opacity(0.12)))
				}
			}
		}
	}
}

/// A bare SwiftPM executable has no bundle, so it has to opt into being a regular foreground app.
final class AppDelegate: NSObject, NSApplicationDelegate {
	func applicationDidFinishLaunching(_ notification: Notification) {
		NSApp.setActivationPolicy(.regular)
		NSApp.activate(ignoringOtherApps: true)
	}
	func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@MainActor
final class SimulatorModel: ObservableObject {
	struct ShownStill {
		let name: String
		let width: Int
		let height: Int
		let image: NSImage
	}

	@Published private(set) var isOn = false
	@Published private(set) var error: String?
	@Published private(set) var stills = [UInt16: ShownStill]()
	@Published private(set) var multiviews = [Multiview]()
	@Published private(set) var switcherModel = SwitcherModel.all.first { $0.name == UserDefaults.standard.string(forKey: "model") }
		?? SwitcherModel.all.first { $0.name == SwitcherModel.defaultName }!
	private var switcher: Switcher?

	/// Restarts the simulator so controllers reconnect and receive the new model's initial state.
	func select(_ model: SwitcherModel) {
		switcherModel = model
		UserDefaults.standard.set(model.name, forKey: "model")
		stills.removeAll()
		multiviews.removeAll()
		if isOn {
			setPower(false)
			setPower(true)
		}
	}

	func setPower(_ on: Bool) {
		error = nil
		if on {
			let model = switcherModel
			let switcher = Switcher(initialState: model.initialState) { controllers in
				simulateSwitcher(controllers, model: model, onStill: { still in
					let image = still.nsImage
					Task { @MainActor in
						self.stills[still.slot] = ShownStill(name: still.name, width: still.width, height: still.height, image: image)
					}
				}, onMultiview: { multiviews in
					Task { @MainActor in self.multiviews = multiviews }
				})
			}
			self.switcher = switcher
			isOn = true
			switcher.channel.whenFailure { error in
				Task { @MainActor in
					self.error = "\(error)"
					self.switcher = nil
					self.isOn = false
				}
			}
		} else {
			switcher?.channel.whenSuccess { $0.close(promise: nil) }
			switcher = nil
			isOn = false
		}
	}
}

extension Still {
	var nsImage: NSImage {
		guard let provider = CGDataProvider(data: rgba as CFData),
			  let image = CGImage(
				width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
				space: CGColorSpace(name: CGColorSpace.sRGB)!,
				bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
				provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
			  )
		else { return NSImage() }
		return NSImage(cgImage: image, size: NSSize(width: width, height: height))
	}
}
