import CoreGraphics
import Foundation

/// Types a passage shown on screen into whatever has keyboard focus, as one live loop (see `KumoroLive`): typing
/// tests (Monkeytype, keybr, typing trainers) and any "type out the text on the screen" task in the same window.
/// It reads the passage with on-device text recognition and types it without stopping, re-reading as new lines
/// arrive. No model in the loop.
///
/// It keeps its place by words, not by the caret: the last words it typed are found again in each reading, and only
/// what follows them is new. A word is typed once two readings agree on it, so a line caught mid-scroll is skipped.
final class KumoroTypingPassage: KumoroRealtimeSkill {
    let name = "typing test"
    /// Re-read this often while typing.
    var readEvery: TimeInterval = 0.15
    /// Passage gone or unchanged this long after typing: the task is over.
    var doneAfter: TimeInterval = 1.6
    /// Readings can lag: the first one is of the whole window.
    var readTolerance: TimeInterval { 2.5 }

    var keys = KumoroKeyQueue()
    var keyHold: TimeInterval { keys.hold }
    private(set) var typed: [String] = []
    private(set) var sent = 0
    private(set) var lostReads = 0
    private var agreement = KumoroAgreement<String>()
    private var lastRead = -Double.infinity
    private var lastNew: TimeInterval?
    private var passageSeen: TimeInterval?
    private var end: String?
    /// A click asked for by a focus prompt ("Click anywhere to focus the window"), in frame fractions.
    private var pendingClick: CGPoint?
    private var focusClicks = 0
    /// Where the passage is, relative to the frame (nil: read everything).
    private(set) var area: CGRect?
    /// The passage's text size, relative to the whole frame, once found.
    private var textHeight: CGFloat?
    private var log = KumoroLiveLog()
    var events: [String] { log.events }

    var summary: String { "\(typed.count) words, \(sent) keys" + (lostReads > 0 ? ", \(lostReads) readings without a match" : "") }

    func didPress(_ key: Character) { sent += 1 }

    func process(_ frame: KumoroFrame, now: TimeInterval) -> [KumoroRealtimeAction] {
        guard end == nil, now - lastRead >= readEvery else { return [] }
        lastRead = now
        log.add(now, "first frame, reading", onceKey: "frame")
        return [.read(area ?? CGRect(x: 0, y: 0, width: 1, height: 1))]
    }

    func tick(now: TimeInterval) -> [KumoroRealtimeAction] {
        if let end { return [.finish(end)] }
        // Over once the passage is gone (results showing) or nothing new came for a while.
        if keys.isEmpty, !typed.isEmpty, let lastNew, now - max(lastNew, keys.last?.at ?? 0) > doneAfter,
           now - (passageSeen ?? 0) > doneAfter / 2 || now - lastNew > doneAfter * 2.5 {
            end = "Typed \(typed.count) words."
            return [.finish(end!)]
        }
        if let p = pendingClick { pendingClick = nil; return [.click(p)] }
        guard let press = keys.next(now: now) else { return [] }
        log.add(now, "first key", onceKey: "key")
        return [press]
    }

    /// One word as it can be typed: lowercase letters, digits and the semicolon (what the key map sends).
    static func clean(_ raw: Substring) -> String {
        String(raw.lowercased().filter { ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == ";" })
    }

    /// The passage: the tallest run of lines that read as running words (menus and buttons are shorter or smaller).
    /// Once its text size is known (`lineHeight`, relative to this reading), a short line in that size counts too:
    /// the last word of a test can sit alone on its line.
    static func passage(_ lines: [(text: String, box: CGRect)], lineHeight: CGFloat? = nil) -> (words: [String], box: CGRect)? {
        let wordy = lines.filter { line in
            let parts = line.text.split(separator: " ")
            let letters = line.text.filter(\.isLetter).count
            let long = parts.count >= 3 || lineHeight.map { line.box.height >= $0 * 0.7 && line.box.height <= $0 * 1.4 && !parts.isEmpty } == true
            return long && letters * 10 >= line.text.filter { !$0.isWhitespace }.count * 8
        }
        guard let tallest = lineHeight ?? wordy.map(\.box.height).max(), tallest > 0 else { return nil }
        let rows = wordy.filter { $0.box.height >= tallest * 0.7 }.sorted { $0.box.minY < $1.box.minY }
        // Blocks split at big vertical gaps; the passage is the block with the most words (not the first one from
        // the top, which can be a tab bar, a banner or a menu).
        var blocks: [[(text: String, box: CGRect)]] = []
        for row in rows {
            if let prev = blocks.last?.last, row.box.minY - prev.box.maxY <= tallest * 2.2 { blocks[blocks.count - 1].append(row) }
            else { blocks.append([row]) }
        }
        func wordsIn(_ b: [(text: String, box: CGRect)]) -> [String] { b.flatMap { $0.text.split(separator: " ").map(clean) }.filter { !$0.isEmpty } }
        guard let block = blocks.max(by: { wordsIn($0).count < wordsIn($1).count }) else { return nil }
        let words = wordsIn(block)
        guard words.count >= (lineHeight == nil ? 3 : 1) else { return nil }
        return (words, block.dropFirst().reduce(block[0].box) { $0.union($1.box) })
    }

    static func after(_ typed: [String], in visible: [String]) -> [String]? {
        KumoroLive.after(typed, in: visible, same: KumoroLive.sameWord)
    }

    /// A line asking to click or press a key to focus the page or window.
    static func focusPrompt(_ text: String) -> Bool {
        let t = text.lowercased()
        return t.contains("to focus") || (t.contains("focus") && (t.contains("click") || t.contains("press")))
    }

    func read(_ lines: [(text: String, box: CGRect)], in region: CGRect, now: TimeInterval) {
        // The window lost focus (blurred words, "Click anywhere to focus the window"): a key can't reach it, a click
        // on the prompt itself does. Twice at most, then fall back to the arrow key.
        if end == nil, focusClicks < 2, pendingClick == nil, let prompt = lines.first(where: { Self.focusPrompt($0.text) }) {
            focusClicks += 1
            pendingClick = CGPoint(x: region.minX + prompt.box.midX * region.width, y: region.minY + prompt.box.midY * region.height)
            area = nil; textHeight = nil
            log.add(now, "focus prompt seen, clicking it")
            return
        }
        read(lines, now: now)
    }

    func read(_ lines: [(text: String, box: CGRect)], now: TimeInterval) {
        guard end == nil else { return }
        log.add(now, "first reading back (\(lines.count) lines)", onceKey: "reading")
        if lines.contains(where: { KumoroGameText.isRoundEnd($0.text) }) { end = "The test ended."; return }
        // "Click here or press any key to focus": an arrow key focuses the page without typing anything.
        if lines.contains(where: { Self.focusPrompt($0.text) }) {
            if keys.pending.first != "→" { keys.first("→"); log.add(now, "focus prompt seen") }
            return
        }
        let region = area ?? CGRect(x: 0, y: 0, width: 1, height: 1)
        let known = textHeight.map { $0 / max(0.001, region.height) }
        guard let found = Self.passage(lines, lineHeight: known) else {
            log.add(now, "no passage in reading")
            // Gone (results showing, or it moved): look at the whole frame again.
            if !typed.isEmpty, keys.isEmpty, let lastNew, now - lastNew > 0.6 { area = nil; textHeight = nil }
            return
        }
        passageSeen = now
        log.add(now, "passage found (\(found.words.count) words)", onceKey: "passage")
        // Next time read just around the passage (faster), with room for lines arriving below.
        let lineHeight = known ?? lines.filter { found.box.intersects($0.box) }.map(\.box.height).max() ?? 0.05
        textHeight = lineHeight * region.height
        area = KumoroLive.around(found.box, in: region, lineHeight: lineHeight)
        guard let fresh = Self.after(typed, in: found.words) else {
            lostReads += 1
            log.add(now, "lost place (\(found.words.count) words seen)")
            // Everything typed and the page moved on (results, a new screen): that's the end, not a lost place.
            if lostReads >= 8 {
                end = keys.isEmpty && typed.count >= 10 ? "Typed \(typed.count) words." : "Lost my place in the passage after \(typed.count) words."
            }
            return
        }
        let words = agreement.confirm(fresh, same: KumoroLive.sameWord)
        guard !words.isEmpty else {
            if !fresh.isEmpty { log.add(now, "readings disagree (\(fresh.count) new)") }
            return
        }
        typed += words
        keys.add(words.joined(separator: " ") + " ")
        lastNew = now
    }
}
