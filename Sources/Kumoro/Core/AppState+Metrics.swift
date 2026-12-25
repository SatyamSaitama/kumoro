import Foundation

/// Local-only UX numbers, kept in the audit log on this Mac: how fast Kumoro reacts and starts answering, what
/// fails, how far the tour got. "How am I doing?" summarizes them. Nothing is sent anywhere.
extension AppState {
    func screenTiming(_ phase: String, since start: Date) {
        record("ux.screen." + phase, "ms=\(Int(max(0, Date().timeIntervalSince(start)) * 1000))")
    }

    // MARK: Timing a request

    /// You pressed the talk keys, held the notch or sent a message.
    func uxRequestStarted(_ kind: String) {
        uxRequest = UXRequest(kind: kind, at: Date())
    }

    /// The first visible or audible sign it heard you (mic open, message in the chat, the eye thinking).
    func uxReacted() {
        guard var r = uxRequest, !r.reacted else { return }
        r.reacted = true
        uxRequest = r
        record("ux.reaction", "ms=\(Int(Date().timeIntervalSince(r.at) * 1000)) kind=\(r.kind)")
    }

    /// The first word of the answer (on screen or spoken).
    func uxFirstWord() {
        guard var r = uxRequest, !r.worded else { return }
        r.worded = true
        uxRequest = r
        let ms = Int(Date().timeIntervalSince(r.at) * 1000)
        guard ms < 5 * 60_000 else { return }   // a stale start (you never asked anything after it)
        record("ux.first_word", "ms=\(ms) kind=\(r.kind)")
    }

    /// From Speech: the mic opening is the reaction; speaking is the first word.
    func speechStateChanged(_ s: VoiceState) {
        if s == .listening { uxReacted() }
        if s == .speaking { uxFirstWord() }
    }

    // MARK: "How am I doing?"

    // Not "how are you doing": that's small talk.
    static let reportPhrases = ["how am i doing", "how are you performing", "how fast are you",
                                "show me your stats", "your stats", "ux report"]

    static func isReportRequest(_ text: String) -> Bool {
        let t = text.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " ,.!?"))
        return reportPhrases.contains { t == $0 || t.hasSuffix(" " + $0) }
    }

    /// The numbers from the audit log over the last `days` days, in plain words.
    nonisolated static func uxReport(_ events: [AuditEvent], now: Date = Date(), days: Double = 7) -> String {
        let recent = events.filter { now.timeIntervalSince($0.date) <= days * 86_400 }
        guard recent.contains(where: { $0.event.hasPrefix("ux.") }) else { return "Not enough to go on yet — ask me a few things first." }
        func ms(_ name: String) -> [Int] {
            recent.filter { $0.event == name }.compactMap { e in
                e.detail.split(separator: " ").first { $0.hasPrefix("ms=") }.flatMap { Int($0.dropFirst(3)) }
            }.sorted()
        }
        func median(_ v: [Int]) -> Int? { v.isEmpty ? nil : v[v.count / 2] }
        func p90(_ v: [Int]) -> Int? { v.isEmpty ? nil : v[min(v.count - 1, Int(Double(v.count) * 0.9))] }
        func secs(_ m: Int) -> String { m < 1000 ? "\(m) ms" : String(format: "%.1f s", Double(m) / 1000) }

        var lines: [String] = []
        let reactions = ms("ux.reaction"), words = ms("ux.first_word")
        if let m = median(reactions) {
            lines.append("Reacting: \(secs(m)) typically\(reactions.count > 4 ? ", \(secs(p90(reactions)!)) at worst (90%)" : "") over \(reactions.count) requests.")
        }
        if let m = median(words) {
            lines.append("First word of an answer: \(secs(m)) typically\(words.count > 4 ? ", \(secs(p90(words)!)) at worst (90%)" : "").")
        }
        for (phase, name) in [("capture", "Capture"), ("read", "Reading controls and text"),
                              ("first_delta", "First model output"), ("first_mark", "First visual cue"), ("model", "Full model response"),
                              ("actions", "Actions"), ("settle", "Waiting for the screen")] {
            let samples = ms("ux.screen." + phase)
            if let value = median(samples) {
                lines.append("\(name) took \(secs(value)) typically over \(samples.count) rounds.")
            }
        }
        // Failures by kind: "request.failed" → "request".
        var failures: [String: Int] = [:]
        for e in recent where e.event.hasSuffix("failed") || e.event.hasSuffix(".error") || e.event.hasSuffix("unavailable") || e.event.hasSuffix("_exit") {
            failures[e.event.split(separator: ".").first.map(String.init) ?? e.event, default: 0] += 1
        }
        if failures.isEmpty {
            lines.append("No failures.")
        } else {
            lines.append("Failures: " + failures.sorted { $0.value > $1.value }.map { "\($0.key) \($0.value)" }.joined(separator: ", ") + ".")
        }
        let hangs = ms("hang")
        if !hangs.isEmpty { lines.append("Froze \(hangs.count) time\(hangs.count == 1 ? "" : "s") (longest \(secs(hangs.last!))).") }
        if recent.contains(where: { $0.event.hasPrefix("last_run.") }) { lines.append("Quit unexpectedly since last week.") }
        if let step = recent.last(where: { $0.event.hasPrefix("onboarding.") }) {
            lines.append(step.event == "onboarding.done" ? "Tour finished." : "Tour reached: \(step.detail).")
        }
        return "Last \(Int(days)) days (on this Mac only):\n" + lines.map { "• \($0)" }.joined(separator: "\n")
    }

    /// Typed: the report is the answer. Spoken: one line, with the full report put in the chat.
    func answerUXReport(fromVoice: Bool) -> String {
        let report = Self.uxReport(audit)
        guard fromVoice else { return report }
        let convID = talkConversationID()
        mutateConversation(convID) { $0.messages.append(Message(role: .coordinator, authorName: "Kumoro", text: report)) }
        scheduleSave()
        let words = report.split(separator: "\n").dropFirst().first.map { String($0.dropFirst(2)) }
        return words.map { "\($0) The rest is in the chat." } ?? report
    }
}

/// One request being timed.
struct UXRequest {
    var kind: String
    var at: Date
    var reacted = false
    var worded = false
}
