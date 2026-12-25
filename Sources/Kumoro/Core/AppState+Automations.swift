import AppKit
import Foundation

/// A prompt that runs on a schedule: "every weekday at 9, summarize my email". (From OpenClicky's automations.)
struct Automation: Codable, Identifiable, Equatable {
    var id = UUID()
    var prompt: String
    /// "H:mm", 24-hour.
    var time: String
    /// Calendar weekdays (1 = Sunday … 7 = Saturday); empty = every day.
    var days: [Int] = []
    var enabled = true
    /// Say the result out loud (otherwise it lands in the chat quietly).
    var speak = true
    var lastRun: Date?

    var scheduleText: String {
        let d: String
        switch Set(days) {
        case []: d = "Every day"
        case [2, 3, 4, 5, 6]: d = "Weekdays"
        case [1, 7]: d = "Weekends"
        default: d = days.sorted().map { Calendar.current.shortWeekdaySymbols[($0 - 1) % 7] }.joined(separator: ", ")
        }
        return "\(d) at \(time)"
    }

    func isDue(_ now: Date, calendar cal: Calendar = .current) -> Bool {
        guard enabled else { return false }
        let c = cal.dateComponents([.hour, .minute, .weekday], from: now)
        let hm = time.split(separator: ":").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        guard hm.count == 2, hm[0] == c.hour, hm[1] == c.minute else { return false }
        if !days.isEmpty, let wd = c.weekday, !days.contains(wd) { return false }
        if let last = lastRun, now.timeIntervalSince(last) < 120 { return false }
        return true
    }

    /// "every weekday at 9am summarize my email", "each morning check my email", "every monday at 10:30 draft my standup".
    static func parse(_ text: String) -> Automation? {
        let t = text.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " .!?"))
        let pattern = #"^(?:please )?(?:every|each)\s+(day|morning|afternoon|evening|night|weekday|weekend|monday|tuesday|wednesday|thursday|friday|saturday|sunday)s?(?:\s+(?:at\s+)?(\d{1,2})(?::(\d{2}))?\s*(am|pm|a\.m\.|p\.m\.)?)?\s*[,:]?\s+(.+)$"#
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) else { return nil }
        func group(_ i: Int) -> String? { Range(m.range(at: i), in: t).map { String(t[$0]) } }
        guard let when = group(1), var prompt = group(5)?.trimmingCharacters(in: .whitespaces), prompt.count >= 3 else { return nil }
        if prompt.hasPrefix("to ") { prompt = String(prompt.dropFirst(3)) }
        var hour: Int, minute = Int(group(3) ?? "") ?? 0
        switch when {
        case "morning": hour = 8
        case "afternoon": hour = 13
        case "evening": hour = 18
        case "night": hour = 21
        default: hour = 9
        }
        if let h = group(2).flatMap({ Int($0) }) {
            hour = h
            let ampm = group(4)?.replacingOccurrences(of: ".", with: "")
            if ampm == "pm", hour < 12 { hour += 12 }
            if ampm == "am", hour == 12 { hour = 0 }
            if ampm == nil, ["evening", "night", "afternoon"].contains(when), hour < 12 { hour += 12 }
        }
        guard (0...23).contains(hour), (0...59).contains(minute) else { return nil }
        minute = max(0, minute)
        let weekdays = ["sunday": 1, "monday": 2, "tuesday": 3, "wednesday": 4, "thursday": 5, "friday": 6, "saturday": 7]
        let days: [Int] = when == "weekday" ? [2, 3, 4, 5, 6] : when == "weekend" ? [1, 7] : weekdays[when].map { [$0] } ?? []
        return Automation(prompt: prompt, time: "\(hour):\(String(format: "%02d", minute))", days: days)
    }
}

/// One stretch of time with an app in front.
struct AppUsageSpan: Codable, Equatable {
    var app: String
    var bundle: String?
    var start: Date
    var end: Date
}

extension AppState {
    // MARK: Wake word and ducking

    /// A quick timer (4×/s) for the wake-word listener and turning the volume down while you talk.
    func startVoiceAux() {
        wakeWord.onWake = { [weak self] command in self?.wakeWordHeard(command) }
        voiceAuxTimer?.invalidate()
        let t = Timer(timeInterval: 0.25, repeats: true) { _ in
            // Hop as a main-actor job: MainActor.assumeIsolated in run-loop timers crashed in the Swift runtime
            // (EXC_BAD_ACCESS in swift_task_isMainExecutorImpl), most often during microphone/device changes.
            Task { @MainActor in AppState.shared.voiceAuxTick() }
        }
        RunLoop.main.add(t, forMode: .common)
        voiceAuxTimer = t
    }

    func voiceAuxTick() {
        guard !persistenceDisabled else { return }
        let agent = KumoroSession.shared
        let standby = agent.wakeEnabled && !agent.wakeMuted
        let enabled = (standby || (!Edition.kumoroOnly && !agent.wakeEnabled && settings.wakeWordEnabled))
            && !ScreenPrivacy.paused
        if enabled || wakeWord.running { checkMicTakenByOtherApp() }
        // Listen for the phrase only when nothing else is using the mic or speaking (so it can't hear itself), and
        // never while another app (a WhatsApp or Teams call) has the mic: holding it open there clashes with the call.
        let micFree = !KumoroSession.shared.isActive && KumoroApp.shared.launcher.state.circleVoice == nil && !KumoroNav.shared.dictating && speech.state == .idle && !conversationActive && call == nil && talkTestImage == nil && !meetingNotesActive
            && micTakenBy == nil
        guard enabled && micFree else {
            wakeWord.stop()
            agent.standbyListening = false
            ducker.update(listening: speech.state == .listening && voiceMode != .dictation && voiceMode != .call,
                          enabled: settings.duckWhileListening && !Edition.kumoroOnly)
            return
        }
        wakeWord.tick()
        if agent.isActive || speech.state != .idle { return }
        if !wakeWord.running, Date() > wakeRetryAt {
            wakeWord.onWake = { [weak self] command in
                guard let self, !ScreenPrivacy.paused, !agent.isActive else { return }
                if standby {
                    guard agent.wakeEnabled, !agent.wakeMuted else { return }
                    agent.standbyListening = false
                    self.wakeRetryAt = Date().addingTimeInterval(2)
                    guard let anchor = KumoroAnchor.current(), let id = anchor.window else {
                        agent.lastWakeError = "Bring a window to the front and say “Hey Kumo” again."
                        return
                    }
                    KumoroApp.shared.launch(goal: command, scope: .window(id, app: anchor.app, title: anchor.title), voice: true, waking: true)
                } else { self.wakeWordHeard(command) }
            }
            if !wakeWord.start(phrase: standby ? "Kumo" : settings.wakePhrase, strict: standby) {
                wakeRetryAt = Date().addingTimeInterval(15)
                if let p = wakeWord.problem, p != lastWakeProblem { lastWakeProblem = p; banner = p; record("wake.unavailable", p) }
            } else {
                if !standby, lastWakeProblem != nil || !wakeAnnounced || wakeJustFired { record(wakeJustFired ? "wake.rearmed" : "wake.listening", "phrase=\(settings.wakePhrase)") }
                wakeJustFired = false
                wakeAnnounced = true
                lastWakeProblem = nil
            }
        }
        agent.standbyListening = standby && wakeWord.running
        if standby { agent.lastWakeError = wakeWord.problem; return }
        let talking = wakeWord.heard || (speech.state == .listening && voiceMode != .dictation && voiceMode != .call)
        ducker.update(listening: talking, enabled: settings.duckWhileListening)
    }

    /// About once a second: is another app recording from the mic? Then the wake word lets go of it (above) until it's done.
    func checkMicTakenByOtherApp() {
        micCheckTicks += 1
        guard micCheckTicks % 4 == 0 else { return }
        let other = AudioDevices.otherAppsUsingMic().first?.localizedName
        guard other != micTakenBy else { return }
        micTakenBy = other
        if let other {
            record("mic.taken", other)
            if settings.wakeWordEnabled, !micTakenNotified {
                micTakenNotified = true
                showBubble("\(other) is using the mic, so I've stopped listening for my name until it's done. Hold \(settings.pushToTalkChord.title) to talk to me.", seconds: 7)
            }
        } else {
            record("mic.free", "")
            wakeRetryAt = .distantPast   // listen again right away
        }
    }

    /// "Hey kumoro, …": run what followed the phrase, or open the mic if that was all.
    func wakeWordHeard(_ command: String) {
        uxRequestStarted("wake")
        record("wake.heard", "words=\(command.split(separator: " ").count)")
        wakeJustFired = true
        startPrefetch()
        // "hey kumoro, pause" is a whole request too: short commands the app knows run right away, and so does "…, bye".
        if command.split(separator: " ").count >= 2 || (!command.isEmpty && (SystemControls.quickCommand(command) != nil || Self.isConversationExit(command))) {
            Task { await handleTalk(command) }
        } else {
            // Just the name: answer like a person would, then listen (the listen loop waits until it's done speaking).
            Router.shared.cursorWake()
            say(Self.wakeGreeting(count: wakeGreetings))
            wakeGreetings += 1
            listenForAnswer()
        }
    }

    /// What it says when you only call its name. The first one each session is the plain one.
    nonisolated static func wakeGreeting(count: Int) -> String {
        let lines = ["Hi there. How can I help?", "Hey! What can I do?", "I'm here. What's up?", "Yes? I'm listening."]
        return lines[count % lines.count]
    }

    // MARK: Automations

    /// Once a minute (from paTick): run what's due.
    func runDueAutomations(_ now: Date) {
        for i in automations.indices where automations[i].isDue(now) {
            automations[i].lastRun = now
            let a = automations[i]
            Task { await runAutomation(a) }
        }
    }

    func runAutomation(_ a: Automation) async {
        record("automation.run", a.scheduleText)
        logActivity("Ran automation: \(a.prompt)", who: "Automation")
        let lower = a.prompt.lowercased()
        if let r = lower.range(of: "remind me to ") {
            let what = String(a.prompt[r.upperBound...])
            if a.speak, call == nil, !quietHours { say("Reminder: \(what)") } else { showBubble("Reminder: \(what)", seconds: 12) }
            return
        }
        // "open Slack, Mail and Calendar": just open them (no model, no screen).
        if lower.hasPrefix("open "), !lower.contains("http"), !lower.contains("/") {
            let names = Self.appList(String(a.prompt.dropFirst(5)))
            if !names.isEmpty, names.count <= 8 {
                for n in names { Self.openApp(n) }
                showBubble("Opened \(names.joined(separator: ", ")).", seconds: 4)
                return
            }
        }
        let aloud = a.speak && call == nil && !quietHours   // after 10 pm results land quietly in the chat
        if await handlePACommand(a.prompt, fromVoice: aloud) { return }
        assistantTakes(a.prompt, fromVoice: aloud)
    }

    func automationSummary() -> String {
        guard !automations.isEmpty else { return "No automations yet. Say something like “every weekday at 9 summarize my email”." }
        return automations.enumerated().map { i, a in "\(i + 1). \(a.scheduleText): \(a.prompt)\(a.enabled ? "" : " (paused)")" }
            .joined(separator: "\n")
    }

    // MARK: App usage timeline

    func startAppUsageTracking() {
        guard appUsageObservers.isEmpty else { return }
        let nc = NSWorkspace.shared.notificationCenter
        appUsageObservers.append(nc.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { n in
            let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated { AppState.shared.appActivated(app) }
        })
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            appUsageObservers.append(nc.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { AppState.shared.appActivated(nil) }   // away: close the open span
            })
        }
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            appUsageObservers.append(nc.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { AppState.shared.appActivated(NSWorkspace.shared.frontmostApplication) }
            })
        }
        appActivated(NSWorkspace.shared.frontmostApplication)
    }

    /// Closes the current span and opens one for `app` (nil = you're away).
    func appActivated(_ app: NSRunningApplication?) {
        guard settings.trackAppUsage, !persistenceDisabled else { return }
        let now = Date()
        if appUsageOpen, !appUsage.isEmpty {
            appUsage[appUsage.count - 1].end = now
            if now.timeIntervalSince(appUsage[appUsage.count - 1].start) < 2 { appUsage.removeLast() }   // just passing through
        }
        appUsageOpen = false
        if let app, !ScreenPrivacy.blocked(app), app.bundleIdentifier != Bundle.main.bundleIdentifier, let name = app.localizedName {
            if let last = appUsage.last, last.app == name, now.timeIntervalSince(last.end) < 5 {
                appUsageOpen = true   // back to the same app a moment later: keep one span
            } else {
                appUsage.append(AppUsageSpan(app: name, bundle: app.bundleIdentifier, start: now, end: now))
                appUsageOpen = true
            }
        }
        let cutoff = now.addingTimeInterval(-7 * 86_400)
        appUsage.removeAll { $0.end < cutoff }
        scheduleSave()
    }

    /// Once a minute: the open span counts up to now (so a quit or crash loses at most a minute).
    func appUsageHeartbeat() {
        guard appUsageOpen, !appUsage.isEmpty else { return }
        appUsage[appUsage.count - 1].end = Date()
    }

    /// Time per app on `day`, most first (the open span counts up to now).
    func appTime(on day: Date = Date()) -> [(app: String, seconds: TimeInterval)] {
        let cal = Calendar.current
        let start = cal.startOfDay(for: day), end = start.addingTimeInterval(86_400)
        var total: [String: TimeInterval] = [:]
        for (i, s) in appUsage.enumerated() {
            let sEnd = i == appUsage.count - 1 && appUsageOpen ? max(s.end, Date()) : s.end
            let a = max(s.start, start), b = min(sEnd, end)
            if b > a { total[s.app, default: 0] += b.timeIntervalSince(a) }
        }
        return total.sorted { $0.value > $1.value }.map { ($0.key, $0.value) }
    }

    static func duration(_ s: TimeInterval) -> String {
        let m = Int(s / 60)
        return m >= 60 ? "\(m / 60)h \(m % 60)m" : "\(max(1, m))m"
    }

    func appUsageSummary(yesterday: Bool = false) -> String {
        guard settings.trackAppUsage else { return "The app timeline is off (Settings › Agents › Personal assistant)." }
        let day = yesterday ? Date().addingTimeInterval(-86_400) : Date()
        let times = appTime(on: day).filter { $0.seconds >= 60 }
        guard !times.isEmpty else { return "I haven't seen you use any apps \(yesterday ? "yesterday" : "today") yet." }
        let total = times.reduce(0) { $0 + $1.seconds }
        let top = times.prefix(5).map { "\(Self.duration($0.seconds)) in \($0.app)" }.joined(separator: ", ")
        return "\(yesterday ? "Yesterday" : "Today") you've been on your Mac about \(Self.duration(total)): \(top)."
    }

    func appTimeFor(_ name: String) -> String {
        let n = name.lowercased()
        guard let hit = appTime().first(where: { $0.app.lowercased().contains(n) || n.contains($0.app.lowercased()) }) else {
            return "I haven't seen \(name) in front today."
        }
        return "About \(Self.duration(hit.seconds)) in \(hit.app) today."
    }

    /// The apps before the current one (for "what was I doing before?").
    func recentApps(_ n: Int = 3) -> [String] {
        var out: [String] = []
        for s in appUsage.reversed().dropFirst() where !out.contains(s.app) {
            out.append(s.app)
            if out.count == n { break }
        }
        return out
    }

    // MARK: Commands

    static func looksLikeAutomationCommand(_ text: String) -> Bool {
        let t = text.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " ,.!?"))
        return Automation.parse(t) != nil
            || automationListPhrases.contains { t.contains($0) }
            || automationVerbs.contains { t.hasPrefix($0) }
            || timelinePhrases.contains { t.contains($0) }
    }

    static let automationListPhrases = ["my automations", "list automations", "list my automations", "what automations", "show automations", "show my automations"]
    static let automationVerbs = ["delete automation", "remove automation", "stop automation", "cancel automation", "pause automation", "resume automation", "run automation"]
    static let timelinePhrases = ["what did i work on", "what have i been doing", "what have i worked on", "apps did i use", "my screen time", "screen time today",
                                  "what was i doing before", "what was i working on before", "what was i just doing",
                                  "how long was i on ", "how long was i in ", "how much time did i spend on ", "how much time did i spend in ",
                                  "how long have i been on ", "how long have i been in "]

    /// Automations and the app timeline, by voice or typed. True when handled.
    func handleAutomationCommand(_ text: String, reply: (String) -> Void) -> Bool {
        let t = text.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " ,.!?"))
        if var a = Automation.parse(t) {
            let original = text.trimmingCharacters(in: CharacterSet(charactersIn: " ,.!?"))
            if original.count == t.count { a.prompt = String(original.suffix(a.prompt.count)) }   // keep your capitals
            automations.append(a)
            scheduleSave()
            logActivity("Added automation: \(a.scheduleText) — \(a.prompt)")
            reply("Okay — \(a.scheduleText.prefix(1).lowercased() + a.scheduleText.dropFirst()), I'll \(a.prompt). Say “my automations” to see them.")
            return true
        }
        if Self.automationListPhrases.contains(where: { t.contains($0) }) {
            reply(automationSummary()); return true
        }
        if Self.automationVerbs.contains(where: { t.hasPrefix($0) }) {
            let rest = t.components(separatedBy: "automation").dropFirst().joined(separator: "automation")
                .trimmingCharacters(in: CharacterSet(charactersIn: " s#"))
            let words = ["one": 1, "first": 1, "two": 2, "second": 2, "three": 3, "third": 3, "four": 4, "five": 5, "last": automations.count]
            let idx = Int(rest.split(separator: " ").first ?? "").map { $0 - 1 }
                ?? words.first { rest.contains($0.key) }.map { $0.value - 1 }
                ?? automations.firstIndex { a in rest.split(separator: " ").contains { $0.count > 3 && a.prompt.lowercased().contains($0) } }
            guard let i = idx, automations.indices.contains(i) else { reply("Which one? " + automationSummary()); return true }
            let a = automations[i]
            if t.hasPrefix("pause") { automations[i].enabled = false; reply("Paused: \(a.prompt).") }
            else if t.hasPrefix("resume") { automations[i].enabled = true; reply("Resumed: \(a.prompt).") }
            else if t.hasPrefix("run") { Task { await runAutomation(a) } }
            else { automations.remove(at: i); reply("Removed: \(a.prompt).") }
            scheduleSave()
            return true
        }
        if ["what did i work on", "what have i been doing", "what have i worked on", "apps did i use", "my screen time", "screen time today"].contains(where: { t.contains($0) }) {
            reply(appUsageSummary(yesterday: t.contains("yesterday"))); return true
        }
        if t.contains("what was i doing before") || t.contains("what was i working on before") || t.contains("what was i just doing") {
            let r = recentApps()
            reply(r.isEmpty ? "I don't have anything before this yet." : "Before this you were in \(r.joined(separator: ", then ")).")
            return true
        }
        for prefix in ["how long was i on ", "how long was i in ", "how much time did i spend on ", "how much time did i spend in ", "how long have i been on ", "how long have i been in "] {
            if let r = t.range(of: prefix) {
                let name = String(t[r.upperBound...]).replacingOccurrences(of: " today", with: "")
                reply(appTimeFor(name)); return true
            }
        }
        return false
    }
}
