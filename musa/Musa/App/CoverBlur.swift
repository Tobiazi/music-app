import Foundation

/// A Gaussian blur of a small picture, worked out on the processor, so it
/// needs no graphics context and works on any thread.
enum CoverBlur {
    /// Blurs premultiplied pixels, alpha included. What's outside the picture
    /// counts as transparent, as in SwiftUI's own blur.
    static func blurred(_ pixels: [SIMD4<Float>], width: Int, height: Int, sigmaX: Float, sigmaY: Float) -> [SIMD4<Float>] {
        let down = blurredDown(pixels, width: width, height: height, weights: weights(sigmaY))
        // Turned on its side, the rows are blurred the same way.
        let across = blurredDown(turned(down, width: width, height: height), width: height, height: width, weights: weights(sigmaX))
        return turned(across, width: height, height: width)
    }

    /// The middle weight first, then the ones to each side. They add up to 1.
    private static func weights(_ sigma: Float) -> [Float] {
        guard sigma > 0 else { return [1] }
        let reach = Int((sigma * 4).rounded(.up))
        let raw = (0...reach).map { exp(-Float($0 * $0) / (2 * sigma * sigma)) }
        let total = raw[0] + 2 * raw.dropFirst().reduce(0, +)
        return raw.map { $0 / total }
    }

    /// Adds whole rows at a time. Going through the neighbours of each pixel
    /// took twice as long.
    private static func blurredDown(_ pixels: [SIMD4<Float>], width: Int, height: Int, weights: [Float]) -> [SIMD4<Float>] {
        var result = [SIMD4<Float>](repeating: .zero, count: pixels.count)
        let reach = weights.count - 1
        pixels.withUnsafeBufferPointer { source in
            result.withUnsafeMutableBufferPointer { result in
                for row in 0..<height {
                    for other in max(row - reach, 0)...min(row + reach, height - 1) {
                        let weight = weights[abs(other - row)]
                        let from = other * width, to = row * width
                        for column in 0..<width { result[to + column] += source[from + column] * weight }
                    }
                }
            }
        }
        return result
    }

    /// Rows become columns.
    private static func turned(_ pixels: [SIMD4<Float>], width: Int, height: Int) -> [SIMD4<Float>] {
        var result: [SIMD4<Float>] = []
        result.reserveCapacity(pixels.count)
        for column in 0..<width {
            for row in 0..<height { result.append(pixels[row * width + column]) }
        }
        return result
    }
}
