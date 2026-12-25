// swift-tools-version:5.9
import PackageDescription
import Foundation

let packageDirectory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().path

let package = Package(
	name: "AtemSimulator",
	platforms: [.macOS(.v13)],
	dependencies: [
		// Swift-Atem 2.0.0-alpha.2 (the only release with media pool support) with alignment fixes; see Vendor/Swift-Atem/README.md.
		.package(path: "Vendor/Swift-Atem"),
		// Already used by Swift-Atem; the simulator schedules transition frames on the switcher's event loop.
		.package(url: "https://github.com/apple/swift-nio.git", from: "2.32.3"),
	],
	targets: [
		.target(
			name: "Simulation",
			dependencies: [.product(name: "Atem", package: "Swift-Atem"), .product(name: "NIOCore", package: "swift-nio"), .product(name: "NIOPosix", package: "swift-nio"),
			               .product(name: "NIOHTTP1", package: "swift-nio")],
			// Web: the browser viewer's page and drawing code, served by WebViewer.
			resources: [.copy("Recordings"), .copy("Web")]
		),
		// The simulator without a window, for Windows and Linux (and macOS): ATEM Software Control connects to it by IP address.
		.executableTarget(name: "AtemSimulatorHeadless", dependencies: ["Simulation", .product(name: "Atem", package: "Swift-Atem")]),
		// Info.plist is linked into the executable, since `swift run` has no app bundle: macOS needs its camera usage description.
		.executableTarget(
			name: "AtemSimulator",
			dependencies: ["Simulation", .product(name: "Atem", package: "Swift-Atem")],
			exclude: ["Info.plist"],
			linkerSettings: [.unsafeFlags(["-Xlinker", "-sectcreate", "-Xlinker", "__TEXT", "-Xlinker", "__info_plist", "-Xlinker", packageDirectory + "/Sources/AtemSimulator/Info.plist"])]
		),
		// A plain executable rather than a test target: `swift test` needs Xcode's test frameworks, `swift run SimulatorCheck` doesn't.
		.executableTarget(name: "SimulatorCheck", dependencies: ["Simulation", .product(name: "Atem", package: "Swift-Atem"),
		                                                     .product(name: "NIOHTTP1", package: "swift-nio"),
		                                                     .product(name: "NIOPosix", package: "swift-nio")]),
	]
)

// The app is SwiftUI and AppKit, so it only builds on macOS.
#if !os(macOS)
package.targets.removeAll { $0.name == "AtemSimulator" }
#endif
