import AVFoundation
import AppKit
import CoreImage

/// What an input shows instead of its test picture: a camera on this Mac or a video file, looping and muted. The
/// choices last between launches; the latest frame of each is kept for the multiview window and still capture.
@MainActor
final class InputFeeds: ObservableObject {
	enum Choice: Codable, Equatable {
		case camera(id: String, name: String)
		case file(URL)

		var title: String {
			switch self {
			case let .camera(_, name): name
			case let .file(url): url.lastPathComponent
			}
		}
	}

	@Published private(set) var choices: [UInt16: Choice] = {
		guard let data = UserDefaults.standard.data(forKey: "inputFeeds"),
			  let saved = try? JSONDecoder().decode([String: Choice].self, from: data) else { return [:] }
		return Dictionary(uniqueKeysWithValues: saved.compactMap { key, value in UInt16(key).map { ($0, value) } })
	}()
	@Published private(set) var error: String?
	/// The latest frame of each input that has a feed. Not published: the multiview window redraws every frame anyway.
	private(set) var frames = [UInt16: CGImage]()

	private var cameras = [String: CameraFeed]()
	private var files = [UInt16: FileFeed]()

	init() {
		for (input, choice) in choices { start(choice, for: input) }
	}

	/// Cameras on this Mac, built in, external and Continuity.
	static var availableCameras: [AVCaptureDevice] {
		let types: [AVCaptureDevice.DeviceType]
		if #available(macOS 14, *) { types = [.builtInWideAngleCamera, .external, .continuityCamera] } else { types = [.builtInWideAngleCamera, .externalUnknown] }
		return AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: .video, position: .unspecified).devices
	}

	/// Shows `choice` on `input`, or its test picture again for nil.
	func set(_ choice: Choice?, for input: UInt16) {
		stop(input)
		choices[input] = choice
		if let choice { start(choice, for: input) }
		let saved = Dictionary(uniqueKeysWithValues: choices.map { (String($0.key), $0.value) })
		UserDefaults.standard.set(try? JSONEncoder().encode(saved), forKey: "inputFeeds")
	}

	/// Asks for a video file for `input`.
	func chooseFile(for input: UInt16) {
		let panel = NSOpenPanel()
		panel.allowedContentTypes = [.movie]
		if panel.runModal() == .OK, let url = panel.url { set(.file(url), for: input) }
	}

	private func start(_ choice: Choice, for input: UInt16) {
		error = nil
		switch choice {
		case let .camera(id, name):
			if cameras[id] == nil {
				guard let device = AVCaptureDevice(uniqueID: id) else { error = "\(name) isn't connected."; return }
				cameras[id] = CameraFeed(device: device) { [weak self] frame in self?.received(frame, fromCamera: id) } onError: { [weak self] message in self?.error = message }
			}
		case let .file(url):
			files[input] = FileFeed(url: url) { [weak self] frame in self?.frames[input] = frame }
		}
	}

	private func stop(_ input: UInt16) {
		frames[input] = nil
		files[input] = nil
		if case let .camera(id, _) = choices[input], !choices.contains(where: { $0.key != input && $0.value == choices[input] }) {
			cameras[id] = nil
		}
	}

	private func received(_ frame: CGImage, fromCamera id: String) {
		for (input, choice) in choices { if case .camera(id, _) = choice { frames[input] = frame } }
	}
}

/// Frames from a camera, about 25 a second.
private final class CameraFeed: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
	private let session = AVCaptureSession()
	private let queue = DispatchQueue(label: "camera feed")
	private let context = CIContext()
	private let onFrame: @MainActor (CGImage) -> Void
	private var lastFrame = CMTime.zero

	init(device: AVCaptureDevice, onFrame: @escaping @MainActor (CGImage) -> Void, onError: @escaping @MainActor (String) -> Void) {
		self.onFrame = onFrame
		super.init()
		AVCaptureDevice.requestAccess(for: .video) { [self] granted in
			guard granted else {
				Task { @MainActor in onError("Camera access is off. Turn it on in System Settings › Privacy & Security › Camera.") }
				return
			}
			guard let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) else {
				Task { @MainActor in onError("\(device.localizedName) can't be opened.") }
				return
			}
			session.addInput(input)
			let output = AVCaptureVideoDataOutput()
			output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
			output.setSampleBufferDelegate(self, queue: queue)
			if session.canAddOutput(output) { session.addOutput(output) }
			queue.async { [self] in session.startRunning() }
		}
	}

	deinit { session.stopRunning() }

	func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
		let time = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
		guard CMTimeGetSeconds(time - lastFrame) >= 1 / 26, let buffer = CMSampleBufferGetImageBuffer(sampleBuffer),
			  let image = context.createCGImage(CIImage(cvPixelBuffer: buffer), from: CGRect(x: 0, y: 0, width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer)))
		else { return }
		lastFrame = time
		Task { @MainActor [onFrame] in onFrame(image) }
	}
}

/// Frames from a video file, looping, about 25 a second.
@MainActor
private final class FileFeed {
	private let player: AVPlayer
	private let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
	private let context = CIContext()
	private var timer: Timer?
	private var looping: NSObjectProtocol?

	init(url: URL, onFrame: @escaping @MainActor (CGImage) -> Void) {
		let item = AVPlayerItem(url: url)
		item.add(output)
		player = AVPlayer(playerItem: item)
		player.isMuted = true
		looping = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [player] _ in
			player.seek(to: .zero)
			player.play()
		}
		player.play()
		timer = Timer.scheduledTimer(withTimeInterval: 1 / 25, repeats: true) { [output, context] _ in
			let time = output.itemTime(forHostTime: CACurrentMediaTime())
			guard output.hasNewPixelBuffer(forItemTime: time), let buffer = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil),
				  let image = context.createCGImage(CIImage(cvPixelBuffer: buffer), from: CGRect(x: 0, y: 0, width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer)))
			else { return }
			Task { @MainActor in onFrame(image) }
		}
	}

	deinit {
		timer?.invalidate()
		player.pause()
		if let looping { NotificationCenter.default.removeObserver(looping) }
	}
}
