import AppKit
import SwiftUI

/// Keeps drawings readable on every paper. The artist always writes the same few colours; here each one is moved just
/// far enough towards black or white to read on the sheet it lands on (WCAG contrast: 4.5 for words, 3 for lines).
enum KumoroReadable {
    struct RGB: Hashable {
        var r, g, b: Double
        init(_ r: Double, _ g: Double, _ b: Double) { self.r = r; self.g = g; self.b = b }
        init?(_ c: Color) {
            guard let n = NSColor(c).usingColorSpace(.sRGB) else { return nil }
            self.init(Double(n.redComponent), Double(n.greenComponent), Double(n.blueComponent))
        }
        var color: Color { Color(.sRGB, red: r, green: g, blue: b) }
        static let white = RGB(1, 1, 1), black = RGB(0, 0, 0)

        /// WCAG relative luminance.
        var luminance: Double {
            func lin(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
            return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
        }
        /// Black, white and greys carry no meaning of their own, so they may flip; colours keep their hue.
        var isNeutral: Bool {
            let hi = max(r, g, b), lo = min(r, g, b)
            return hi < 0.02 || (hi - lo) / hi < 0.16 || hi - lo < 0.09
        }
        func mixed(with o: RGB, _ t: Double) -> RGB { RGB(r + (o.r - r) * t, g + (o.g - g) * t, b + (o.b - b) * t) }
        /// This colour at `alpha` over another.
        func over(_ under: RGB, _ alpha: Double) -> RGB { under.mixed(with: self, alpha) }
    }

    static func contrast(_ a: RGB, _ b: RGB) -> Double {
        let x = a.luminance, y = b.luminance
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }

    /// The smallest change that makes `c` stand out from `bg` by `ratio`. Greys that don't read become `ink`.
    static func fit(_ c: RGB, on bg: RGB, atLeast ratio: Double, ink: RGB? = nil) -> RGB {
        guard contrast(c, bg) < ratio else { return c }
        if c.isNeutral, let ink, contrast(ink, bg) >= ratio { return ink }
        let end: RGB = contrast(.white, bg) > contrast(.black, bg) ? .white : .black
        for step in 1...40 {
            let m = c.mixed(with: end, Double(step) / 40)
            if contrast(m, bg) >= ratio { return m }
        }
        return end
    }

    /// Words get a little more than WCAG AA asks for, because they may sit over a pencilled or tinted fill.
    static let textRatio = 5.6
    static let lineRatio = 3.1

    /// The card a label is written on when there's no sheet under it, or the ink brings its own notes.
    static let note = RGB(1, 0.988, 0.95)
    /// Signature ink's dark label pill over the brightest thing that can be behind it.
    static let pill = RGB(0, 0, 0).over(.white, 0.66)

    /// What a word is written on, before any fill behind it.
    static func backing(_ ink: DrawingStyle, _ paper: KumoroPaper?) -> RGB {
        switch ink {
        case .signature: pill
        case .sketchbook: note
        case .studio: .white                      // the chip takes the colour and the word is white
        case .classic, .pencil, .chalk, .fineliner: paper?.tone ?? note
        }
    }

    /// The artist's colour as this pen makes it: graphite for greys in pencil, dusty pastels in chalk.
    static func medium(_ c: RGB, _ ink: DrawingStyle, dark: Bool) -> RGB {
        switch ink {
        case .pencil:
            let lead = dark ? RGB(0.9, 0.91, 0.93) : RGB(0.2, 0.205, 0.235)
            return c.isNeutral ? lead : c.mixed(with: lead, 0.2)
        case .chalk:
            let stick = dark ? RGB(0.955, 0.95, 0.91) : RGB(0.3, 0.29, 0.28)
            return c.isNeutral ? stick : c.mixed(with: stick, dark ? 0.38 : 0.12)
        case .fineliner:
            return c.isNeutral ? (dark ? RGB(0.93, 0.965, 1) : RGB(0.09, 0.11, 0.2)) : c
        case .signature, .classic, .sketchbook, .studio:
            return c
        }
    }

    /// A line's colour on this paper (or, with no paper, on the pale edge drawn around it over your apps).
    static func line(_ c: RGB, _ ink: DrawingStyle, _ paper: KumoroPaper?) -> RGB {
        let bg = paper?.tone ?? note
        return fit(medium(c, ink, dark: paper?.isDark == true), on: bg, atLeast: lineRatio, ink: paper?.lettering)
    }

    /// A word's colour with this pen on this paper. For Studio it's the chip's colour, under white type.
    static func word(_ c: RGB, _ ink: DrawingStyle, _ paper: KumoroPaper?) -> RGB {
        let bg = backing(ink, paper)
        let dark = ink != .sketchbook && ink != .studio && paper?.isDark == true
        let own: RGB = switch ink {
        case .signature: RGB(1, 1, 1)
        case .sketchbook, .studio: RGB(0.14, 0.14, 0.19)
        case .classic, .pencil, .chalk, .fineliner: medium(RGB(0.12, 0.12, 0.12), ink, dark: dark)
        }
        return fit(medium(c, ink, dark: dark), on: bg, atLeast: textRatio, ink: paper?.isDark == true && dark ? paper?.lettering : own)
    }

    /// A drawing with every colour moved to one that reads on the sheet under it. Without a sheet only the words of the
    /// pens that write on their own notes change; lines over your apps keep the colours the artist chose for them.
    static func fit(_ shapes: [DrawShape], ink: DrawingStyle, paper: KumoroPaper?) -> [DrawShape] {
        // Pencil, chalk and fineliner settle their colours as they draw.
        guard !ink.isDry, paper != nil || ink == .sketchbook || ink == .studio else { return shapes }
        var memo: [Color: Color] = [:]
        func mapped(_ c: Color, _ f: (RGB) -> RGB) -> Color {
            if let hit = memo[c] { return hit }
            let out = RGB(c).map { f($0).color } ?? c
            memo[c] = out
            return out
        }
        var words: [Color: Color] = [:]
        return shapes.map { shape in
            var s = shape
            if s.text != nil {
                if let c = s.fill {
                    if let hit = words[c] { s.fill = hit } else {
                        let out = RGB(c).map { word($0, ink, paper).color } ?? c
                        words[c] = out
                        s.fill = out
                    }
                }
                return s
            }
            guard let paper else { return s }
            if let c = s.stroke, !SketchbookPen.isMarker(c) {
                s.stroke = mapped(c) { line($0, ink, paper) }
                s.exactColor = true
            }
            // A pale wash that suits white paper would glare on a dark board, and hide the words over it.
            if paper.isDark, !s.solidFill, let f = s.fill { s.fill = f.opacity(0.55) }
            return s
        }
    }
}
