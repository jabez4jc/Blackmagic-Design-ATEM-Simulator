// swift-tools-version:5.5
// Vendored copy of the `Atem` library from https://github.com/Dev1an/Swift-Atem at tag 2.0.0-alpha.2 (MIT, see LICENSE.txt).
// Local changes are listed in README.md next to this file.
import PackageDescription

let package = Package(
	name: "Atem",
	products: [.library(name: "Atem", targets: ["Atem"])],
	dependencies: [.package(url: "https://github.com/apple/swift-nio.git", from: "2.32.3")],
	targets: [.target(name: "Atem", dependencies: [.product(name: "NIO", package: "swift-nio")])]
)
