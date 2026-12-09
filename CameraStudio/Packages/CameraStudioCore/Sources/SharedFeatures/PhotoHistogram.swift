import Foundation
import CoreGraphics

actor PhotoHistogram {
    func compute(_ image: CGImage) throws -> [[Double]] {
        try Task.checkCancellation()
        let scale = min(1, 180.0 / Double(max(image.width, image.height)))
        let width = max(1, Int(Double(image.width) * scale)), height = max(1, Int(Double(image.height) * scale))
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let success = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard success else { return [] }
        var counts = Array(repeating: Array(repeating: 0.0, count: 96), count: 3)
        for index in stride(from: 0, to: pixels.count, by: 4) where pixels[index + 3] > 0 {
            for channel in 0..<3 { counts[channel][min(95, Int(pixels[index + channel]) * 96 / Int(pixels[index + 3]))] += 1 }
        }
        try Task.checkCancellation()
        let maximum = max(1, counts.compactMap { $0.max() }.max() ?? 1)
        return counts.map { row in
            row.indices.map { index in
                let before = row[max(0, index - 1)], after = row[min(row.count - 1, index + 1)]
                return (before + 2 * row[index] + after) / (maximum * 4)
            }
        }
    }
}
