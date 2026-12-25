import AppKit

/// A reply shown on the screen in a bubble, next to what it's about (Kumoro's "n e12 text" line).
struct KumoroNote: Identifiable, Equatable {
    /// The mark it came from, so dismissing the note removes the mark.
    var id: UUID
    var text: String
    /// What it's about (global points, top-left origin), or nil for a note with no particular spot.
    var target: CGRect?
    /// Where the writing sits (global points, top-left origin).
    var frame: CGRect
    /// The bubble is dark on a light background and light on a dark one.
    var tone: KumoroNoteInk.Tone = .lightInk
    /// A list written straight on the app, which stays until it's put away, instead of a bubble.
    var written = false
}

/// A reply under the orb: solid, so what's behind never runs into the words.
struct KumoroBubble: Identifiable, Equatable {
    let id = UUID()
    var text: String
    /// Over something light the bubble is black, over something dark it's white.
    var onLight: Bool

    /// Every bubble goes by itself, about when it's been read; a question gets longer, to answer it.
    static func lifetime(_ text: String, didSomething: Bool) -> TimeInterval {
        let reading = Double(text.split(whereSeparator: \.isWhitespace).count) * 0.25
        if text.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?") { return 30 }
        return didSomething ? min(8, max(3, reading + 2)) : min(60, max(6, reading + 4))
    }
}

/// Picks a bubble's colour from what's behind it, read from Kumoro's last look at the screen.
enum KumoroNoteInk {
    enum Tone: Equatable { case darkInk, lightInk }

    static func tone(luminance: Double?) -> Tone { (luminance ?? 0) > 0.55 ? .darkInk : .lightInk }

    /// The same from a look's brightness grid.
    static func luminance(cells: [UInt8], cols: Int, rows: Int, frame: CGRect, region: CGRect) -> Double? {
        let r = region.intersection(frame)
        guard cells.count == cols * rows, !r.isNull, r.width > 4, r.height > 4 else { return nil }
        func at(_ v: CGFloat, _ low: CGFloat, _ length: CGFloat, _ n: Int) -> Int { min(n - 1, max(0, Int((v - low) / length * CGFloat(n)))) }
        var sum = 0, n = 0
        for y in at(r.minY, frame.minY, frame.height, rows)...at(r.maxY, frame.minY, frame.height, rows) {
            for x in at(r.minX, frame.minX, frame.width, cols)...at(r.maxX, frame.minX, frame.width, cols) { sum += Int(cells[y * cols + x]); n += 1 }
        }
        return Double(sum) / Double(n) / 255
    }

    /// Average brightness (0 black … 1 white) of `region` (global points) in the look's picture, if it covers it.
    static func luminance(of image: CGImage, viewport: KumoroViewport, region: CGRect) -> Double? {
        let inView = region.intersection(viewport.frame)
        guard !inView.isNull, inView.width > 4, inView.height > 4, viewport.frame.width > 0, viewport.frame.height > 0 else { return nil }
        let sx = CGFloat(image.width) / viewport.frame.width, sy = CGFloat(image.height) / viewport.frame.height
        let px = CGRect(x: (inView.minX - viewport.frame.minX) * sx, y: (inView.minY - viewport.frame.minY) * sy,
                        width: inView.width * sx, height: inView.height * sy).integral
        guard let crop = image.cropping(to: px) else { return nil }
        let n = 8
        var data = [UInt8](repeating: 0, count: n * n * 4)
        guard let ctx = CGContext(data: &data, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(crop, in: CGRect(x: 0, y: 0, width: n, height: n))
        var sum = 0.0
        for i in 0..<(n * n) {
            let r = Double(data[i * 4]), g = Double(data[i * 4 + 1]), b = Double(data[i * 4 + 2])
            sum += (0.2126 * r + 0.7152 * g + 0.0722 * b) / 255
        }
        return sum / Double(n * n)
    }
}

/// Where notes go: beside their target on the same screen, never over it, never off screen, not on top of each other.
enum KumoroNoteLayout {
    static let width: CGFloat = 340
    static let charsPerLine = 34
    static let lineHeight: CGFloat = 27
    static let padding: CGFloat = 9
    static let gap: CGFloat = 28

    static let writtenSize: CGFloat = 24
    static let writtenLine: CGFloat = 38

    /// Where writing on the app sits: its spot, moved only as far as it takes to be on screen.
    static func written(_ text: String, at spot: CGPoint?, screens: [CGRect]) -> CGRect {
        let all = screens.first { s in spot.map(s.contains) ?? true } ?? screens.first ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let screen = all.insetBy(dx: 24, dy: 40)
        let font = NSFont.systemFont(ofSize: writtenSize, weight: .semibold)
        let lines = text.components(separatedBy: "\n")
        let widths = lines.map { ($0 as NSString).size(withAttributes: [.font: font]).width }
        let width = min(ceil(widths.max() ?? 0) + 8, min(560, screen.width))
        let rows = widths.reduce(0) { $0 + max(1, ($1 / (width - 4)).rounded(.up)) }
        let size = CGSize(width: width, height: min(screen.height, rows * writtenLine))
        let at = spot ?? CGPoint(x: screen.minX + screen.width * 0.06, y: screen.minY + screen.height * 0.1)
        return CGRect(x: min(max(at.x, screen.minX), screen.maxX - size.width), y: min(max(at.y, screen.minY), screen.maxY - size.height),
                      width: size.width, height: size.height)
    }

    /// Rough wrapped line count (markdown markers don't take space).
    static func lines(_ text: String) -> Int {
        text.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .reduce(0) { $0 + max(1, Int((Double($1.count) / Double(charsPerLine)).rounded(.up))) }
    }

    static func size(_ text: String) -> CGSize {
        let font = NSFont.systemFont(ofSize: KumoroBubbleText.size, weight: .semibold)
        let longest = text.components(separatedBy: "\n").map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        return CGSize(width: min(width, ceil(longest) + 34), height: CGFloat(lines(text)) * lineHeight + padding * 2)
    }

    /// `screens` are the displays in global top-left points; `placed` are notes already on screen.
    static func frame(text: String, target: CGRect?, screens: [CGRect], placed: [CGRect]) -> CGRect {
        let size = size(text)
        guard let main = screens.first else { return CGRect(origin: .zero, size: size) }
        let screen = target.flatMap { t in screens.first { $0.contains(CGPoint(x: t.midX, y: t.midY)) } } ?? main
        let area = screen.insetBy(dx: 16, dy: 16)
        var candidates: [CGRect] = []
        if let t = target {
            let y = t.midY - size.height / 2
            candidates = [
                CGRect(x: t.maxX + gap, y: y, width: size.width, height: size.height),                       // right
                CGRect(x: t.minX - gap - size.width, y: y, width: size.width, height: size.height),          // left
                CGRect(x: t.midX - size.width / 2, y: t.maxY + gap, width: size.width, height: size.height), // below
                CGRect(x: t.midX - size.width / 2, y: t.minY - gap - size.height, width: size.width, height: size.height), // above
            ]
        } else {
            // No particular spot: high up in the middle, under Kumoro's control.
            candidates = [CGRect(x: area.midX - size.width / 2, y: area.minY + 130, width: size.width, height: size.height)]
        }
        var best = candidates.first { area.contains($0) } ?? clamp(candidates[0], into: area)
        if let t = target, best.intersects(t) { best = clamp(candidates[0], into: area) }
        // Step down past notes already there.
        for _ in 0..<12 {
            guard let hit = placed.first(where: { $0.insetBy(dx: -6, dy: -6).intersects(best) }) else { break }
            best.origin.y = hit.maxY + 12
            best = clamp(best, into: area)
            if placed.contains(where: { $0.intersects(best) }), best.maxY >= area.maxY { break }
        }
        return best
    }

    static func clamp(_ r: CGRect, into area: CGRect) -> CGRect {
        var r = r
        r.origin.x = min(max(r.minX, area.minX), max(area.minX, area.maxX - r.width))
        r.origin.y = min(max(r.minY, area.minY), max(area.minY, area.maxY - r.height))
        return r
    }

    /// The point on the card's edge closest to its target, where the ink line leaves it.
    static func lineStart(_ frame: CGRect, toward t: CGRect) -> CGPoint {
        let c = CGPoint(x: t.midX, y: t.midY)
        return CGPoint(x: min(max(c.x, frame.minX), frame.maxX), y: min(max(c.y, frame.minY), frame.maxY))
    }
}
