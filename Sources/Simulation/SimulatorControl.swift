import Foundation
import Atem
import NIOCore
import NIOHTTP1

/// Runs the simulator for a browser control page, where there's no app window (Windows, Linux, a Mac terminal): powers
/// the switcher on and off, picks its model, and keeps video or image files dropped on the page for inputs. The
/// settings are saved, so the next start comes back the same.
///
/// Changes are only taken from this computer, unless the page allows other computers, and only from the page itself:
/// each needs the `X-ATEM-Simulator` header (which a page on another site can't send without asking first, and this
/// server never agrees) and a Host header naming this computer (against DNS rebinding).
public final class SimulatorControl {
	public struct Settings: Codable, Equatable {
		public var model = "ATEM Mini Extreme ISO G2"
		public var on = true
		/// Input numbers (as strings, for JSON) to video or image files.
		public var inputs = [String: String]()
		public var allowOtherComputers = false
	}

	/// The extensions the page can play, so the files inputs can have.
	static let playable: Set<String> = ["mp4", "m4v", "mov", "webm", "png", "jpg", "jpeg", "gif", "webp", "bmp"]

	public let web: WebViewer
	private let folder: URL
	private var settingsFile: URL { folder.appending(path: "Control.json") }
	private var inputsFolder: URL { folder.appending(path: "Inputs", directoryHint: .isDirectory) }
	private let lock = NSLock()
	private var settings: Settings
	private var error: String?
	private var busy = false
	/// Whether the switcher is running; `switcher` itself is only touched on `queue`.
	private var running = false
	/// Power and model changes wait for the socket to close, so they run here, never on a network thread.
	private let queue = DispatchQueue(label: "SimulatorControl")
	private var switcher: Switcher?
	private var advertisement: Advertisement?

	/// - Parameter folder: where the settings, input files, startup states and macros are kept.
	public init(folder: URL = StartupState.defaultFolder.deletingLastPathComponent()) {
		self.folder = folder
		let saved = (try? Data(contentsOf: folder.appending(path: "Control.json"))).flatMap { try? JSONDecoder().decode(Settings.self, from: $0) }
		settings = saved ?? Settings()
		if SwitcherModel.named(settings.model) == nil { settings.model = Settings().model }
		web = WebViewer(model: SwitcherModel.named(settings.model)!)
		web.control = self
	}

	public var current: Settings { lock.withLock { settings } }
	public var lastError: String? { lock.withLock { error } }

	/// Changes the settings (from the command line, before `start`), and saves them.
	public func change(_ edit: (inout Settings) -> Void) {
		lock.withLock {
			edit(&settings)
			save()
		}
	}

	/// Applies the settings: powers on if they say so. Returns once done.
	public func start() {
		queue.sync { apply() }
	}

	/// Powers off. Returns once the switcher's port is free.
	public func stop() {
		queue.sync {
			lock.withLock { settings.on = false }
			apply()
		}
	}

	// MARK: Power

	/// Brings the switcher in line with the settings. On `queue`.
	private func apply() {
		let (wanted, model, inputs) = lock.withLock { (settings.on, SwitcherModel.named(settings.model)!, settings.inputs) }
		if let switcher, !wanted || web.modelName != model.name {
			try? switcher.close().wait()
			self.switcher = nil
			advertisement = nil
			lock.withLock { running = false }
			print("Switched off.")
		}
		web.setInputs(Dictionary(uniqueKeysWithValues: inputs.compactMap { input, path in
			UInt16(input).map { ($0, URL(fileURLWithPath: path)) }
		}))
		guard wanted, switcher == nil else { return }
		web.reset(model: model)
		let web = web
		let grey = Data(Array([[UInt8]](repeating: [128, 128, 128, 255], count: model.frameSize.width * model.frameSize.height).joined()))
		let switcher = Switcher(initialState: model.initialState) { [folder] in
			simulateSwitcher($0, model: model, startupStates: folder.appending(path: "Startup State", directoryHint: .isDirectory),
			                 savedMacros: folder.appending(path: "Macros", directoryHint: .isDirectory), onStill: { still in
				web.store(still)
				guard still.clip == nil else { return }  // clips arrive a frame at a time
				print(still.isCleared ? "Cleared media pool slot \(still.slot + 1)" : "Received \"\(still.name)\" in media pool slot \(still.slot + 1)")
			}, onPicture: web.show, captureProgram: { done in
				web.capture { done($0 ?? grey) }  // mid grey with no browser page open
			}, sampleColour: { fill, box, done in
				web.sample(fill, in: box) { if let colour = $0 { done(colour.red, colour.green, colour.blue) } }
			})
		}
		do {
			try switcher.started.wait()
		} catch {
			let message = "Couldn't start on UDP port 9910: \(error). Is another simulator or switcher app using it?"
			print(message)
			lock.withLock {
				self.error = message
				settings.on = false
			}
			return
		}
		self.switcher = switcher
		lock.withLock {
			error = nil
			running = true
		}
		advertisement = try? Advertisement(model: model, uniqueID: Advertisement.uniqueID(install: ProcessInfo.processInfo.hostName, model: model))
		print("Simulating \(model.name) (firmware \(model.firmware)) on UDP port 9910.")
	}

	/// Changes the settings and applies them on `queue`, while the page shows it's busy.
	private func update(_ edit: (inout Settings) -> Void) {
		lock.withLock {
			edit(&settings)
			save()
			busy = true
		}
		queue.async {
			self.apply()
			self.lock.withLock { self.busy = false }
		}
	}

	/// Under `lock`.
	private func save() {
		try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
		let encoder = JSONEncoder()
		encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
		try? encoder.encode(settings).write(to: settingsFile, options: .atomic)
	}

	// MARK: Requests

	/// Where a request's body goes, decided from its head before the body arrives: input files go straight to disk.
	func receive(_ head: HTTPRequestHead, peer: String?) -> WebViewer.Body {
		let parts = Self.parts(head.uri)
		guard head.method == .POST, parts.count == 3, parts[1] == "input" else { return .memory }
		if let refusal = refusal(head, peer: peer) { return .refused(refusal) }
		guard UInt16(parts[2]).map({ (1 ... 999).contains($0) }) == true, Self.fileName(head) != nil else {
			return .refused(Self.text(.badRequest, "Inputs take a video or image file: \(Self.playable.sorted().joined(separator: ", "))."))
		}
		try? FileManager.default.createDirectory(at: inputsFolder, withIntermediateDirectories: true)
		return .file(inputsFolder.appending(path: ".upload-\(parts[2])-\(UUID().uuidString)"))
	}

	/// Answers `/api/…`. `file` is where `receive` put the body.
	func respond(to head: HTTPRequestHead, body: [UInt8], peer: String?, file: URL?) -> WebViewer.Response {
		let parts = Self.parts(head.uri)
		if head.method == .GET, parts == ["api", "state"] { return state(for: peer) }
		guard head.method == .POST else { return Self.text(.methodNotAllowed, "Not allowed") }
		if let refusal = refusal(head, peer: peer, changingAccess: parts == ["api", "access"]) {
			if let file { try? FileManager.default.removeItem(at: file) }
			return refusal
		}
		let json = (try? JSONSerialization.jsonObject(with: Data(body))) as? [String: Any] ?? [:]
		switch parts.dropFirst().first {
		case "power":
			guard let on = json["on"] as? Bool else { break }
			update { $0.on = on }
		case "model":
			guard let name = json["model"] as? String, let model = SwitcherModel.named(name) else { break }
			update {
				$0.model = model.name
				$0.on = true
			}
		case "access":
			guard let allow = json["allow"] as? Bool else { break }
			update { $0.allowOtherComputers = allow }
		case "software-control":
			// Never for other computers, even allowed ones: it starts a program on this one's screen.
			guard Self.isThisComputer(peer) else { return Self.text(.forbidden, "Only this computer can open its ATEM Software Control.") }
			do { try SoftwareControl.open() } catch {
				return Self.text(.internalServerError, "ATEM Software Control couldn't be opened: \(error.localizedDescription)")
			}
		case "input" where parts.count == 4 && parts[3] == "clear":
			guard let input = UInt16(parts[2]) else { break }
			let old = lock.withLock { settings.inputs["\(input)"] }
			update { $0.inputs["\(input)"] = nil }
			if let old { removeIfKept(old) }
		case "input" where parts.count == 3:
			guard let input = UInt16(parts[2]), let file, let name = Self.fileName(head) else { break }
			let kept = inputsFolder.appending(path: "\(input) \(name)")
			let old = lock.withLock { settings.inputs["\(input)"] }
			if let old, old != kept.path { removeIfKept(old) }
			try? FileManager.default.removeItem(at: kept)
			do { try FileManager.default.moveItem(at: file, to: kept) } catch {
				try? FileManager.default.removeItem(at: file)
				return Self.text(.internalServerError, "The file couldn't be kept: \(error)")
			}
			update { $0.inputs["\(input)"] = kept.path }
			print("Input \(input): \(name)")
		default:
			return Self.text(.notFound, "Not found")
		}
		return WebViewer.Response(status: .noContent, type: "text/plain", body: [])
	}

	/// Deletes an input's file if the page put it in the inputs folder (not if it came from the command line).
	private func removeIfKept(_ path: String) {
		if URL(fileURLWithPath: path).deletingLastPathComponent().standardizedFileURL.path == inputsFolder.standardizedFileURL.path {
			try? FileManager.default.removeItem(atPath: path)
		}
	}

	/// Why a change isn't taken, or nil when it is.
	private func refusal(_ head: HTTPRequestHead, peer: String?, changingAccess: Bool = false) -> WebViewer.Response? {
		guard head.headers.first(name: "X-ATEM-Simulator") != nil, let host = head.headers.first(name: "Host"), Self.namesThisComputer(host) else {
			return Self.text(.forbidden, "Changes are only taken from the simulator's own page.")
		}
		let local = Self.isThisComputer(peer)
		guard local || (!changingAccess && current.allowOtherComputers) else {
			return Self.text(.forbidden, changingAccess
				? "Only this computer can allow other computers."
				: "The simulator only takes changes from the computer it runs on. Allow other computers there.")
		}
		return nil
	}

	private func state(for peer: String?) -> WebViewer.Response {
		let (settings, error, busy, on) = lock.withLock { (self.settings, self.error, self.busy, self.running) }
		let names = web.sourceNames
		let inputs: [[String: Any]] = names.keys.filter { (1 ... 999).contains($0) }.sorted().map { input in
			var entry: [String: Any] = ["id": Int(input), "name": names[input]!]
			if let path = settings.inputs["\(input)"] {
				var name = URL(fileURLWithPath: path).lastPathComponent
				if name.hasPrefix("\(input) ") { name.removeFirst("\(input) ".count) }
				entry["file"] = name
			}
			return entry
		}
		var object: [String: Any] = [
			"on": on, "busy": busy, "model": settings.model, "models": SwitcherModel.all.map(\.name),
			"inputs": inputs, "addresses": Self.addresses(), "port": WebViewer.port,
			"allowOtherComputers": settings.allowOtherComputers, "thisComputer": Self.isThisComputer(peer),
			"softwareControl": SoftwareControl.url != nil && Self.isThisComputer(peer),
		]
		if let error { object["error"] = error }
		if let model = SwitcherModel.all.first(where: { $0.name == settings.model }) {
			object["inputConnectors"] = model.inputConnectors
			object["photo"] = model.photo?.absoluteString
			object["portsDrawing"] = model.portsDrawing?.absoluteString
		}
		let body = (try? JSONSerialization.data(withJSONObject: object)).map { [UInt8]($0) } ?? []
		return WebViewer.Response(status: .ok, type: "application/json", body: body)
	}

	// MARK: Helpers

	static func parts(_ uri: String) -> [String] {
		uri.split(separator: "?").first.map { $0.split(separator: "/").map(String.init) } ?? []
	}

	static func text(_ status: HTTPResponseStatus, _ message: String) -> WebViewer.Response {
		WebViewer.Response(status: status, type: "text/plain; charset=utf-8", body: Array(message.utf8))
	}

	/// The file name an input upload gives (`X-File-Name`, percent-encoded), made safe to keep: no folders, and one of
	/// the extensions the page plays.
	static func fileName(_ head: HTTPRequestHead) -> String? {
		guard let raw = head.headers.first(name: "X-File-Name"), let decoded = raw.removingPercentEncoding else { return nil }
		let name = decoded.split(whereSeparator: { "/\\:".contains($0) }).last.map(String.init)?
			.filter { !$0.isNewline && $0.asciiValue.map { $0 >= 32 } != false && !"<>\"|?*".contains($0) }
			.trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: ".")))
		guard let name, !name.isEmpty, name.count <= 200, playable.contains(URL(fileURLWithPath: name).pathExtension.lowercased()) else { return nil }
		return name
	}

	/// This computer's IPv4 addresses on its networks.
	public static func addresses() -> [String] {
		let devices = (try? System.enumerateDevices()) ?? []
		let addresses = devices.compactMap { device -> String? in
			guard case .v4 = device.address, let ip = device.address?.ipAddress, !ip.hasPrefix("127."), !ip.hasPrefix("169.254.") else { return nil }
			return ip
		}
		return Array(Set(addresses)).sorted()
	}

	static func isThisComputer(_ peer: String?) -> Bool {
		guard let peer else { return false }
		return peer.hasPrefix("127.") || peer == "::1" || addresses().contains(peer)
	}

	/// Whether a Host header names this computer: localhost, a loopback or own address, or its name.
	static func namesThisComputer(_ host: String) -> Bool {
		var name = host.lowercased()
		if name.hasPrefix("[") { name = String(name.dropFirst().prefix { $0 != "]" }) }
		else if let colon = name.lastIndex(of: ":") { name = String(name[..<colon]) }
		let hostName = ProcessInfo.processInfo.hostName.lowercased()
		return name == "localhost" || name == "::1" || name.hasPrefix("127.") || addresses().contains(name)
			|| name == hostName || name == hostName.split(separator: ".").first.map(String.init)
	}
}

extension SwitcherModel {
	/// The model with this name, ignoring case.
	public static func named(_ name: String) -> SwitcherModel? {
		all.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
	}
}
