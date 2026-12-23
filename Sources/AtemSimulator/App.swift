import Combine
import SwiftUI
import Atem
import Simulation

@main
struct AtemSimulatorApp: App {
	@NSApplicationDelegateAdaptor private var delegate: AppDelegate
	@StateObject private var model = SimulatorModel()
	@State private var fitter = WindowFitter()

	var body: some Scene {
		Window("ATEM Simulator", id: "main") {
			VStack(alignment: .leading, spacing: 12) {
				Picker("Model", selection: Binding(get: { model.switcherModel }, set: model.select)) {
					ForEach(SwitcherModel.all) { switcher in
						Text("\(switcher.name)  (firmware \(switcher.firmware))").tag(switcher)
					}
				}
				PhotoView(model: model.switcherModel)
				Toggle("Simulator", isOn: Binding(get: { model.isOn }, set: model.setPower))
					.toggleStyle(.switch)
				Text(model.isOn ? "Listening on UDP 9910 and advertised on the local network. Connect ATEM Software Control to 127.0.0.1 or pick it from the switchers on the network." : "Stopped")
					.font(.caption)
					.foregroundStyle(.secondary)
				if model.isOn, SoftwareControl.url != nil {
					Button("Open ATEM Software Control") { try? SoftwareControl.open() }
						.help("Opens ATEM Software Control on this Mac, connecting to the simulator at 127.0.0.1")
				}
				if model.isOn { AddressesView() }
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
						InputsView(feeds: model.feeds, picture: model.picture)
						Divider()
						HStack {
							Text("Multiview").font(.headline)
							Spacer()
							OutputButtons(picture: model.picture)
						}
						if model.picture.multiviews.isEmpty {
							Text("This model has no multiview.").font(.caption).foregroundStyle(.secondary)
						}
						ForEach(model.picture.multiviews) { multiview in
							MultiviewView(multiview: multiview, sourceNames: model.switcherModel.sourceNames)
						}
					}
					.frame(maxWidth: .infinity, alignment: .topLeading)
					.background(HeightReader { fitter.content = $0 })
				}
				.background(HeightReader { fitter.viewport = $0 })
			}
			.padding(24)
			.frame(minWidth: 560, minHeight: 440, alignment: .topLeading)
			.background(WindowFinder { fitter.window = $0 })
			.onAppear { model.setPower(true) }
		}
		.windowResizability(.contentMinSize)

		WindowGroup("Multiview", id: "multiview", for: Int.self) { $index in
			MultiviewWindow(model: model, index: index ?? 0)
		}
		.defaultSize(width: 960, height: 540)

		Window("Ports and Buttons", id: "ports") {
			WebPicture(url: model.switcherModel.portsDrawing, what: "drawing of the \(model.switcherModel.name)'s ports")
				.navigationTitle("\(model.switcherModel.name): Ports and Buttons")
		}
		.defaultSize(width: 680, height: 800)

		Window("Program", id: "program") {
			OutputWindow(model: model, source: 10010, title: "Program")
		}
		.defaultSize(width: 960, height: 540)

		Window("Preview", id: "preview") {
			OutputWindow(model: model, source: 10011, title: "Preview")
		}
		.defaultSize(width: 960, height: 540)

		WindowGroup("Aux", id: "aux", for: Int.self) { $aux in
			let aux = aux ?? 0
			OutputWindow(model: model, source: UInt16(8001 + aux), title: model.picture.auxName(aux))
		}
		.defaultSize(width: 960, height: 540)
	}
}

/// Blackmagic Design's photo of the switcher and its video inputs. The same height for every model and while loading, so the
/// window's layout doesn't jump.
struct PhotoView: View {
	let model: SwitcherModel
	@Environment(\.openWindow) private var openWindow

	var body: some View {
		WebPicture(url: model.photo, what: "photo of the \(model.name)").frame(height: 140)
		HStack {
			Text("Video inputs: \(model.inputConnectors)").font(.caption).foregroundStyle(.secondary)
			Spacer()
			if model.portsDrawing != nil {
				Button("Ports and Buttons") { openWindow(id: "ports") }
					.help("Opens a labelled drawing of the switcher's connectors and buttons")
			}
		}
	}
}

/// A picture on Blackmagic Design's website, on white as they are drawn for, or why there is none.
struct WebPicture: View {
	let url: URL?
	let what: String

	var body: some View {
		Group {
			if let url {
				AsyncImage(url: url) { phase in
					if let image = phase.image {
						image.resizable().aspectRatio(contentMode: .fit).accessibilityLabel(what)
					} else if phase.error != nil {
						note("The \(what) couldn't be loaded from blackmagicdesign.com.")
					} else {
						ProgressView().controlSize(.small)
					}
				}
				.id(url)
			} else {
				note("Blackmagic Design's website has no \(what).")
			}
		}
		.padding(8)
		.frame(maxWidth: .infinity, maxHeight: .infinity)
		.background(RoundedRectangle(cornerRadius: 8).fill(url == nil ? Color.secondary.opacity(0.12) : .white))
	}

	private func note(_ text: String) -> some View { Text(text).font(.caption).foregroundStyle(.gray) }
}

/// The Mac's network addresses, which other computers connect to; checked every few seconds, as networks change.
struct AddressesView: View {
	var body: some View {
		TimelineView(.periodic(from: .now, by: 5)) { _ in
			let addresses = Self.addresses()
			if addresses.isEmpty {
				Text("Not on a network: only apps on this Mac can connect.").font(.caption).foregroundStyle(.secondary)
			}
			ForEach(addresses, id: \.address) { entry in
				HStack {
					Text("IP address").foregroundStyle(.secondary)
					Text(entry.address).font(.body.monospacedDigit()).textSelection(.enabled)
					Text(entry.interface).font(.caption).foregroundStyle(.secondary)
					Button {
						NSPasteboard.general.clearContents()
						NSPasteboard.general.setString(entry.address, forType: .string)
					} label: { Label("Copy", systemImage: "doc.on.doc") }
						.controlSize(.small)
				}
			}
			// Any device on the network can open the same address.
			let browser = "http://\(addresses.first?.address ?? "127.0.0.1"):\(WebViewer.port)"
			Link("Multiview, program, preview and auxes in a browser: \(browser)", destination: URL(string: browser)!).font(.caption)
		}
	}

	/// IPv4 addresses of the interfaces that are up, leaving out loopback and link-local ones.
	static func addresses() -> [(interface: String, address: String)] {
		var list: UnsafeMutablePointer<ifaddrs>?
		guard getifaddrs(&list) == 0 else { return [] }
		defer { freeifaddrs(list) }
		var found = [(interface: String, address: String)]()
		for entry in sequence(first: list!, next: { $0.pointee.ifa_next }) {
			let flags = Int32(entry.pointee.ifa_flags)
			guard let socket = entry.pointee.ifa_addr, socket.pointee.sa_family == UInt8(AF_INET),
			      flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0 else { continue }
			var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
			guard getnameinfo(socket, socklen_t(socket.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
			let address = String(cString: host)
			if !address.hasPrefix("169.254.") { found.append((String(cString: entry.pointee.ifa_name), address)) }
		}
		return found
	}
}

/// Grows or shrinks the main window so its scrolling content shows in full, up to the screen's height, whenever
/// the content changes (another model, stills arriving). Only changes in content resize it, so a size the user drags stays.
@MainActor
final class WindowFitter {
	weak var window: NSWindow? {
		didSet { DispatchQueue.main.async { self.fit() } }
	}
	var viewport: CGFloat = 0
	var content: CGFloat = 0 {
		didSet { if abs(content - oldValue) > 1 { DispatchQueue.main.async { self.fit() } } }
	}

	private func fit() {
		guard let window, let screen = window.screen?.visibleFrame, viewport > 0 else { return }
		var frame = window.frame
		let height = min(max(frame.height + content - viewport, window.minSize.height), screen.height)
		frame.origin.y = max(frame.maxY - height, screen.minY)
		frame.size.height = height
		if frame.maxY > screen.maxY { frame.origin.y = screen.maxY - height }
		window.setFrame(frame, display: true, animate: true)
	}
}

/// Hands over the window a view is in.
struct WindowFinder: NSViewRepresentable {
	let found: (NSWindow) -> Void
	func makeNSView(context: Context) -> NSView {
		let view = NSView()
		DispatchQueue.main.async { if let window = view.window { found(window) } }
		return view
	}
	func updateNSView(_ view: NSView, context: Context) {}
}

/// Reports the height of the view it's the background of, now and whenever it changes.
struct HeightReader: View {
	let changed: (CGFloat) -> Void
	var body: some View {
		GeometryReader { geometry in
			Color.clear
				.onAppear { changed(geometry.size.height) }
				.onChange(of: geometry.size.height) { changed($0) }
		}
	}
}

struct OutputButtons: View {
	let picture: SwitcherPicture
	@Environment(\.openWindow) private var openWindow

	var body: some View {
		let auxes = picture.aux.keys.sorted()
		if auxes.count == 1 {
			Button("Aux View") { openWindow(id: "aux", value: auxes[0]) }
		} else if auxes.count > 1 {
			Menu("Aux View") {
				ForEach(auxes, id: \.self) { aux in
					Button(picture.auxName(aux)) { openWindow(id: "aux", value: aux) }
				}
			}
			.fixedSize()
		}
		Button("Preview View") { openWindow(id: "preview") }
		Button("Program View") { openWindow(id: "program") }
	}
}

extension SwitcherPicture {
	/// The aux output's name as the switcher reports it, such as "Output 1".
	func auxName(_ aux: Int) -> String {
		guard let names = names[UInt16(8001 + aux)] else { return "Aux \(aux + 1)" }
		return names.long.isEmpty ? names.short : names.long
	}
}

/// One multiview output: its layout and the source in each window, as ATEM Software Control last set them.
struct MultiviewView: View {
	let multiview: Multiview
	let sourceNames: [UInt16: String]
	@Environment(\.openWindow) private var openWindow

	var body: some View {
		VStack(alignment: .leading, spacing: 6) {
			HStack {
				Text("Multiview \(multiview.id + 1) · \(multiview.layoutName)\(multiview.programPreviewSwapped ? " · program/preview swapped" : "")")
					.font(.subheadline.weight(.medium))
				Spacer()
				Button("Open Multiview \(multiview.id + 1)") { openWindow(id: "multiview", value: multiview.id) }
			}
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

/// What each video input shows: its test picture, a camera on this Mac, or a video file.
struct InputsView: View {
	@ObservedObject var feeds: InputFeeds
	let picture: SwitcherPicture

	var body: some View {
		VStack(alignment: .leading, spacing: 6) {
			Text("Inputs").font(.headline)
			Text("Each input shows a moving test picture, or a camera on this Mac or a looping video file, in the multiview window and still captures.")
				.font(.caption)
				.foregroundStyle(.secondary)
			if let error = feeds.error { Text(error).font(.caption).foregroundStyle(.red) }
			let inputs = picture.names.keys.filter { (1 ... 999).contains($0) }.sorted()
			LazyVGrid(columns: [GridItem(.adaptive(minimum: 240), alignment: .leading)], alignment: .leading, spacing: 4) {
				ForEach(inputs, id: \.self) { input in
					HStack {
						Text(picture.names[input]?.long ?? "Input \(input)").frame(width: 90, alignment: .leading).lineLimit(1)
						Menu(feeds.choices[input]?.title ?? "Test picture") {
							Button("Test picture") { feeds.set(nil, for: input) }
							Divider()
							ForEach(InputFeeds.availableCameras, id: \.uniqueID) { camera in
								Button(camera.localizedName) { feeds.set(.camera(id: camera.uniqueID, name: camera.localizedName), for: input) }
							}
							Divider()
							Button("Video File…") { feeds.chooseFile(for: input) }
						}
						.frame(maxWidth: 150)
					}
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
	/// Uploaded clip frames, by clip and frame.
	@Published private(set) var clips = [Int: [UInt16: NSImage]]()
	/// Cameras and video files shown on inputs instead of test pictures.
	let feeds = InputFeeds()
	/// What the switcher shows now, for the multiview windows.
	@Published private(set) var picture = SwitcherPicture()
	@Published private(set) var switcherModel = SwitcherModel.all.first { $0.name == UserDefaults.standard.string(forKey: "model") }
		?? SwitcherModel.all.first { $0.name == SwitcherModel.defaultName }!
	private var switcher: Switcher?
	private var advertisement: Advertisement?
	private var web: WebViewer?
	/// Keeps the browser view's input files in step with the inputs' choices.
	private var feedsWatch: AnyCancellable?
	/// Random per install, so each model gets a stable `unique id` that differs from other copies of the simulator.
	private let installID: String = {
		if let id = UserDefaults.standard.string(forKey: "installID") { return id }
		let id = UUID().uuidString
		UserDefaults.standard.set(id, forKey: "installID")
		return id
	}()

	/// Restarts the simulator so controllers reconnect and receive the new model's initial state.
	func select(_ model: SwitcherModel) {
		switcherModel = model
		UserDefaults.standard.set(model.name, forKey: "model")
		stills.removeAll()
		clips.removeAll()
		picture = SwitcherPicture()
		if isOn {
			setPower(false)
			setPower(true)
		}
	}

	/// Program as the multiview window draws it, as RGBA at the model's frame size, for still capture.
	func renderProgram() -> Data {
		let (width, height) = switcherModel.frameSize
		let painter = MultiviewPainter(picture: picture, stills: stills, time: Date().timeIntervalSinceReferenceDate, frames: feeds.frames, clips: clips)
		let renderer = ImageRenderer(content: Canvas { context, size in painter.paintProgram(in: &context, size: size) }
			.frame(width: CGFloat(width), height: CGFloat(height)))
		renderer.scale = 1
		var data = Data(count: width * height * 4)
		guard let image = renderer.cgImage else { return data }
		data.withUnsafeMutableBytes { buffer in
			CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
			          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?
				.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
		}
		return data
	}

	func setPower(_ on: Bool) {
		error = nil
		if on {
			let model = switcherModel
			// The outputs in a web browser, on TCP 9910; the simulator works without it.
			let web = WebViewer(model: model)
			// Video files show in the browser too; cameras only exist on this Mac, so the browser shows their test pictures.
			feedsWatch = feeds.$choices.sink { [weak web] choices in
				web?.setInputs(choices.compactMapValues { if case let .file(url) = $0 { url } else { nil } })
			}
			do { try web.start(); self.web = web } catch { self.error = "No browser view: couldn't listen on TCP port \(WebViewer.port): \(error)" }
			let switcher = Switcher(initialState: model.initialState) { controllers in
				simulateSwitcher(controllers, model: model, onStill: { still in
					web.store(still)
					let image = still.isCleared ? nil : still.nsImage
					Task { @MainActor in
						if let clip = still.clip {
							if let image { self.clips[clip, default: [:]][still.slot] = image } else { self.clips[clip] = nil }
						} else {
							self.stills[still.slot] = image.map { ShownStill(name: still.name, width: still.width, height: still.height, image: $0) }
						}
					}
				}, onPicture: { picture in
					web.show(picture)
					Task { @MainActor in self.picture = picture }
				}, captureProgram: { done in
					Task { @MainActor in done(self.renderProgram()) }
				}, sampleColour: { fill, box, done in
					Task { @MainActor in
						let painter = MultiviewPainter(picture: self.picture, stills: self.stills, time: Date().timeIntervalSinceReferenceDate, frames: self.feeds.frames, clips: self.clips)
						if let colour = painter.averageColour(of: fill, in: box) { done(colour.red, colour.green, colour.blue) }
					}
				})
			}
			self.switcher = switcher
			isOn = true
			do {
				advertisement = try Advertisement(model: model, uniqueID: Advertisement.uniqueID(install: installID, model: model))
			} catch {
				self.error = "\(error)" // the simulator still works by IP address
			}
			switcher.started.whenFailure { error in
				Task { @MainActor in
					self.error = "\(error)"
					self.switcher = nil
					self.advertisement = nil
					self.web?.stop()
					self.web = nil
					self.isOn = false
				}
			}
		} else {
			// Wait until the socket is closed, so that a restart can bind UDP 9910 again.
			try? switcher?.close().wait()
			web?.stop()
			web = nil
			switcher = nil
			advertisement = nil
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
