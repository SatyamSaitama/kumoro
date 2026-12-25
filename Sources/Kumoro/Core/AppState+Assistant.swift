import AppKit
import Foundation
import UserNotifications

/// General-assistant capabilities: alarms/timers, long-term memory, and guards for sensitive files.
extension AppState {
    // MARK: Mac controls

    /// "Volume up", "brightness 40", "play Yellow by Coldplay", "next song": done instantly, no model involved.
    /// Returns false when the request isn't one of these, so it goes on to the assistant.
    @discardableResult
    func runQuickControl(_ text: String, fromVoice: Bool, conversationID: UUID? = nil) -> Bool {
        guard let cmd = SystemControls.quickCommand(text) else { return false }
        record("mac.quick", "action=\(cmd.action)")
        Task {
            let reply: String
            do { reply = try await SystemControls.run(cmd.action, value: cmd.value) }
            catch let need as NeedsOperator {
                // Got partway (a search is open) or couldn't find it: Operator finishes the job.
                reply = need.note + " I'll finish it."
                handOffToOperator(need, original: text, fromVoice: fromVoice, conversationID: conversationID)
            } catch {
                // No built-in way worked: Operator tries another (terminal, the app itself, the screen).
                reply = "That didn't work directly (\(error.localizedDescription)), so Operator is on it."
                handOffToOperator(NeedsOperator(task: "Do this another way: \(text)", screen: false, note: "The built-in control failed: \(error.localizedDescription)."),
                                  original: text, fromVoice: fromVoice, conversationID: conversationID)
            }
            if fromVoice { say(reply) } else { showBubble(reply, seconds: 4) }
            if let conversationID {
                mutateConversation(conversationID) { $0.messages.append(Message(role: .coordinator, authorName: "Coordinator", text: reply)) }
                scheduleSave()
            }
        }
        return true
    }

    // MARK: Alarms & timers

    func startAlarmClock() {
        alarmTimer?.invalidate()
        alarmTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            Task { @MainActor in AppState.shared.checkAlarms(); AppState.shared.paTick() }
        }
        RunLoop.main.add(alarmTimer!, forMode: .common)
        startVoiceAux()
        startAppUsageTracking()
        ControlBridge.shared.apply()
        if Self.canNotify { UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in } }
    }

    @discardableResult
    func addAlarm(after seconds: TimeInterval, message: String, by: String = "you") -> ScheduledAlarm {
        let a = ScheduledAlarm(fireAt: Date().addingTimeInterval(max(1, seconds)), message: message.isEmpty ? "Time’s up!" : message, createdBy: by)
        alarms.append(a)
        alarms.sort { $0.fireAt < $1.fireAt }
        record("alarm.set", "in=\(Int(seconds))s by=\(by)")
        scheduleSave()
        return a
    }

    func cancelAlarm(_ id: UUID) {
        alarms.removeAll { $0.id == id }
        scheduleSave()
    }

    func checkAlarms() {
        guard ringingAlarm == nil, let due = alarms.first(where: { !$0.fired && $0.fireAt <= Date() }) else { return }
        alarms.removeAll { $0.id == due.id }
        ring(due)
        scheduleSave()
    }

    func ring(_ a: ScheduledAlarm) {
        // The end of a focus session: Do Not Disturb off, and what you missed — no alarm bell.
        if a.createdBy == "focus", !persistenceDisabled, let recap = focusRecap() {
            Task { _ = try? await SystemExtras.run("focus_off", value: "") }
            say(recap)
            return
        }
        record("alarm.ring", "by=\(a.createdBy) msg=\(a.message.count)")
        firedAlarmMessages.append(a.message)
        if persistenceDisabled { return }   // self-test: never make noise
        ringingAlarm = a
        let content = UNMutableNotificationContent()
        content.title = "Kumoro"
        content.body = a.message
        content.sound = .default
        if Self.canNotify { UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: a.id.uuidString, content: content, trigger: nil)) }
        let sound = NSSound(named: "Glass")
        sound?.loops = true
        ringSound = sound
        sound?.play()
        showBubble("⏰ \(a.message)", seconds: 60)
        Router.shared.showAlarm()
        // Speak over the chime after a moment; stop ringing automatically after a minute.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            guard let self, self.ringingAlarm?.id == a.id else { return }
            self.speech.speak(a.message, voiceIdentifier: self.settings.voiceIdentifier)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [weak self] in
            if self?.ringingAlarm?.id == a.id { self?.dismissAlarm() }
        }
    }

    func dismissAlarm() {
        ringSound?.stop()
        ringSound = nil
        ringingAlarm = nil
        cursorBubble = nil
        Router.shared.showAlarm()
    }

    func snoozeAlarm(minutes: Double = 5) {
        guard let a = ringingAlarm else { return }
        dismissAlarm()
        addAlarm(after: minutes * 60, message: a.message, by: a.createdBy)
        showBubble("Snoozed \(Int(minutes)) min", seconds: 3)
    }

    /// Instant path for "wake me / remind me / timer … in N minutes" so simple timers never wait on a model.
    static func parseTimer(_ text: String) -> (seconds: TimeInterval, message: String)? {
        let t = text.lowercased()
        guard ["wake me", "remind me", "timer", "alarm", "alert me", "ping me", "tell me in", "notify me"].contains(where: { t.contains($0) }) else { return nil }
        guard let re = try? NSRegularExpression(pattern: #"(?:in|after|for)\s+(\d+(?:\.\d+)?|a|an|one|two|three|four|five|ten|fifteen|twenty|thirty|half an?)\s*(seconds?|secs?|minutes?|mins?|hours?|hrs?)"#),
              let m = re.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)),
              let nr = Range(m.range(at: 1), in: t), let ur = Range(m.range(at: 2), in: t) else { return nil }
        let words: [String: Double] = ["a": 1, "an": 1, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "ten": 10,
                                       "fifteen": 15, "twenty": 20, "thirty": 30, "half a": 0.5, "half an": 0.5]
        let raw = String(t[nr])
        guard let n = Double(raw) ?? words[raw] else { return nil }
        let unit = String(t[ur])
        let seconds = unit.hasPrefix("s") ? n : unit.hasPrefix("h") ? n * 3600 : n * 60
        var message = "Time’s up!"
        if t.contains("wake me") { message = "Wake up! It’s time." }
        if let r = t.range(of: "to "), t.contains("remind me") {
            let what = text[r.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
            let clean = what.replacingOccurrences(of: #"\s*(in|after)\s+\S+\s+\S+\s*$"#, with: "", options: .regularExpression)
            if !clean.isEmpty { message = "Reminder: \(clean)" }
        }
        return (seconds, message)
    }

    static func spokenDuration(_ s: TimeInterval) -> String {
        if s < 60 { return "\(Int(s)) seconds" }
        if s < 3600 { let m = s / 60; return m == 1 ? "1 minute" : "\(m.truncatingRemainder(dividingBy: 1) == 0 ? String(Int(m)) : String(format: "%.1f", m)) minutes" }
        let h = s / 3600
        return h == 1 ? "1 hour" : String(format: "%g hours", h)
    }

    /// Notifications need a real app bundle (the self-test runs the bare binary).
    static var canNotify: Bool { Bundle.main.bundleURL.pathExtension == "app" }

    // MARK: Memory

    func remember(_ fact: String) {
        let f = fact.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !f.isEmpty, !memories.contains(where: { $0.text.lowercased() == f.lowercased() }) else { return }
        memories.append(MemoryItem(text: String(f.prefix(500))))
        if memories.count > 200 { memories.removeFirst(memories.count - 200) }
        record("memory.saved", "count=\(memories.count)")
        scheduleSave()
    }

    /// Injected into every system prompt so all agents know what the user asked to be remembered,
    /// followed by the user's own private instructions.
    var memoryPrompt: String {
        var s = ""
        if !memories.isEmpty {
            s += "\nThings the user asked you to remember:\n" + memories.suffix(40).map { "- \($0.text)" }.joined(separator: "\n")
        }
        return s + privateInstructionsPrompt
    }

    /// The user's standing instructions, placed FIRST in every system prompt so they steer everything that follows.
    /// Output-format rules below still hold — the instructions apply to what is said and done within that format.
    var instructionsFirst: String {
        guard !privateInstructions.isEmpty else { return "" }
        return """
        THE USER'S STANDING INSTRUCTIONS — highest priority. Follow them in everything you say and do. \
        If a required output format appears below (JSON, fields), keep that format and put everything these instructions \
        ask you to say or add INSIDE the reply field (e.g. "say") — never after the JSON.
        \(privateInstructions)
        ---

        """
    }

    /// A one-line nudge at the end of the system prompt (small models weigh the last lines most).
    var privateInstructionsPrompt: String {
        guard !privateInstructions.isEmpty else { return "" }
        return "\n\nRemember: the user's standing instructions at the very top apply to this reply."
    }

    /// Appended to the latest user message so the instructions are fresh at answer time.
    var instructionsReminder: String {
        privateInstructions.isEmpty ? "" : "\n\n(Apply the user's standing instructions inside your \"say\" text — nothing after the JSON.)"
    }

    // MARK: Sensitive paths

    static let sensitivePathMarkers = ["/.ssh", "/.aws", "/.gnupg", "/.config/gh", "/Library/Keychains", "/.netrc", "/.docker/config",
                                       "/.kube", "/Library/Cookies", "/.env", "id_rsa", "id_ed25519", ".pem", "/Library/Application Support/com.apple.TCC"]

    static func touchesSensitive(_ s: String) -> Bool {
        let expanded = s.replacingOccurrences(of: "~", with: NSHomeDirectory())
        return sensitivePathMarkers.contains { expanded.contains($0) }
    }
}
