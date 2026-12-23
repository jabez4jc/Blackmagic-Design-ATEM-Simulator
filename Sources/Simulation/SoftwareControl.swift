import Foundation
#if os(macOS)
import AppKit
#endif

/// Blackmagic's ATEM Software Control, when it's installed on this computer (Mac or Windows; there is none for Linux).
public enum SoftwareControl {
	/// Where it is, or nil. Looked up once: the control page asks every second.
	public static let url: URL? = {
		#if os(macOS)
		return NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.blackmagic-design.switchers.softwarecontrol")
		#elseif os(Windows)
		let environment = ProcessInfo.processInfo.environment
		return find(in: [environment["ProgramFiles(x86)"] ?? "C:\\Program Files (x86)", environment["ProgramFiles"] ?? "C:\\Program Files"])
		#else
		return nil
		#endif
	}()

	/// The Windows program in the first of these Program Files folders that has it.
	static func find(in programFiles: [String]) -> URL? {
		programFiles.map {
			URL(fileURLWithPath: $0, isDirectory: true)
				.appendingPathComponent("Blackmagic Design/Blackmagic ATEM Switchers/ATEM Software Control/ATEM Software Control.exe")
		}.first { FileManager.default.fileExists(atPath: $0.path) }
	}

	/// Opens it, or brings it forward if it's running. On a Mac it's first pointed at the simulator: it connects only at
	/// launch, to the address it saved last. Where it saves that on Windows isn't known, so there it may need 127.0.0.1 typed in.
	public static func open() throws {
		guard let url else { throw CocoaError(.fileNoSuchFile) }
		#if os(macOS)
		UserDefaults(suiteName: "com.blackmagic-design.ATEM Software Control")?.set("127.0.0.1", forKey: "ipAddress")
		NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
		#elseif os(Windows)
		// Through Explorer rather than directly: a child process would inherit the simulator's sockets and hold port 9910
		// after the simulator closes.
		let process = Process()
		process.executableURL = URL(fileURLWithPath: (ProcessInfo.processInfo.environment["SystemRoot"] ?? "C:\\Windows") + "\\explorer.exe")
		process.arguments = [url.withUnsafeFileSystemRepresentation { String(cString: $0!) }.replacingOccurrences(of: "/", with: "\\")]
		try process.run()
		#endif
	}
}
