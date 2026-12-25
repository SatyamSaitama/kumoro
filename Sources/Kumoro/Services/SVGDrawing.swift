import AppKit
import SwiftUI

/// One drawable element from a model-generated SVG, in the SVG's own coordinate grid.
struct DrawShape: Identifiable {
    let id = UUID()
    var path: Path
    var stroke: Color?
    var width: CGFloat
    var fill: Color?
    var text: String? = nil
    var textPoint: CGPoint = .zero
    var fontSize: CGFloat = 28
    /// Text alignment at `textPoint`: 0 start, 1 middle, 2 end (SVG text-anchor); and weight.
    var anchor: Int = 0
    var bold = true
    /// Dash pattern (SVG stroke-dasharray), in viewBox units; empty = solid.
    var dash: [CGFloat] = []
    var length: CGFloat = 100   // rough stroke length, used to pace the drawing animation
    /// Streamed drawings: seconds after the drawing started when this stroke begins (nil = paced with the rest).
    var at: Double? = nil
    /// Handwriting with nothing rubbed out behind it, where what is underneath is already plain.
    var bare = false
    /// SVG fill-rule="evenodd": holes in a filled outline stay open (icon artwork).
    var evenOdd = false
    /// Artwork fills (icons, illustrations) are painted as they are, never turned into pencil hatching.
    var solidFill = false
    /// The stroke colour was already fitted to the sheet it's on, so the pen mustn't brighten it.
    var exactColor = false

    var fillStyle: FillStyle { FillStyle(eoFill: evenOdd) }

    /// How long one stroke takes to draw when strokes arrive one at a time.
    static func strokeDuration(_ length: CGFloat) -> Double { min(0.7, max(0.12, Double(length) / 900)) }
}

/// Parses the SVG subset models produce (path/circle/ellipse/line/polyline/polygon/rect/text, g translate/scale)
/// into shapes. Tolerant of sloppy output; anything it can't read is skipped.
final class SVGDrawing: NSObject, XMLParserDelegate {
    private(set) var shapes: [DrawShape] = []
    private(set) var viewBox = CGRect(x: 0, y: 0, width: 1000, height: 1000)
    private var transforms: [CGAffineTransform] = [.identity]
    private var styleStack: [[String: String]] = [[:]]
    private var textBuffer = ""
    private var textAttrs: [String: String]?
    private let defaultColor: Color

    init(defaultColor: Color) { self.defaultColor = defaultColor }

    /// `partial`: the SVG is still streaming in, so parse every element that's complete so far.
    static func parse(_ svg: String, defaultColor: Color, partial: Bool = false) -> (shapes: [DrawShape], viewBox: CGRect) {
        guard let start = svg.range(of: "<svg") else { return ([], .zero) }
        var xml: String
        if let end = svg.range(of: "</svg>", options: .backwards) {
            xml = String(svg[start.lowerBound..<end.upperBound])
        } else if partial, let last = svg.range(of: ">", options: .backwards), last.lowerBound > start.lowerBound {
            // Cut after the last finished tag; an element still being written is left for the next pass.
            xml = String(svg[start.lowerBound..<last.upperBound]) + "</svg>"
        } else {
            return ([], .zero)
        }
        // Models sometimes use bare & in text.
        xml = xml.replacingOccurrences(of: "&(?!amp;|lt;|gt;|quot;|apos;|#)", with: "&amp;", options: .regularExpression)
        let d = SVGDrawing(defaultColor: defaultColor)
        let p = XMLParser(data: Data(xml.utf8))
        p.delegate = d
        p.parse()
        return (d.shapes, d.viewBox)
    }

    // MARK: XMLParserDelegate

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String]) {
        let tag = name.lowercased()
        var attrs = styleStack.last ?? [:]
        for (k, v) in a { attrs[k.lowercased()] = v }
        if let style = a["style"] {
            for decl in style.split(separator: ";") {
                let kv = decl.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                if kv.count == 2 { attrs[kv[0].lowercased()] = kv[1] }
            }
        }
        let t = (transforms.last ?? .identity).concatenating(.identity)
        let local = Self.transform(a["transform"]).concatenating(t)
        switch tag {
        case "svg":
            if let vb = a["viewBox"] ?? a["viewbox"] {
                let n = Self.numbers(vb)
                if n.count == 4, n[2] > 0, n[3] > 0 { viewBox = CGRect(x: n[0], y: n[1], width: n[2], height: n[3]) }
            }
            styleStack.append(attrs); transforms.append(local)
        case "g":
            styleStack.append(attrs); transforms.append(local)
        case "path":
            if let d = a["d"] { add(Self.path(d), attrs, local) }
        case "circle":
            let cx = Self.num(a["cx"]), cy = Self.num(a["cy"]), r = Self.num(a["r"])
            add(Path(ellipseIn: CGRect(x: cx - r, y: cy - r, width: 2 * r, height: 2 * r)), attrs, local)
        case "ellipse":
            let cx = Self.num(a["cx"]), cy = Self.num(a["cy"]), rx = Self.num(a["rx"]), ry = Self.num(a["ry"])
            add(Path(ellipseIn: CGRect(x: cx - rx, y: cy - ry, width: 2 * rx, height: 2 * ry)), attrs, local)
        case "line":
            var p = Path()
            p.move(to: CGPoint(x: Self.num(a["x1"]), y: Self.num(a["y1"])))
            p.addLine(to: CGPoint(x: Self.num(a["x2"]), y: Self.num(a["y2"])))
            add(p, attrs, local)
        case "polyline", "polygon":
            let n = Self.numbers(a["points"] ?? "")
            guard n.count >= 4 else { break }
            var p = Path()
            p.move(to: CGPoint(x: n[0], y: n[1]))
            for i in stride(from: 2, to: n.count - 1, by: 2) { p.addLine(to: CGPoint(x: n[i], y: n[i + 1])) }
            if tag == "polygon" { p.closeSubpath() }
            add(p, attrs, local)
        case "rect":
            let r = CGRect(x: Self.num(a["x"]), y: Self.num(a["y"]), width: Self.num(a["width"]), height: Self.num(a["height"]))
            let rx = Self.num(a["rx"] ?? a["ry"])
            add(rx > 0 ? Path(roundedRect: r, cornerRadius: rx) : Path(r), attrs, local)
        case "text":
            textAttrs = attrs.merging(["_tx": "\(local.tx)", "_ty": "\(local.ty)", "_sx": "\(local.a)"]) { $1 }
            textBuffer = ""
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if textAttrs != nil { textBuffer += string }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        let tag = name.lowercased()
        if tag == "g" || tag == "svg" {
            if styleStack.count > 1 { styleStack.removeLast() }
            if transforms.count > 1 { transforms.removeLast() }
        }
        if tag == "text", let attrs = textAttrs {
            let text = textBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty {
                let sx = Double(attrs["_sx"] ?? "1") ?? 1
                let pt = CGPoint(x: Self.num(attrs["x"]) * sx + (Double(attrs["_tx"] ?? "0") ?? 0),
                                 y: Self.num(attrs["y"]) * sx + (Double(attrs["_ty"] ?? "0") ?? 0))
                var s = DrawShape(path: Path(), stroke: nil, width: 0, fill: color(attrs["fill"]) ?? color(attrs["stroke"]) ?? defaultColor)
                s.text = text
                s.textPoint = pt
                s.fontSize = max(10, Self.num(attrs["font-size"] ?? "28") * sx)
                s.anchor = ["middle": 1, "end": 2][attrs["text-anchor"]?.lowercased() ?? ""] ?? 0
                if let fw = attrs["font-weight"]?.lowercased() { s.bold = !(fw == "normal" || fw == "lighter" || (Int(fw) ?? 600) < 600) }
                s.length = CGFloat(text.count) * 12
                shapes.append(s)
            }
            textAttrs = nil
        }
    }

    // MARK: helpers

    private func add(_ path: Path, _ attrs: [String: String], _ t: CGAffineTransform) {
        let p = path.applying(t)
        guard !p.isEmpty else { return }
        let fill = color(attrs["fill"])
        var stroke = color(attrs["stroke"])
        if stroke == nil && fill == nil { stroke = defaultColor }   // SVG default fill is black; a sketch reads better as a stroke
        // Fills are see-through by default so the screen underneath stays readable; a drawing that asks for a solid
        // (or any) opacity gets it — it's the artist's call, like a real pen.
        let fillOpacity = max(0, min(1, Double(attrs["fill-opacity"] ?? attrs["opacity"] ?? "") ?? (attrs["fill"] == nil ? 0 : 0.35)))
        let w = Self.num(attrs["stroke-width"] ?? "4") * max(t.a, 0.2)
        let b = p.boundingRect
        var s = DrawShape(path: p, stroke: stroke, width: max(1, w), fill: fill?.opacity(fillOpacity),
                          length: max(20, (b.width + b.height) * 1.6))
        if let d = attrs["stroke-dasharray"], d != "none" { s.dash = Self.numbers(d).map { CGFloat($0) * max(t.a, 0.2) }.filter { $0 > 0 } }
        if let o = attrs["stroke-opacity"].flatMap(Double.init), let c = stroke { s.stroke = c.opacity(max(0.1, min(1, o))) }
        s.evenOdd = attrs["fill-rule"]?.lowercased() == "evenodd"
        s.solidFill = attrs["data-solid"] != nil
        shapes.append(s)
    }

    private func color(_ s: String?) -> Color? {
        guard var s = s?.trimmingCharacters(in: .whitespaces).lowercased(), !s.isEmpty, s != "none", s != "transparent" else { return nil }
        if s == "currentcolor" { return defaultColor }
        let named: [String: Color] = ["black": .black, "white": .white, "red": .red, "green": .green, "blue": .blue, "yellow": .yellow,
                                      "orange": .orange, "purple": .purple, "pink": .pink, "gray": .gray, "grey": .gray, "brown": .brown,
                                      "cyan": .cyan, "teal": .teal, "gold": Color(red: 1, green: 0.84, blue: 0), "navy": Color(red: 0, green: 0, blue: 0.5)]
        if let c = named[s] { return c }
        if s.hasPrefix("rgb") {
            let n = Self.numbers(s)
            if n.count >= 3 { return Color(red: n[0] / 255, green: n[1] / 255, blue: n[2] / 255) }
        }
        guard s.hasPrefix("#") else { return nil }
        s.removeFirst()
        if s.count == 3 { s = s.map { "\($0)\($0)" }.joined() }
        guard s.count >= 6, let v = UInt32(s.prefix(6), radix: 16) else { return nil }
        return Color(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }

    static func num(_ s: String?) -> CGFloat {
        guard let s else { return 0 }
        return CGFloat(Double(s.trimmingCharacters(in: CharacterSet(charactersIn: " px"))) ?? numbers(s).first ?? 0)
    }

    static func numbers(_ s: String) -> [CGFloat] {
        guard let re = try? NSRegularExpression(pattern: #"-?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?"#) else { return [] }
        let ns = s as NSString
        return re.matches(in: s, range: NSRange(location: 0, length: ns.length)).compactMap { Double(ns.substring(with: $0.range)).map { CGFloat($0) } }
    }

    static func transform(_ s: String?) -> CGAffineTransform {
        guard let s else { return .identity }
        var t = CGAffineTransform.identity
        guard let re = try? NSRegularExpression(pattern: #"(matrix|translate|scale|rotate)\s*\(([^)]*)\)"#) else { return t }
        let ns = s as NSString
        for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            let kind = ns.substring(with: m.range(at: 1)), n = numbers(ns.substring(with: m.range(at: 2)))
            switch kind {
            case "translate": t = CGAffineTransform(translationX: n.first ?? 0, y: n.count > 1 ? n[1] : 0).concatenating(t)
            case "scale": t = CGAffineTransform(scaleX: n.first ?? 1, y: n.count > 1 ? n[1] : (n.first ?? 1)).concatenating(t)
            case "rotate": t = CGAffineTransform(rotationAngle: (n.first ?? 0) * .pi / 180).concatenating(t)
            case "matrix" where n.count == 6: t = CGAffineTransform(a: n[0], b: n[1], c: n[2], d: n[3], tx: n[4], ty: n[5]).concatenating(t)
            default: break
            }
        }
        return t
    }

    /// SVG path data → Path (M L H V C S Q T A Z, absolute and relative), elliptical arcs included.
    static func path(_ d: String) -> Path {
        var p = Path()
        guard let re = try? NSRegularExpression(pattern: #"[MmLlHhVvCcSsQqTtAaZz]|-?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?"#) else { return p }
        let ns = d as NSString
        var tokens = re.matches(in: d, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range) }
        var i = 0, cmd: Character = "M"
        var cur = CGPoint.zero, start = CGPoint.zero, lastCtrl: CGPoint?
        func next() -> CGFloat? {
            guard i < tokens.count, let v = Double(tokens[i]) else { return nil }
            i += 1; return CGFloat(v)
        }
        func pt(_ rel: Bool) -> CGPoint? {
            guard let x = next(), let y = next() else { return nil }
            return rel ? CGPoint(x: cur.x + x, y: cur.y + y) : CGPoint(x: x, y: y)
        }
        while i < tokens.count {
            if let c = tokens[i].first, c.isLetter { cmd = c; i += 1 }
            let rel = cmd.isLowercase
            switch cmd.uppercased().first! {
            case "M":
                guard let q = pt(rel) else { i += 1; continue }
                p.move(to: q); cur = q; start = q; lastCtrl = nil
                cmd = rel ? "l" : "L"
            case "L":
                guard let q = pt(rel) else { i += 1; continue }
                if p.isEmpty { p.move(to: cur) }
                p.addLine(to: q); cur = q; lastCtrl = nil
            case "H":
                guard let x = next() else { i += 1; continue }
                let q = CGPoint(x: rel ? cur.x + x : x, y: cur.y); p.addLine(to: q); cur = q; lastCtrl = nil
            case "V":
                guard let y = next() else { i += 1; continue }
                let q = CGPoint(x: cur.x, y: rel ? cur.y + y : y); p.addLine(to: q); cur = q; lastCtrl = nil
            case "C":
                guard let c1 = pt(rel), let c2 = pt(rel), let q = pt(rel) else { i += 1; continue }
                p.addCurve(to: q, control1: c1, control2: c2); cur = q; lastCtrl = c2
            case "S":
                guard let c2 = pt(rel), let q = pt(rel) else { i += 1; continue }
                let c1 = lastCtrl.map { CGPoint(x: 2 * cur.x - $0.x, y: 2 * cur.y - $0.y) } ?? cur
                p.addCurve(to: q, control1: c1, control2: c2); cur = q; lastCtrl = c2
            case "Q":
                guard let c = pt(rel), let q = pt(rel) else { i += 1; continue }
                p.addQuadCurve(to: q, control: c); cur = q; lastCtrl = c
            case "T":
                guard let q = pt(rel) else { i += 1; continue }
                let c = lastCtrl.map { CGPoint(x: 2 * cur.x - $0.x, y: 2 * cur.y - $0.y) } ?? cur
                p.addQuadCurve(to: q, control: c); cur = q; lastCtrl = c
            case "A":
                // rx ry rotation large-arc sweep x y — flags may be written run-together ("a5 5 0 0110 10").
                func flag() -> Bool? {
                    guard i < tokens.count else { return nil }
                    let t = tokens[i]
                    guard let f = t.first, f == "0" || f == "1" else { return nil }
                    if t.count == 1 { i += 1 } else { tokens[i] = String(t.dropFirst()) }
                    return f == "1"
                }
                guard let rx = next(), let ry = next(), let rot = next(), let large = flag(), let sweep = flag(), let q = pt(rel) else { i += 1; continue }
                addArc(&p, from: cur, to: q, rx: rx, ry: ry, rotation: rot, largeArc: large, sweep: sweep)
                cur = q; lastCtrl = nil
            case "Z":
                p.closeSubpath(); cur = start; lastCtrl = nil
                if i < tokens.count, !(tokens[i].first?.isLetter ?? false) { cmd = "L" }
            default:
                i += 1
            }
        }
        return p
    }
}

/// SVG elliptical arc (endpoint form) → cubic Béziers, per the SVG spec's conversion to center form.
func addArc(_ p: inout Path, from p0: CGPoint, to p1: CGPoint, rx rx0: CGFloat, ry ry0: CGFloat, rotation deg: CGFloat, largeArc: Bool, sweep: Bool) {
    var rx = abs(rx0), ry = abs(ry0)
    guard rx > 0, ry > 0, p0 != p1 else { p.addLine(to: p1); return }
    let phi = deg * .pi / 180, c = cos(phi), s = sin(phi)
    let dx = (p0.x - p1.x) / 2, dy = (p0.y - p1.y) / 2
    let x1 = c * dx + s * dy, y1 = -s * dx + c * dy
    let lambda = (x1 * x1) / (rx * rx) + (y1 * y1) / (ry * ry)
    if lambda > 1 { rx *= sqrt(lambda); ry *= sqrt(lambda) }   // radii too small to reach: scale up, as the spec says
    let num = rx * rx * ry * ry - rx * rx * y1 * y1 - ry * ry * x1 * x1
    let den = rx * rx * y1 * y1 + ry * ry * x1 * x1
    var k = sqrt(max(0, num / max(den, 1e-9)))
    if largeArc == sweep { k = -k }
    let cx1 = k * rx * y1 / ry, cy1 = -k * ry * x1 / rx
    let cx = c * cx1 - s * cy1 + (p0.x + p1.x) / 2, cy = s * cx1 + c * cy1 + (p0.y + p1.y) / 2
    func angle(_ ux: CGFloat, _ uy: CGFloat, _ vx: CGFloat, _ vy: CGFloat) -> CGFloat {
        let a = atan2(ux * vy - uy * vx, ux * vx + uy * vy)
        return a
    }
    let t1 = angle(1, 0, (x1 - cx1) / rx, (y1 - cy1) / ry)
    var dt = angle((x1 - cx1) / rx, (y1 - cy1) / ry, (-x1 - cx1) / rx, (-y1 - cy1) / ry)
    if !sweep && dt > 0 { dt -= 2 * .pi } else if sweep && dt < 0 { dt += 2 * .pi }
    let segments = max(1, Int(ceil(abs(dt) / (.pi / 2))))
    let step = dt / CGFloat(segments)
    let alpha = 4.0 / 3.0 * tan(step / 4)
    func point(_ t: CGFloat) -> CGPoint {
        CGPoint(x: cx + rx * cos(t) * c - ry * sin(t) * s, y: cy + rx * cos(t) * s + ry * sin(t) * c)
    }
    func deriv(_ t: CGFloat) -> CGPoint {
        CGPoint(x: -rx * sin(t) * c - ry * cos(t) * s, y: -rx * sin(t) * s + ry * cos(t) * c)
    }
    var t = t1
    for _ in 0..<segments {
        let a = point(t), b = point(t + step), da = deriv(t), db = deriv(t + step)
        p.addCurve(to: b, control1: CGPoint(x: a.x + alpha * da.x, y: a.y + alpha * da.y),
                   control2: CGPoint(x: b.x - alpha * db.x, y: b.y - alpha * db.y))
        t += step
    }
}
