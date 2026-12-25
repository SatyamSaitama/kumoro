import AppKit
import AVFoundation
import Foundation
import Speech

/// Health check, recall over your own data, habit suggestions, and the replay log.
extension AppState {
    // MARK: - Commands

    static let healthPhrases = ["health check", "check yourself", "diagnose yourself", "run diagnostics", "are you working properly", "self check"]
    static let recallPrefixes = ["what did ", "search my notes for ", "search my stuff for ", "find in my notes ", "recall ", "what do i know about ",
                                 "remind me what ", "when did i ", "where did i write ", "look through my notes for "]
    static let habitAcceptPhrases = ["set that up", "yes set that up", "set it up", "automate that", "do that every day"]
    static let wakeOffPhrases = ["turn off the wake word", "turn off wake word", "disable the wake word", "disable wake word",
                                 "stop listening for the wake word", "stop listening for me", "stop listening all the time", "wake word off"]
    static let wakeOnPhrases = ["turn on the wake word", "turn on wake word", "enable the wake word", "enable wake word", "wake word on"]

    static func looksLikePowerCommand(_ text: String) -> Bool {
        let t = text.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " ,.!?"))
        return healthPhrases.contains { t.contains($0) } || habitAcceptPhrases.contains { t == $0 }
            || wakeOffPhrases.contains { t.contains($0) } || wakeOnPhrases.contains { t.contains($0) }
            || t == "check the replays" || isRecallRequest(t) || isCapabilityQuestion(t) || isReportRequest(t)
    }

    /// "What did Priya say about the budget", "search my notes for pricing" — but not questions about the screen or the web.
    static func isRecallRequest(_ t: String) -> Bool {
        guard recallPrefixes.contains(where: { t.hasPrefix($0) }) else { return false }
        if t.hasPrefix("what did ") {
            // Only "what did <someone> say/write/mention/decide …", not "what did you do" or "what did I miss".
            return [" say", " write", " mention", " decide", " agree", " promise", " ask", " tell", " send"].contains { t.contains($0) }
                && !t.hasPrefix("what did you") && !t.contains("on screen") && !t.contains("this page")
        }
        return true
    }

    /// True when handled.
    func handlePowerCommand(_ text: String, fromVoice: Bool = false, reply: (String) -> Void) async -> Bool {
        let t = text.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " ,.!?"))
        if Self.healthPhrases.contains(where: { t.contains($0) }) {
            reply("Running a health check…")
            reply(await healthCheck())
            return true
        }
        if Self.isReportRequest(t) {
            reply(answerUXReport(fromVoice: fromVoice))
            return true
        }
        if Self.isCapabilityQuestion(t) {
            reply(answerCapabilities(fromVoice: fromVoice))
            return true
        }
        if Self.wakeOffPhrases.contains(where: { t.contains($0) }) {
            settings.wakeWordEnabled = false
            wakeWord.stop()
            reply("Okay, the wake word is off. Hold your talk keys when you need me.")
            return true
        }
        if Self.wakeOnPhrases.contains(where: { t.contains($0) }) {
            settings.wakeWordEnabled = true
            reply("The wake word is on. Say “\(settings.wakePhrase.isEmpty ? "hey kumoro" : settings.wakePhrase)” any time.")
            return true
        }
        if Self.habitAcceptPhrases.contains(t), let s = habitSuggestions.first {
            acceptHabit(s)
            reply("Done — \(s.scheduleText.prefix(1).lowercased() + s.scheduleText.dropFirst()) I'll \(s.prompt).")
            return true
        }
        if t == "check the replays" {
            reply(ReplayLog.check(dir: replayDir))
            return true
        }
        if Self.isRecallRequest(t) {
            reply(await recall(text))
            return true
        }
        return false
    }

    // MARK: - Health check

    /// Checks everything the assistant depends on and says what's broken and how to fix it.
    func healthCheck() async -> String {
        var ok: [String] = [], bad: [String] = []
        func check(_ pass: Bool, _ good: String, _ fix: String) { if pass { ok.append(good) } else { bad.append(fix) } }

        check(AXIsProcessTrusted(), "Accessibility",
              "Accessibility is off, so I can't click or type. Turn it on in System Settings › Privacy & Security › Accessibility.")
        check(CGPreflightScreenCaptureAccess(), "Screen Recording",
              "Screen Recording is off, so I can't see your screen. Turn it on in System Settings › Privacy & Security › Screen Recording, then reopen me.")
        check(AVCaptureDevice.authorizationStatus(for: .audio) == .authorized, "Microphone",
              "The microphone isn't allowed, so I can't hear you. Turn it on in System Settings › Privacy & Security › Microphone.")
        let speechOK = SFSpeechRecognizer.authorizationStatus() == .authorized
        let onDevice = SFSpeechRecognizer(locale: .current)?.supportsOnDeviceRecognition ?? false
        check(speechOK && onDevice, "Speech recognition (on this Mac)",
              speechOK ? "On-device speech recognition isn't available for your language, so voice may not work offline."
                       : "Speech Recognition isn't allowed. Turn it on in System Settings › Privacy & Security › Speech Recognition.")

        // The model: reachable, answering, and how fast.
        if case .success(let (p, m, _)) = resolve(.screen) {
            let t0 = Date()
            do {
                // Room for models that think before answering (Qwen, gpt-oss): their thinking counts against the limit.
                let c = try await ModelGateway.complete(p, model: m, messages: [ModelGateway.message(p.kind, role: "user", content: "Reply with just: OK")],
                                                        reasoningEffort: "none", maxTokens: 256)
                let ms = Int(Date().timeIntervalSince(t0) * 1000)
                check(!c.content.isEmpty || !c.reasoning.isEmpty, "Model \(m) answers (\(ms) ms)",
                      "The model \(m) answered with nothing — try reloading it in LM Studio.")
                if ms > 8000 { bad.append("The model is slow (\(ms / 1000) s for a one-word answer). A smaller model or Lean mode would help.") }
            } catch {
                bad.append("The model \(m) isn't working: \(Self.modelErrorSpoken(error))")
            }
            // LM Studio: enough context per request?
            if p.isLocal, p.kind == .openAICompatible,
               let loaded = await ModelPinner.psJSON().first(where: { ($0["modelKey"] as? String) == m || ($0["identifier"] as? String) == m }) {
                let ctx = loaded["contextLength"] as? Int ?? 0, par = max(1, loaded["parallel"] as? Int ?? 1)
                check(ctx / par >= 16_000, "Context \(ctx / par) tokens per request",
                      "\(m) has only \(ctx / par) tokens per request (\(ctx) split across \(par) slots) — screen prompts need more. Reopen me to reload it with one slot.")
            }
        } else {
            bad.append("No model is set up. Pick one in Settings › Models (LM Studio or Ollama must be running).")
        }

        if settings.wakeWordEnabled {
            check(wakeWord.running || wakeWord.problem == nil, "Wake word listening",
                  "The wake word can't listen: \(wakeWord.problem ?? "unknown reason").")
        }
        if settings.morningBriefingTime.isEmpty == false || settings.meetingHeadsUp {
            check(CalendarBridge.hasEventAccess, "Calendar", "Calendar access is off, so briefings and meeting heads-ups skip your events. Say “what's my next meeting” once to allow it.")
        }
        check(MailBridge.isRunning, "Mail is open", "Mail isn't open, so I can't read or draft email. Open Mail if you want email features.")
        check(MemoryGuard.shared.level == .normal, "Memory is fine", "Your Mac is low on memory — close some apps or pick a smaller model.")
        if let free = try? workspaceURL.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage {
            check(free > 2_000_000_000, "Disk space", "Less than 2 GB free on disk — models and notes may fail to save.")
        }

        record("health.check", "ok=\(ok.count) problems=\(bad.count)")
        let convID = ensureConversation()
        let report = "Health check: \(ok.count) of \(ok.count + bad.count) fine.\n\n"
            + ok.map { "✓ \($0)" }.joined(separator: "\n") + (bad.isEmpty ? "" : "\n\n" + bad.map { "✗ \($0)" }.joined(separator: "\n"))
        mutateConversation(convID) { $0.messages.append(Message(role: .coordinator, authorName: "Kumoro", text: report)) }
        scheduleSave()
        if bad.isEmpty { return "All \(ok.count) checks passed. Everything's working." }
        return "\(ok.count) of \(ok.count + bad.count) checks passed. " + bad.prefix(3).joined(separator: " ")
            + (bad.count > 3 ? " There's more in the chat." : "")
    }

    // MARK: - Recall over your own data

    /// Answers from your own notes, meetings, chats, memories, recent mail and documents — nothing leaves the Mac
    /// unless your model is a hosted one.
    func recall(_ question: String) async -> String {
        let q = question.lowercased()
        let stop: Set<String> = ["what", "did", "say", "about", "the", "and", "for", "search", "my", "notes", "stuff", "find", "recall", "know",
                                 "remind", "me", "when", "where", "write", "wrote", "said", "look", "through", "that", "this", "with", "was", "were"]
        let keywords = Set(q.split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count > 2 && !stop.contains($0) })
        guard !keywords.isEmpty else { return "What should I look for?" }

        var chunks: [(source: String, text: String)] = []
        func add(_ source: String, _ text: String) {
            for para in text.components(separatedBy: "\n\n") where para.count > 20 { chunks.append((source, String(para.prefix(1500)))) }
        }
        // Meeting notes and other notes in the workspace.
        let fm = FileManager.default
        for dir in ["Meetings", "Notes", "Results"] {
            let d = workspaceURL.appendingPathComponent(dir)
            for f in (try? fm.contentsOfDirectory(at: d, includingPropertiesForKeys: nil)) ?? [] where ["md", "txt"].contains(f.pathExtension) {
                if let s = try? String(contentsOf: f, encoding: .utf8) { add(f.deletingPathExtension().lastPathComponent, String(s.prefix(60_000))) }
            }
        }
        // Chats, memories, follow-ups.
        for c in conversations.suffix(40) {
            for m in c.messages.suffix(60) where !m.text.isEmpty { chunks.append(("Chat “\(c.title)” \(m.createdAt.formatted(date: .abbreviated, time: .omitted))", String(m.text.prefix(1500)))) }
        }
        for m in memories { chunks.append(("Something you told me", m.text)) }
        for f in followUps { chunks.append(("Follow-up", "\(f.text) — \(f.person) (\(f.source))")) }
        // Recent mail (only if Mail is open).
        for m in MailBridge.unread(limit: 20) + MailBridge.sent(days: 14, limit: 20) {
            chunks.append(("Email from \(m.sender): \(m.subject)", "\(m.subject). \(m.snippet)"))
        }
        // Documents Spotlight finds for the keywords.
        for url in await Self.spotlight(keywords.sorted { $0.count > $1.count }.prefix(3).joined(separator: " "), limit: 4) {
            if let s = await DocumentReader.text(url, limit: 20_000) { add(url.lastPathComponent, s) }
        }

        // Keep the passages that mention the most keywords.
        let scored = chunks.map { c -> (Int, (source: String, text: String)) in
            let l = c.text.lowercased()
            return (keywords.filter { l.contains($0) }.count, c)
        }.filter { $0.0 > 0 }.sorted { $0.0 > $1.0 }
        guard !scored.isEmpty else { return "I couldn't find anything about that in your notes, meetings, chats or recent mail." }
        var budget = 14_000
        var context: [String] = []
        for (_, c) in scored where budget > 0 {
            context.append("[\(c.source)]\n\(c.text)")
            budget -= c.text.count
        }
        record("recall", "keywords=\(keywords.count) passages=\(context.count)")
        return await askModel(system: """
            You answer the user's question only from their own notes, meetings, chats and mail below. Say where it came from \
            ("in Tuesday's design review…"). If the passages don't answer it, say you couldn't find it — never guess. Two or \
            three spoken sentences, no markdown.
            """, "Question: \(question)\n\nPassages:\n\n" + context.joined(separator: "\n\n---\n\n"))
            ?? "I found some notes but couldn't reach the model to read them."
    }

    /// Spotlight search for documents (not apps or mail), newest first.
    static func spotlight(_ query: String, limit: Int) async -> [URL] {
        await withCheckedContinuation { (c: CheckedContinuation<[URL], Never>) in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
            p.arguments = ["-onlyin", NSHomeDirectory(), query]
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = FileHandle.nullDevice
            p.terminationHandler = { _ in
                let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                let docs = ["pdf", "docx", "doc", "txt", "md", "rtf", "pages", "key", "pptx", "xlsx", "numbers"]
                let urls = out.split(separator: "\n").map { URL(fileURLWithPath: String($0)) }
                    .filter { docs.contains($0.pathExtension.lowercased()) && !$0.path.contains("/Library/") }
                c.resume(returning: Array(urls.prefix(limit)))
            }
            do { try p.run() } catch { c.resume(returning: []) }
        }
    }

    // MARK: - Habits

    /// Once a day: apps you open on most weekday mornings → an offer to open them for you.
    func findHabits() {
        guard settings.suggestHabits, settings.trackAppUsage else { return }
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        guard lastHabitCheck != today else { return }
        lastHabitCheck = today
        var days: [[String]] = []
        var firsts: [Int] = []
        for back in 1...7 {
            guard let day = cal.date(byAdding: .day, value: -back, to: today), !cal.isDateInWeekend(day) else { continue }
            let spans = appUsage.filter { cal.isDate($0.start, inSameDayAs: day) && cal.component(.hour, from: $0.start) >= 6 }.sorted { $0.start < $1.start }
            var apps: [String] = []
            for s in spans where !apps.contains(s.app) { apps.append(s.app); if apps.count == 4 { break } }
            if let f = spans.first { firsts.append(cal.component(.hour, from: f.start) * 60 + cal.component(.minute, from: f.start)) }
            if !apps.isEmpty { days.append(apps) }
        }
        guard let a = Self.habit(days: days, firstMinutes: firsts) else { return }
        let key = "habit.dismissed." + a.prompt.lowercased()
        guard !UserDefaults.standard.bool(forKey: key), !automations.contains(where: { $0.prompt.lowercased() == a.prompt.lowercased() }),
              !habitSuggestions.contains(where: { $0.prompt == a.prompt }) else { return }
        habitSuggestions.append(a)
        record("habit.suggested", a.prompt)
        showBubble("I noticed you usually \(a.prompt) on weekday mornings. Want me to do it at \(a.time)? Say “set that up”.", seconds: 12)
    }

    /// The routine in a week of mornings: apps in the first four of at least three days (≥2 of them), at the usual start time.
    nonisolated static func habit(days: [[String]], firstMinutes: [Int]) -> Automation? {
        guard days.count >= 3, !firstMinutes.isEmpty else { return nil }
        var counts: [String: Int] = [:]
        for d in days { for a in Set(d) { counts[a, default: 0] += 1 } }
        let ignore: Set<String> = ["Finder", "Kumoro", "System Settings", "loginwindow", "Spotlight"]
        let common = counts.filter { $0.value >= 3 && !ignore.contains($0.key) }.map(\.key).sorted()
        guard common.count >= 2 else { return nil }
        let m = firstMinutes.sorted()[firstMinutes.count / 2] / 5 * 5
        let list = common.count == 2 ? common.joined(separator: " and ")
            : common.dropLast().joined(separator: ", ") + " and " + (common.last ?? "")
        return Automation(prompt: "open \(list)", time: "\(m / 60):\(String(format: "%02d", m % 60))", days: [2, 3, 4, 5, 6], speak: false)
    }

    func acceptHabit(_ a: Automation) {
        habitSuggestions.removeAll { $0.id == a.id }
        automations.append(a)
        logActivity("Added automation: \(a.scheduleText) — \(a.prompt)")
        scheduleSave()
    }

    func dismissHabit(_ a: Automation) {
        habitSuggestions.removeAll { $0.id == a.id }
        UserDefaults.standard.set(true, forKey: "habit.dismissed." + a.prompt.lowercased())
    }

    /// "Slack, Mail and Calendar" → ["Slack", "Mail", "Calendar"].
    nonisolated static func appList(_ s: String) -> [String] {
        s.replacingOccurrences(of: " and ", with: ",").split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "."))) }.filter { !$0.isEmpty }
    }

    static func openApp(_ name: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        p.arguments = ["-a", name]
        try? p.run()
    }

    // MARK: - Replay log

    var replayDir: URL { workspaceURL.appendingPathComponent("Replays") }

    /// One line per round: what it saw (text elements), what the model said, what it made of it. Local only, 7 days.
    func recordReplay(goal: String, round: Int, elements: [ScreenElement], raw: String, normalized: String, actions: Int) {
        guard settings.recordReplays, !persistenceDisabled, !ScreenPrivacy.paused else { return }
        let entry: [String: Any] = [
            "at": ISO8601DateFormatter().string(from: Date()), "goal": goal, "round": round,
            "elements": elements.prefix(150).map { e -> [String: Any] in
                ["id": e.id, "text": e.text,
                 "box": [Int(e.rect.minX * 1000), Int(e.rect.minY * 1000), Int(e.rect.maxX * 1000), Int(e.rect.maxY * 1000)]]
            },
            "raw": String(raw.prefix(20_000)), "normalized": String(normalized.prefix(20_000)), "actions": actions,
        ]
        ReplayLog.append(entry, dir: replayDir)
    }
}

/// The replay log: append, prune, and re-check recorded replies against today's parsing (catches regressions like a
/// reply whose actions used to run and now don't).
enum ReplayLog {
    static func append(_ entry: [String: Any], dir: URL) {
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        let file = dir.appendingPathComponent("\(f.string(from: Date())).jsonl")
        guard var line = try? JSONSerialization.data(withJSONObject: entry) else { return }
        line.append(0x0A)
        if let h = try? FileHandle(forWritingTo: file) {
            h.seekToEndOfFile(); h.write(line); try? h.close()
        } else {
            try? line.write(to: file)
        }
        // Keep a week.
        let cutoff = Date().addingTimeInterval(-7 * 86_400)
        for old in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
            if let d = try? old.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, d < cutoff { try? fm.removeItem(at: old) }
        }
    }

    /// Re-parses every recorded reply. Reports rounds where the actions found now differ from when it ran, and replies
    /// that still produce nothing usable.
    @MainActor static func check(dir: URL) -> String {
        let files = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "jsonl" }
        var total = 0, changed: [String] = [], unusable = 0
        for f in files {
            guard let text = try? String(contentsOf: f, encoding: .utf8) else { continue }
            for line in text.split(separator: "\n") {
                guard let e = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any], let raw = e["raw"] as? String else { continue }
                total += 1
                let now = AppState.actionsField(AppState.normalizeTalkJSON(raw)).count
                let then = e["actions"] as? Int ?? 0
                if now != then { changed.append("“\((e["goal"] as? String ?? "").prefix(50))” round \(e["round"] as? Int ?? 0): \(then) → \(now) actions") }
                if now == 0, AppState.stringField(AppState.normalizeTalkJSON(raw), "say") == nil { unusable += 1 }
            }
        }
        guard total > 0 else { return "No replays recorded yet." }
        var s = "Checked \(total) recorded rounds. "
        s += changed.isEmpty ? "Parsing matches what happened every time." : "\(changed.count) now parse differently: " + changed.prefix(5).joined(separator: "; ") + "."
        if unusable > 0 { s += " \(unusable) replies still give nothing usable." }
        return s
    }
}
