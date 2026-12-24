import XCTest
@testable import Musa

/// The blur's arithmetic, against the plain formula.
final class CoverBlurTests: XCTestCase {
    /// Every pixel from every other one, as the definition says.
    private func plain(_ pixels: [SIMD4<Float>], width: Int, height: Int, sigmaX: Double, sigmaY: Double) -> [SIMD4<Double>] {
        func weights(_ sigma: Double) -> [Int: Double] {
            let reach = Int((sigma * 4).rounded(.up))
            var all: [Int: Double] = [:]
            for offset in -reach...reach {
                let distance = Double(offset * offset)
                all[offset] = exp(-distance / (2 * sigma * sigma))
            }
            let total = all.values.reduce(0, +)
            return all.mapValues { $0 / total }
        }
        let across = weights(sigmaX), down = weights(sigmaY)
        var result: [SIMD4<Double>] = []
        for y in 0..<height {
            for x in 0..<width {
                var sum = SIMD4<Double>.zero
                for otherY in 0..<height {
                    for otherX in 0..<width {
                        let weight = (across[otherX - x] ?? 0) * (down[otherY - y] ?? 0)
                        sum += SIMD4<Double>(pixels[otherY * width + otherX]) * weight
                    }
                }
                result.append(sum)
            }
        }
        return result
    }

    func testTheBlurFollowsTheFormula() {
        let width = 19, height = 14
        // In small steps, since the compiler gives up on one long expression.
        var pixels: [SIMD4<Float>] = []
        for index in 0..<(width * height) {
            let red = Float((index * 7) % 256)
            let green = Float((index * 31) % 256)
            let blue = Float((index % 3) * 100)
            pixels.append(SIMD4<Float>(red, green, blue, 255))
        }
        for (sigmaX, sigmaY) in [(2.0, 2.0), (7.9, 7.7), (0.5, 3.0)] {
            let expected = plain(pixels, width: width, height: height, sigmaX: sigmaX, sigmaY: sigmaY)
            let found = CoverBlur.blurred(pixels, width: width, height: height, sigmaX: Float(sigmaX), sigmaY: Float(sigmaY))
            XCTAssertEqual(found.count, expected.count)
            for (a, b) in zip(found, expected) {
                for channel in 0..<4 { XCTAssertEqual(Double(a[channel]), b[channel], accuracy: 0.01) }
            }
        }
        XCTAssertEqual(CoverBlur.blurred(pixels, width: width, height: height, sigmaX: 0, sigmaY: 0), pixels)
    }
}
