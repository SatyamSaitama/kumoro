import CoreGraphics
import CoreVideo
import Foundation

/// One captured frame's pixels, read in place (no copy) while it's being processed. Positions are relative to the
/// frame (0…1, top-left origin), so a skill works the same at any capture size.
struct KumoroFrame {
    let width: Int
    let height: Int
    let bytesPerRow: Int
    let base: UnsafeRawPointer
    /// Byte order: BGRA (screen capture) or RGBA (images in tests).
    let bgra: Bool

    /// Brightness 0…255 at a pixel.
    @inline(__always) func luma(_ x: Int, _ y: Int) -> Int {
        let p = base.advanced(by: min(max(0, y), height - 1) * bytesPerRow + min(max(0, x), width - 1) * 4)
            .assumingMemoryBound(to: UInt8.self)
        let r = Int(bgra ? p[2] : p[0]), g = Int(p[1]), b = Int(bgra ? p[0] : p[2])
        return (r * 3 + g * 6 + b) / 10
    }

    /// Red, green and blue (0…255) at a pixel.
    @inline(__always) func rgb(_ x: Int, _ y: Int) -> (Int, Int, Int) {
        let p = base.advanced(by: min(max(0, y), height - 1) * bytesPerRow + min(max(0, x), width - 1) * 4)
            .assumingMemoryBound(to: UInt8.self)
        return (Int(bgra ? p[2] : p[0]), Int(p[1]), Int(bgra ? p[0] : p[2]))
    }

    /// Mean brightness of a relative rectangle, sampling every `step` pixels.
    func meanLuma(x0: Double, x1: Double, y0: Double, y1: Double, step: Int = 2) -> Double {
        let ax = Int(x0 * Double(width)), bx = max(ax + 1, Int(x1 * Double(width)))
        let ay = Int(y0 * Double(height)), by = max(ay + 1, Int(y1 * Double(height)))
        var sum = 0, n = 0
        var y = ay
        while y < by {
            var x = ax
            while x < bx { sum += luma(x, y); n += 1; x += step }
            y += step
        }
        return n == 0 ? 0 : Double(sum) / Double(n)
    }

    /// Mean brightness of each of `columns` equal slices between x0 and x1, over the rows y0…y1.
    func columnProfile(x0: Double, x1: Double, y0: Double, y1: Double, columns: Int) -> [Double] {
        (0..<columns).map { i in
            let a = x0 + (x1 - x0) * Double(i) / Double(columns)
            return meanLuma(x0: a, x1: a + (x1 - x0) / Double(columns), y0: y0, y1: y1, step: 1)
        }
    }

    /// A copy of a relative region as an image (for text recognition off the frame path).
    func crop(x0: Double, x1: Double, y0: Double, y1: Double) -> CGImage? {
        let ax = Int(x0 * Double(width)), bx = min(width, Int(x1 * Double(width)))
        let ay = Int(y0 * Double(height)), by = min(height, Int(y1 * Double(height)))
        let w = bx - ax, h = by - ay
        guard w > 8, h > 8 else { return nil }
        var data = Data(count: w * h * 4)
        data.withUnsafeMutableBytes { out in
            for row in 0..<h {
                memcpy(out.baseAddress!.advanced(by: row * w * 4), base.advanced(by: (ay + row) * bytesPerRow + ax * 4), w * 4)
            }
        }
        let info: CGBitmapInfo = bgra
            ? [CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue), .byteOrder32Little]
            : CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                       space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info, provider: provider,
                       decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    /// Reads a capture buffer in place for the duration of `body`.
    static func reading<T>(_ buffer: CVPixelBuffer, _ body: (KumoroFrame) -> T) -> T? {
        guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        return body(KumoroFrame(width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer),
                                 bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), base: UnsafeRawPointer(base), bgra: true))
    }

    /// An image's pixels as a frame (tests and one-off pictures).
    static func reading<T>(_ image: CGImage, _ body: (KumoroFrame) -> T) -> T? {
        let w = image.width, h = image.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        return px.withUnsafeMutableBytes { raw -> T? in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return body(KumoroFrame(width: w, height: h, bytesPerRow: w * 4, base: UnsafeRawPointer(raw.baseAddress!), bgra: false))
        }
    }
}
