import AppKit
import CoreText
import Foundation

/// Kumoro's open-licensed notes assets (assets/notes, built by scripts/build_notes_assets.py): handwriting fonts and
/// 10,000+ SVG icons and illustrations. The artist places one by name with
/// `<asset name="lucide:server" x="…" y="…" size="…" color="#1971c2"/>` and it's expanded here into the real artwork,
/// so objects, equipment and organs come out accurate instead of being drawn from scratch every time. Every set's
/// source, license and attribution are in assets/notes/manifest.json; all are CC0, MIT, ISC or OFL.
@MainActor
enum KumoroAssets {
    enum Style { case stroke, fill, illustration }

    struct Item: Decodable {
        let vb: String
        let attrs: [String: String]
        let body: String
        let tags: [String]
        let author: String?
    }

    /// Search order: clean line icons first, then health and science artwork.
    static let sets: [(id: String, style: Style)] = [
        ("lucide", .stroke), ("tabler", .stroke), ("healthicons", .fill), ("bioicons", .illustration), ("phosphor", .fill),
    ]

    static var folder: URL? {
        let candidates = [
            Bundle.main.resourceURL?.appendingPathComponent("notes-assets"),
            URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().appendingPathComponent("assets/notes"),
        ].compactMap { $0 }
        return candidates.first { FileManager.default.fileExists(atPath: $0.appendingPathComponent("manifest.json").path) }
    }

    private static var loaded: [String: [String: Item]] = [:]

    static func items(_ set: String) -> [String: Item] {
        if let s = loaded[set] { return s }
        guard let url = folder?.appendingPathComponent("library/\(set).json"), let data = try? Data(contentsOf: url),
              let items = try? JSONDecoder().decode([String: Item].self, from: data) else { return [:] }
        loaded[set] = items
        return items
    }

    static func style(of set: String) -> Style { sets.first { $0.id == set }?.style ?? .stroke }

    // MARK: finding

    private static let stopwords: Set<String> = ["the", "and", "for", "with", "how", "what", "why", "does", "work", "works", "explain",
        "teach", "draw", "show", "about", "into", "from", "that", "this", "your", "you", "are", "screen", "sketch", "picture", "diagram",
        "make", "can", "please", "like", "its", "his", "her", "their", "them", "then", "lesson", "whiteboard", "board", "excalidraw"]

    static func words(_ text: String) -> [String] {
        let all: [String] = text.lowercased().split { !$0.isLetter && !$0.isNumber }.map { String($0) }
        let useful = all.filter { $0.count >= 3 && !stopwords.contains($0) }
        return useful.flatMap { (w: String) -> [String] in w.hasSuffix("s") && w.count > 4 ? [w, String(w.dropLast())] : [w] }
    }

    /// Assets that match the words of a request, best first, as "set:name".
    static func search(_ text: String, limit: Int = 24) -> [String] {
        let query = Set(words(text))
        guard !query.isEmpty else { return [] }
        var scored: [(String, Double)] = []
        for (i, set) in sets.enumerated() {
            let bias = Double(sets.count - i) * 0.05
            for (name, item) in items(set.id) {
                let nameWords = Set(name.split(separator: "-").map(String.init))
                var score = 0.0
                // The thing itself beats things merely tagged with it: "server" before "cloud-upload".
                for q in query {
                    if name == q { score += 10 } else if nameWords.contains(q) { score += 3 } else if item.tags.contains(q) { score += 0.5 }
                }
                if score > 0 { scored.append(("\(set.id):\(name)", score + bias - Double(nameWords.count) * 0.02)) }
            }
        }
        var seen = Set<String>()
        return scored.sorted { $0.1 > $1.1 }.map(\.0).filter { ref in
            // One of each name (Lucide's "server" and Tabler's "server" are the same idea).
            let n = ref.split(separator: ":").last.map(String.init) ?? ref
            return seen.insert(n).inserted
        }.prefix(limit).map { $0 }
    }

    /// Everyday things a lesson reaches for.
    static let teachingKit = ["lucide:lightbulb", "lucide:brain", "lucide:cpu", "lucide:database", "lucide:server", "lucide:cloud",
        "lucide:user", "lucide:users", "lucide:file-text", "lucide:book-open", "lucide:globe", "lucide:lock", "lucide:key",
        "lucide:mail", "lucide:message-circle", "lucide:search", "lucide:settings", "lucide:clock", "lucide:calendar",
        "lucide:chart-bar", "lucide:chart-line", "lucide:trending-up", "lucide:check", "lucide:x", "lucide:triangle-alert",
        "lucide:flask-conical", "lucide:atom", "lucide:dna", "lucide:heart", "lucide:leaf", "lucide:sun", "lucide:zap",
        "lucide:smartphone", "lucide:laptop", "lucide:house", "lucide:map-pin", "lucide:dollar-sign", "lucide:target",
        "lucide:rocket", "lucide:graduation-cap"]

    /// The asset section of an artist prompt.
    static func catalog(for goal: String, lesson: Bool) -> String {
        guard folder != nil else { return "" }
        let found = search(goal)
        let kit = lesson ? teachingKit.filter { exists($0) && !found.contains($0) }.prefix(28).map { $0 } : []
        return """
        ASSETS (open-licensed artwork, drawn for you, accurate and clean): place one inside the svg with \
        <asset name="SET:NAME" x="…" y="…" size="…" color="#1971c2"/> (x, y = its top-left corner and size = its width, \
        in viewBox units; color recolours line icons). Use them for objects, equipment, devices, organs, cells and symbols \
        in diagrams, notes and lessons, then draw your own boxes, arrows, labels and connections around them. A picture \
        the user asked you to draw (an animal, a person, a scene) you draw yourself. Sets: lucide and tabler (thousands of \
        line icons; names like lucide:server, tabler:brain), healthicons (body, medicine), bioicons (science: cells, \
        molecules, lab apparatus), phosphor. A name that doesn't exist is replaced by the closest match.
        \(found.isEmpty ? "" : "Matching this request: " + found.joined(separator: ", "))
        \(kit.isEmpty ? "" : "Teaching kit: " + kit.joined(separator: ", "))
        """
    }

    static func exists(_ ref: String) -> Bool { resolve(ref) != nil }

    /// "lucide:server" → the item (a missing name falls back to the best match in that set, then anywhere).
    static func resolve(_ ref: String) -> (set: String, name: String, item: Item)? {
        let parts = ref.split(separator: ":", maxSplits: 1).map(String.init)
        let set = parts.count == 2 ? parts[0].lowercased() : nil
        let raw = (parts.last ?? "").trimmingCharacters(in: .whitespaces).replacingOccurrences(of: " ", with: "-")
        let name = raw.lowercased()
        for n in [raw, name] {
            if let set, let item = items(set)[n] { return (set, n, item) }
            if set == nil { for s in sets { if let item = items(s.id)[n] { return (s.id, n, item) } } }
        }
        let query = name.replacingOccurrences(of: "-", with: " ")
        let candidates = search(query, limit: 12)
        let pick = candidates.first { set == nil || $0.hasPrefix(set! + ":") } ?? candidates.first
        guard let pick else { return nil }
        let p = pick.split(separator: ":", maxSplits: 1).map(String.init)
        guard p.count == 2, let item = items(p[0])[p[1]] else { return nil }
        return (p[0], p[1], item)
    }

    // MARK: expanding

    /// Replaces each complete <asset …/> in an SVG with the artwork itself (a positioned, recoloured <g>).
    static func expand(_ svg: String) -> String {
        guard svg.contains("<asset") else { return svg }
        guard let re = try? NSRegularExpression(pattern: #"<asset\b([^>]*?)/?>(?:\s*</asset>)?"#) else { return svg }
        let ns = svg as NSString
        var out = ""
        var last = 0
        for m in re.matches(in: svg, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            out += group(attributes(ns.substring(with: m.range(at: 1)))) ?? ""
            last = m.range.location + m.range.length
        }
        out += ns.substring(from: last)
        return out
    }

    static func attributes(_ s: String) -> [String: String] {
        guard let re = try? NSRegularExpression(pattern: #"([\w:-]+)\s*=\s*"([^"]*)""#) else { return [:] }
        let ns = s as NSString
        var out: [String: String] = [:]
        for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            out[ns.substring(with: m.range(at: 1)).lowercased()] = ns.substring(with: m.range(at: 2))
        }
        return out
    }

    private static func group(_ a: [String: String]) -> String? {
        guard let ref = a["name"] ?? a["href"], let (set, _, item) = resolve(ref) else { return nil }
        let vb = SVGDrawing.numbers(item.vb)
        guard vb.count == 4, vb[2] > 0, vb[3] > 0 else { return nil }
        let size = max(8, SVGDrawing.num(a["size"] ?? a["width"] ?? "80"))
        let s = size / max(vb[2], vb[3])
        let x = SVGDrawing.num(a["x"]), y = SVGDrawing.num(a["y"])
        let color = a["color"] ?? a["stroke"] ?? "#1e1e1e"
        var attrs = item.attrs
        var body = item.body
        switch style(of: set) {
        case .stroke:
            body = body.replacingOccurrences(of: "currentColor", with: color)
            attrs["stroke"] = color
            attrs["fill"] = a["fill"] ?? (attrs["fill"] ?? "none")
            // About a 3-point pen whatever the size.
            attrs["stroke-width"] = String(format: "%.3f", 3.2 / s)
        case .fill:
            for black in ["currentColor", "#000000", "#000", "black", "#333333", "#333"] {
                body = body.replacingOccurrences(of: "\"\(black)\"", with: "\"\(color)\"")
            }
            if attrs["fill"] == nil || attrs["fill"] == "currentColor" { attrs["fill"] = color }
            attrs["fill-opacity"] = "1"
            attrs["data-solid"] = "1"
        case .illustration:
            attrs["fill-opacity"] = attrs["fill-opacity"] ?? "1"
            attrs["data-solid"] = "1"
        }
        let tx = x - vb[0] * s, ty = y - vb[1] * s
        let list = attrs.sorted { $0.key < $1.key }.map { "\($0.key)=\"\($0.value)\"" }.joined(separator: " ")
        return #"<g transform="translate(\#(String(format: "%.2f", tx)) \#(String(format: "%.2f", ty))) scale(\#(String(format: "%.5f", s)))" \#(list)>\#(body)</g>"#
    }

    // MARK: fonts

    private static var fontsRegistered = false

    /// Makes the bundled handwriting fonts available to this app (no system install).
    static func registerFonts() {
        guard !fontsRegistered else { return }
        fontsRegistered = true
        guard let dir = folder?.appendingPathComponent("fonts"),
              let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return }
        for f in files where f.pathExtension == "ttf" {
            CTFontManagerRegisterFontsForURL(f as CFURL, .process, nil)
        }
    }

    /// A handwriting face by role, falling back to what macOS has.
    static func handwriting(_ role: HandRole) -> String? {
        registerFonts()
        let names: [String]
        switch role {
        case .note: names = ["CaveatRoman-Bold", "Caveat-Regular", "Noteworthy-Bold", "MarkerFelt-Wide"]
        case .heading: names = ["CaveatBrush-Regular", "CaveatRoman-Bold", "Noteworthy-Bold"]
        case .body: names = ["Kalam-Regular", "PatrickHand-Regular", "Noteworthy-Light"]
        case .technical: names = ["ArchitectsDaughter-Regular", "PatrickHand-Regular", "Noteworthy-Bold"]
        }
        return names.first { NSFont(name: $0, size: 12) != nil }
    }

    enum HandRole { case note, heading, body, technical }
}
