import CoreGraphics
import Foundation

/// Element numbers that stay with a thing for as long as it stays on screen during one task. Numbering by position
/// gave a third of everything a new number at each look, because one stray bit of recognised text shifts all that
/// follow; a model mixing two lists then pressed the wrong buttons.
///
/// The baseline is the last list the model was shown (`commit`, called by the session alone). Every other reading (a
/// recheck before a send, a prepared or timed-out look) is numbered against it and changes nothing.
struct KumoroNumbering {
    private struct Shown { let id: Int; let name: String; let rect: CGRect; let handle: AXHandle? }
    private var app = ""
    private var shown: [Shown] = []
    private var next = 1
    /// Points. Under half a menu row, so a list that moved by one row never matches by place.
    static let slack: CGFloat = 8

    /// A scroll area's text also says how far down it is; that isn't its name.
    static func name(_ text: String) -> String {
        guard text.hasPrefix("[scroll area]") else { return text }
        return text.replacingOccurrences(of: #"\s*(?:— )?(?:at the top|at the bottom|\d+% down)$"#, with: "", options: .regularExpression)
    }

    /// The model is being shown this list. Numbers are never used again for something else within a task.
    mutating func commit(_ look: KumoroLook) {
        app = look.app
        shown = look.elements.compactMap { e in
            Int(e.id.dropFirst()).map {
                Shown(id: $0, name: Self.name(e.text), rect: look.viewport.global(normalized: e.rect), handle: e.handle)
            }
        }
        next = max(next, (shown.map(\.id).max() ?? 0) + 1)
    }

    /// `elements` in the same order, with steady numbers. The same reading always gets the same numbers.
    func number(_ elements: [ScreenElement], in viewport: KumoroViewport, app current: String) -> [ScreenElement] {
        let old = current == app ? shown : []
        let now = elements.map { (name: Self.name($0.text), rect: viewport.global(normalized: $0.rect)) }
        var ids = [Int?](repeating: nil, count: elements.count)
        var taken = Set<Int>()   // indices into `old`
        func gap(_ i: Int, _ j: Int) -> CGFloat {
            max(abs(now[i].rect.midX - old[j].rect.midX), abs(now[i].rect.midY - old[j].rect.midY))
        }
        /// The same thing just before or just after it in the list.
        func beside(_ i: Int, _ j: Int) -> Bool {
            if now[i].name.hasPrefix("[scroll area]") { return true }   // its neighbours scroll
            if i > 0, j > 0, now[i - 1].name == old[j - 1].name { return true }
            return i + 1 < now.count && j + 1 < old.count && now[i + 1].name == old[j + 1].name
        }
        // 1. The same Accessibility control, wherever it moved. A list that reuses a row for other content (same
        //    control, other words, other place) shows a new thing.
        for i in elements.indices {
            guard let h = elements[i].handle else { continue }
            let found = old.indices.first { j in
                !taken.contains(j) && old[j].handle == h && (old[j].name == now[i].name || gap(i, j) <= Self.slack)
            }
            if let j = found { ids[i] = old[j].id; taken.insert(j) }
        }
        // 2. Otherwise the same words in the same place. Twins ("Pro" twice) keep their numbers only when none was
        //    matched by identity, all are still in place and each is beside the same thing. Any doubt: new numbers.
        let oldByName = Dictionary(grouping: old.indices, by: { old[$0].name })
        for (name, group) in Dictionary(grouping: elements.indices, by: { now[$0].name }) {
            guard let before = oldByName[name] else { continue }
            let twins = group.count > 1 || before.count > 1
            if twins, group.count != before.count || !taken.isDisjoint(with: before) { continue }
            var pairs: [(new: Int, old: Int)] = []
            for i in group where ids[i] == nil {
                let free = before.filter { j in
                    !taken.contains(j) && !pairs.contains(where: { $0.old == j }) && gap(i, j) <= Self.slack
                }
                if let j = free.min(by: { gap(i, $0) < gap(i, $1) }) { pairs.append((new: i, old: j)) }
            }
            if twins, pairs.count != group.count || !pairs.allSatisfy({ beside($0.new, $0.old) }) { continue }
            for p in pairs { ids[p.new] = old[p.old].id; taken.insert(p.old) }
        }
        var fresh = next
        return elements.indices.map { i in
            var e = elements[i]
            if let id = ids[i] { e.id = id } else { e.id = fresh; fresh += 1 }
            return e
        }
    }
}
