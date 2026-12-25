import Foundation
import CoreGraphics

/// The compact screen update a model gets per decision: where it is, what it can act on,
/// and what changed since its last reading. Element ids stay those of the reading, so a
/// reply can refer to any element even when the list leaves it out.
enum KumoroScreenUpdate {
    static let limit = 110

    static func needsVisualCheck(_ results: [String]) -> Bool {
        results.contains { result in
            result.hasPrefix("FAILED") || result.hasPrefix("STALE:") ||
            ["no change", "nothing changed", "doesn’t show", "didn’t report"].contains(where: result.contains)
        }
    }
    private static let stopWords: Set<String> = ["the", "and", "for", "with", "this", "that", "into", "from", "then",
                                                 "open", "click", "please", "can", "you", "my", "a", "an", "to", "in", "on",
                                                 "of", "it", "go", "use", "make", "show", "set", "find"]

    /// Words of the goal worth matching against controls ("Downloads", "list", "view").
    static func keywords(_ goal: String) -> Set<String> {
        Set(goal.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
            .filter { $0.count >= 3 && !stopWords.contains($0) })
    }

    /// The label without its role prefix, folded for comparison.
    static func key(_ text: String) -> String {
        text.replacingOccurrences(of: #"^\[[^\]]*\]\s*"#, with: "", options: .regularExpression)
            .lowercased().trimmingCharacters(in: .whitespaces)
    }

    static let modalRoles: Set<String> = ["sheet", "dialog", "alert", "popover", "menu", "menu item", "system dialog"]

    /// Higher is more useful to the model right now.
    static func score(_ e: KumoroLook.Element, words: Set<String>, new: Bool) -> Int {
        var s = 0
        let text = key(e.text)
        s += min(2, words.filter { text.contains($0) }.count) * 4
        if !e.role.isEmpty { s += 2 }
        if modalRoles.contains(e.role.lowercased()) { s += 3 }
        if new { s += 3 }
        return s
    }

    /// Texts that appeared and disappeared between two readings of the same app.
    static func changes(from previous: KumoroLook?, to look: KumoroLook) -> (appeared: [String], gone: [String])? {
        guard let previous, previous.app == look.app else { return nil }
        let before = Set(previous.elements.map { key($0.text) }), after = Set(look.elements.map { key($0.text) })
        func list(_ es: [KumoroLook.Element], _ other: Set<String>) -> [String] {
            var seen = Set<String>()
            return es.compactMap { e in
                let k = key(e.text)
                guard !k.isEmpty, !other.contains(k), seen.insert(k).inserted else { return nil }
                return String(e.text.prefix(60))
            }
        }
        // Recognised text that only reads differently this time is neither new nor gone.
        func words(_ look: KumoroLook) -> [String] { look.elements.filter(\.role.isEmpty).map(\.text) }
        func real(_ es: [KumoroLook.Element], _ others: [String]) -> [KumoroLook.Element] {
            es.filter { e in !e.role.isEmpty || !KumoroNoise.junk(e.text) && !others.contains { KumoroNoise.same($0, e.text) } }
        }
        return (list(real(look.elements, words(previous)), before), list(real(previous.elements, words(look)), after))
    }

    static func savedAgo(_ date: Date, now: Date = Date()) -> String {
        let s = max(0, Int(now.timeIntervalSince(date)))
        if s < 120 { return "\(s) s ago" }
        if s < 7200 { return "\(s / 60) min ago" }
        return "over \(s / 3600) h ago"
    }

    /// One line for the turn's notes, or nil when there's nothing to say.
    static func changeNote(from previous: KumoroLook?, to look: KumoroLook) -> String? {
        guard let previous else { return nil }
        guard previous.app == look.app else {
            return "SINCE YOUR LAST LOOK: the active app changed from \(previous.app) to \(look.app)."
        }
        var parts: [String] = []
        if previous.window != look.window, !look.window.isEmpty { parts.append("window is now “\(look.window.prefix(80))”") }
        if let c = changes(from: previous, to: look) {
            if !c.appeared.isEmpty { parts.append("new " + c.appeared.prefix(8).map { "“\($0)”" }.joined(separator: ", ")) }
            if !c.gone.isEmpty { parts.append("gone " + c.gone.prefix(8).map { "“\($0)”" }.joined(separator: ", ")) }
        }
        return "SINCE YOUR LAST LOOK: " + (parts.isEmpty ? "no readable change." : parts.joined(separator: "; ") + ".")
    }

    /// The screen as text, keeping the two-line header models and trimmers rely on. With more
    /// elements than `limit`, the ones that match the goal, are controls, are dialogs or are new
    /// are kept, listed in reading order.
    static func describe(_ look: KumoroLook, goal: String, previous: KumoroLook? = nil,
                         focused: KumoroLook.Element? = nil, limit: Int = limit, byteBudget: Int? = nil) -> String {
        let w = look.viewport.pictureSize.width, h = look.viewport.pictureSize.height
        var head = "App: \(look.app). Window: \(look.window.isEmpty ? "(untitled)" : look.window)."
        if let url = look.url { head += " URL: \(url)" }
        if let saved = look.documentSaved { head += " File last saved " + savedAgo(saved) + "." }
        if let f = focused, !f.role.isEmpty {
            let label = key(f.text)
            head += " Keyboard focus: [\(f.role)]" + (label.isEmpty || f.role == "secure text field" ? "" : " " + String(label.prefix(60))) + "."
        }
        let old = previous?.app == look.app ? Set(previous?.elements.map { key($0.text) } ?? []) : []
        let fresh = { (e: KumoroLook.Element) in previous != nil && !old.contains(key(e.text)) }
        var chosen = look.elements
        if look.elements.count > limit {
            let words = keywords(goal)
            // Score once per element. Normalizing labels inside the sort dominated large pages.
            let priority = look.elements.map { score($0, words: words, new: fresh($0)) }
            let ranked = priority.indices.sorted { a, b in
                priority[a] != priority[b] ? priority[a] > priority[b] : a < b
            }
            let keep = Set(ranked.prefix(limit))
            chosen = look.elements.enumerated().filter { keep.contains($0.offset) }.map(\.element)
        }
        var lines = [head, "Picture \(Int(w))×\(Int(h)) px, origin top-left. Elements (id, text or [control], center x,y):"]
        for e in chosen {
            let state = e.handle?.state.summary ?? ""
            let detail = state.isEmpty ? "" : " (" + state + ")"
            lines.append("\(e.id) \(e.text)\(detail) @ \(Int(e.rect.midX * w)),\(Int(e.rect.midY * h))" + (fresh(e) && !old.isEmpty ? " (new)" : ""))
        }
        if let byteBudget, lines.reduce(0, { $0 + $1.utf8.count + 1 }) > byteBudget {
            let controls = Array(lines.dropFirst(2))
            let remaining = max(0, byteBudget - head.utf8.count - lines[1].utf8.count - 100)
            let selected = KumoroContextTrim.trim(lines: controls, goal: goal, maxBytes: remaining)
            let kept = Set(selected.lines)
            lines = Array(lines.prefix(2)) + controls.filter { kept.contains($0) }
        }
        let omitted = look.elements.count - (lines.count - 2)
        if omitted > 0 {
            lines.append("…\(omitted) less relevant elements not listed (their ids still work).")
        }
        if look.elements.isEmpty { lines.append("(nothing readable)") }
        return lines.joined(separator: "\n")
    }
}
