// swift-tools-version:5.9
import PackageDescription

let package = Package(
	name: "AtemSimulator",
	platforms: [.macOS(.v13)],
	dependencies: [
		// Swift-Atem 2.0.0-alpha.2 (the only release with media pool support) with alignment fixes; see Vendor/Swift-Atem/README.md.
		.package(path: "Vendor/Swift-Atem"),
	],
	targets: [
		.target(
			name: "Simulation",
			dependencies: [.product(name: "Atem", package: "Swift-Atem")],
			resources: [.copy("Recordings")]
		),
		.executableTarget(name: "AtemSimulator", dependencies: ["Simulation", .product(name: "Atem", package: "Swift-Atem")]),
		// A plain executable rather than a test target: `swift test` needs Xcode's test frameworks, `swift run SimulatorCheck` doesn't.
		.executableTarget(name: "SimulatorCheck", dependencies: ["Simulation", .product(name: "Atem", package: "Swift-Atem")]),
	]
)
