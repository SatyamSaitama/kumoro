import AppKit
import CoreGraphics
import CoreText
import ImageIO
import UniformTypeIdentifiers

/// A few seconds of small frames, kept only in memory, for questions one screenshot can't answer
/// (what moved, what happened just before a missed jump). Cleared whenever capture stops.
final class KumoroFrameRing: @unchecked Sendable {
    struct Frame { let image: CGImage; let at: TimeInterval }
    static let interval: TimeInterval = 1.0 / 6
    static let span: TimeInterval = 3.5
    static let maxSide = 560
    private let lock = NSLock()
    private var frames: [Frame] = []
    private var last = -Double.infinity

    /// True when the next frame is due (about six a second).
    func wants(_ t: TimeInterval) -> Bool { lock.withLock { t - last >= Self.interval } }

    func add(_ image: CGImage, at t: TimeInterval) {
        lock.withLock {
            last = t
            frames.append(Frame(image: image, at: t))
            frames.removeAll { t - $0.at > Self.span }
        }
    }

    func recent(within seconds: TimeInterval, now: TimeInterval) -> [Frame] {
        lock.withLock { frames.filter { now - $0.at <= seconds } }
    }

    func clear() { lock.withLock { frames = []; last = -.infinity } }
}

/// Stitches chosen moments into one chronological picture: older moments small along the top,
/// the newest large underneath, each labelled with its time relative to the last action.
enum KumoroStitch {
    static let width = 1280

    /// A coarse brightness map to measure how much changed between frames.
    static func signature(_ image: CGImage, cols: Int = 32, rows: Int = 20) -> [UInt8] {
        var px = [UInt8](repeating: 0, count: cols * rows)
        guard let ctx = CGContext(data: &px, width: cols, height: rows, bitsPerComponent: 8, bytesPerRow: cols,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return px }
        ctx.interpolationQuality = .low
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: cols, height: rows))
        return px
    }

    static func difference(_ a: [UInt8], _ b: [UInt8]) -> Int {
        guard a.count == b.count else { return Int.max }
        return zip(a, b).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
    }

    /// Indices of the most telling moments, in time order: the newest always, then the frames that
    /// changed most from the one before. Quiet stretches don't take tiles.
    static func select(_ signatures: [[UInt8]], count: Int = 6) -> [Int] {
        guard !signatures.isEmpty else { return [] }
        let last = signatures.count - 1
        guard signatures.count > count else { return Array(0...last) }
        let scores = signatures.indices.dropFirst().dropLast().map { ($0, difference(signatures[$0 - 1], signatures[$0])) }
        let picked = scores.sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0 < $1.0 }.prefix(count - 2).map(\.0)
        return Array(Set([0, last] + picked)).sorted()
    }

    static func label(_ t: TimeInterval, reference: TimeInterval) -> String {
        let d = t - reference
        return abs(d) < 0.05 ? "0.0 s" : String(format: "%+.1f s", d)
    }

    /// One image (JPEG), oldest first. `reference` is the moment of the last action.
    static func compose(_ frames: [KumoroFrameRing.Frame], reference: TimeInterval, quality: CGFloat = 0.6) -> Data? {
        guard frames.count >= 2, let newest = frames.last else { return nil }
        let older = Array(frames.dropLast())
        let aspect = CGFloat(newest.image.height) / CGFloat(max(1, newest.image.width))
        let W = CGFloat(width)
        let tileW = W / CGFloat(older.count), tileH = (tileW * aspect).rounded()
        let bigH = (W * aspect).rounded()
        let H = tileH + bigH
        guard let ctx = CGContext(data: nil, width: Int(W), height: Int(H), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(gray: 0.08, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
        ctx.interpolationQuality = .medium
        // CoreGraphics is bottom-up: the newest (large) sits at the bottom, older tiles across the top.
        for (i, f) in older.enumerated() {
            let r = CGRect(x: CGFloat(i) * tileW, y: bigH, width: tileW, height: tileH)
            ctx.draw(f.image, in: r.insetBy(dx: 1, dy: 1))
            tag(ctx, label(f.at, reference: reference), at: CGPoint(x: r.minX + 6, y: r.maxY - 22))
        }
        let big = CGRect(x: 0, y: 0, width: W, height: bigH)
        ctx.draw(newest.image, in: big)
        tag(ctx, label(newest.at, reference: reference) + " (newest)", at: CGPoint(x: 8, y: bigH - 26))
        guard let image = ctx.makeImage() else { return nil }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }

    private static func tag(_ ctx: CGContext, _ text: String, at p: CGPoint) {
        let font = CTFontCreateWithName("Menlo-Bold" as CFString, 14, nil)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: CGColor(red: 1, green: 0.85, blue: 0.2, alpha: 1)]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
        let w = CTLineGetTypographicBounds(line, nil, nil, nil)
        ctx.setFillColor(CGColor(gray: 0, alpha: 0.7))
        ctx.fill(CGRect(x: p.x - 4, y: p.y - 5, width: w + 8, height: 21))
        ctx.textPosition = p
        CTLineDraw(line, ctx)
    }

    /// The stitched view of the last `seconds`, or nil when there's nothing that moved.
    static func recent(_ ring: KumoroFrameRing, seconds: TimeInterval = 3, now: TimeInterval, reference: TimeInterval?) -> Data? {
        let frames = ring.recent(within: seconds, now: now)
        guard frames.count >= 3 else { return nil }
        let picks = select(frames.map { signature($0.image) })
        return compose(picks.map { frames[$0] }, reference: reference ?? now)
    }
}
