import CoreImage
import Simulation

/// Applies a chroma key to an image through a Core Image colour cube, which holds the keyer's answer for a grid of colours.
extension ChromaKey {
	private static let context = CIContext()
	/// The last few keys' cubes, so unchanged settings cost nothing. Only used while drawing, on the main thread.
	private static var cubes = [ChromaKey: Data]()
	private static let side = 32

	func keyed(_ image: CGImage) -> CGImage? {
		let cube = Self.cubes[self] ?? {
			let side = Self.side
			var values = [Float]()
			values.reserveCapacity(side * side * side * 4)
			for b in 0 ..< side {
				for g in 0 ..< side {
					for r in 0 ..< side {
						let colour = apply(red: Double(r) / Double(side - 1), green: Double(g) / Double(side - 1), blue: Double(b) / Double(side - 1))
						values += [colour.red * colour.alpha, colour.green * colour.alpha, colour.blue * colour.alpha, colour.alpha].map { Float($0) }
					}
				}
			}
			if Self.cubes.count > 8 { Self.cubes.removeAll() }
			let data = values.withUnsafeBytes { Data($0) }
			Self.cubes[self] = data
			return data
		}()
		let input = CIImage(cgImage: image)
		let output = input.applyingFilter("CIColorCubeWithColorSpace", parameters: [
			"inputCubeDimension": Self.side, "inputCubeData": cube, "inputColorSpace": CGColorSpace(name: CGColorSpace.sRGB)!,
		])
		return Self.context.createCGImage(output, from: input.extent)
	}
}
