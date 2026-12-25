import Foundation

/// Text recognition reads the same words a little differently from look to look ("Speedv", "• Speedv"; "→", "c").
/// That isn't a change on screen: it hid real changes in the notes and sent finished work back for another check.
enum KumoroNoise {
    /// Letters and digits only.
    static func core(_ s: String) -> [Character] { s.lowercased().filter { $0.isLetter || $0.isNumber } }

    /// A stray mark or a single letter: an icon that was read as text.
    static func junk(_ s: String) -> Bool {
        let c = core(s)
        return c.isEmpty || c.count == 1 && c[0].isLetter
    }

    /// The same words, each give or take a misread letter in six. Judged word by word, so a long line can't hide a
    /// changed one ("Dark mode is on" and "… off"), and numbers must match exactly, sign and point included: a price or
    /// a count that really changed must never be taken for noise.
    static func same(_ a: String, _ b: String) -> Bool {
        func words(_ s: String) -> [String] { s.lowercased().split(whereSeparator: \.isWhitespace).map(String.init).filter { !junk($0) } }
        func number(_ w: String) -> String { w.filter { $0.isNumber || ".,-−%".contains($0) }.trimmingCharacters(in: CharacterSet(charactersIn: ".,")) }
        let x = words(a), y = words(b)
        guard x.count == y.count else { return core(a) == core(b) && !a.contains(where: \.isNumber) }
        return zip(x, y).allSatisfy { p, q in
            if p.contains(where: \.isNumber) || q.contains(where: \.isNumber) { return number(p) == number(q) && core(p).filter(\.isLetter) == core(q).filter(\.isLetter) }
            let m = core(p), n = core(q)
            if m == n { return true }
            // "un-", "in-" and "dis-" turn a word round; they're never a misreading.
            for prefix in ["un", "in", "dis", "im", "non"] where String(n) == prefix + String(m) || String(m) == prefix + String(n) { return false }
            let slack = max(m.count, n.count) / 6
            return slack > 0 && abs(m.count - n.count) <= slack && distance(m, n, within: slack) <= slack
        }
    }

    /// Close enough to be a misread or shortened copy of a label that is listed anyway.
    private static func near(_ a: [Character], _ b: [Character]) -> Bool {
        let slack = max(a.count, b.count) / 6
        return a == b || slack > 0 && abs(a.count - b.count) <= slack && distance(a, b, within: slack) <= slack
    }

    /// Recognised text that is only a control's own label, perhaps cut short ("Sig" of "Sign up") or misread.
    static func repeats(_ text: String, label: String) -> Bool {
        let t = core(text), l = core(label)
        guard !t.isEmpty, !l.isEmpty else { return t.isEmpty }
        if String(l).contains(String(t)) || String(t).contains(String(l)) { return true }
        return near(t, l) || t.count >= 6 && l.count > t.count && near(t, Array(l.prefix(t.count)))
    }

    /// See `KumoroExactText`.
    static func exact(_ read: String, in source: String) -> String? { KumoroExactText(source).words(for: read) }

    /// Edit distance, given up as soon as it must exceed `limit`.
    static func distance(_ a: [Character], _ b: [Character], within limit: Int) -> Int {
        guard !a.isEmpty, !b.isEmpty else { return max(a.count, b.count) }
        var row = Array(0...b.count)
        for i in 1...a.count {
            var diagonal = row[0], best = i
            row[0] = i
            for j in 1...b.count {
                let next = min(row[j] + 1, row[j - 1] + 1, diagonal + (a[i - 1] == b[j - 1] ? 0 : 1))
                diagonal = row[j]
                row[j] = next
                best = min(best, next)
            }
            if best > limit { return best }
        }
        return row[b.count]
    }
}

/// Words an app reported itself, indexed once so each recognised line can be corrected from them quickly. Recognition
/// turned "1000" into "108", and Kumoro then reported that prices had changed.
struct KumoroExactText {
    private let words: [Substring]
    private let cores: [[Character]]
    /// Where each word stands, by its letters and digits.
    private let places: [String: [Int]]

    init(_ source: String) {
        words = Array(source.split(whereSeparator: \.isWhitespace).prefix(4000))
        cores = words.map { KumoroNoise.core(String($0)) }
        var p: [String: [Int]] = [:]
        for (i, c) in cores.enumerated() where !c.isEmpty { p[String(c), default: []].append(i) }
        places = p
    }

    /// The words `read` is a slightly wrong reading of, or nil when none is close or two places fit equally well.
    func words(for read: String) -> String? {
        let parts = read.split(whereSeparator: \.isWhitespace).map { KumoroNoise.core(String($0)) }
        let want = parts.flatMap { $0 }, n = parts.count
        guard want.count >= 3, n > 0, !words.isEmpty else { return nil }
        let slack = max(1, want.count * 3 / 10)
        // A sign in front of a number is part of its meaning, and apps often keep it in a separate piece of text.
        func signed(_ s: String) -> Bool { s.range(of: #"[-−–+$€£₹¥(]\s?\d"#, options: .regularExpression) != nil }
        func numbers(_ s: String) -> [[Character]] { s.split(whereSeparator: \.isWhitespace).map { KumoroNoise.core(String($0)).filter(\.isNumber) }.filter { !$0.isEmpty } }
        // Most words are read right, so look only around the rarest of those. With none, only a label is searched.
        var starts = Set<Int>()
        let known = parts.indices.compactMap { i in places[String(parts[i])].map { (at: i, places: $0) } }.sorted { $0.places.count < $1.places.count }
        if known.isEmpty {
            guard words.count <= 12 else { return nil }
            starts = Set(words.indices)
        }
        for k in known.prefix(2) { for p in k.places.prefix(12) { starts.formUnion([p - k.at - 1, p - k.at, p - k.at + 1]) } }
        var best: (text: String, distance: Int, sized: Bool)?, tie = false
        var figures: [[[Character]]: Int] = [:]   // the numbers in each place that is close, and how close
        for start in starts.sorted() where start >= 0 {
            for size in [n, n - 1, n + 1] where size > 0 && start + size <= words.count {
                let c = cores[start..<(start + size)].flatMap { $0 }
                guard abs(c.count - want.count) <= slack else { continue }
                let d = KumoroNoise.distance(want, c, within: slack)
                guard d <= slack else { continue }
                let text = words[start..<(start + size)].joined(separator: " "), sized = size == n
                if sized { figures[numbers(text)] = min(d, figures[numbers(text)] ?? .max) }
                guard d <= best?.distance ?? .max else { continue }
                if let b = best, d == b.distance {
                    if b.sized && !sized { continue }                      // the same number of words is the likelier reading
                    if b.sized == sized { if text != b.text { tie = true }; continue }
                }
                best = (text, d, sized)
                tie = false
            }
        }
        guard !tie, let best, best.distance > 0 else { return nil }   // read right already: leave it, punctuation and all
        // About as close to another number: don't swap one for the other.
        if figures.values.filter({ $0 <= best.distance + 1 }).count > 1 { return nil }
        if signed(read), !signed(best.text) { return nil }
        if !best.sized, numbers(best.text).count < numbers(read).count { return nil }
        return best.text
    }
}
