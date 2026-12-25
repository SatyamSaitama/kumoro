import AppKit
import ApplicationServices
import Foundation

/// A feature you can discover. Used for the first-run "try it" list and so tips never teach something you already use.
enum Feature: String, CaseIterable, Codable {
    case talk, selection, reminder, wakeWord, meetingNotes, dropOnNotch, holdNotch, document, dictation, guide, agents, recall

    /// The audit event that means "you just used this".
    static let byEvent: [String: Feature] = [
        "talk.answer": .talk, "talk.result": .talk, "context.selection": .selection, "alarm.set": .reminder,
        "wake.heard": .wakeWord, "meeting.notes_start": .meetingNotes, "notch.drop": .dropOnNotch, "notch.hold": .holdNotch,
        "context.file_attached": .document, "dictation.inserted": .dictation, "guide.start": .guide, "worker.start": .agents,
        "recall": .recall,
    ]

    /// The three first-day tasks, in order.
    static let tryIt: [Feature] = [.talk, .selection, .reminder]
}

/// A contextual tip: shown at most one a day, only when it fits what you're doing, never for something you use.
struct Tip: Equatable {
    var id: String
    var feature: Feature
    var text: String

    /// What the tip picker needs to know. Plain values, so the rules are testable.
    struct Context {
        var frontIsPDF = false
        var meetingInMinutes: Double?        // the next meeting's start, if one is coming
        var discovered: Set<Feature> = []
        var shown: Set<String> = []
        var lastTipAt: Date?
        var now = Date()
        var hour = 12
        var talkChord = "⌃⌥"
    }

    /// The tip to show now, or nil. One a day at most, none late at night, never repeated, never for a used feature.
    static func pick(_ c: Context) -> Tip? {
        guard c.hour >= 8, c.hour < 22 else { return nil }
        if let last = c.lastTipAt, c.now.timeIntervalSince(last) < 20 * 3600 { return nil }
        var candidates: [Tip] = []
        if c.frontIsPDF {
            candidates.append(Tip(id: "pdf", feature: .document, text: "Ask me about this document — hold \(c.talkChord) and say “summarize this”."))
        }
        if let m = c.meetingInMinutes, m >= 0, m <= 10 {
            candidates.append(Tip(id: "meeting", feature: .meetingNotes, text: "Meeting soon. Want notes? Say “take meeting notes” when it starts."))
        }
        return candidates.first { !c.shown.contains($0.id) && !c.discovered.contains($0.feature) }
    }
}

extension AppState {
    // MARK: Discovery

    /// Called for every audit event: the first use of a feature is remembered for good.
    func noteDiscovery(_ event: String) {
        guard let f = Feature.byEvent[event], !discovered.contains(f), !persistenceDisabled else { return }
        discovered.insert(f)
        UserDefaults.standard.set(discovered.map(\.rawValue).sorted(), forKey: "discovered.features")
    }

    static func loadDiscovered() -> Set<Feature> {
        Set((UserDefaults.standard.stringArray(forKey: "discovered.features") ?? []).compactMap(Feature.init(rawValue:)))
    }

    var tryItDone: Bool { Feature.tryIt.allSatisfy { discovered.contains($0) } }

    // MARK: Tips

    /// From paTick (every 30 s): maybe one tip, if it fits right now.
    func tipTick(now: Date = Date()) {
        guard settings.showTips, !persistenceDisabled, !OnboardingStep.inProgress else { return }
        let d = UserDefaults.standard
        let meeting = nextMeeting(now: now).map { $0.startDate.timeIntervalSince(now) / 60 }
        let ctx = Tip.Context(frontIsPDF: Self.frontIsPDF(), meetingInMinutes: meeting, discovered: discovered,
                              shown: Set(d.stringArray(forKey: "tips.shown") ?? []), lastTipAt: d.object(forKey: "tips.lastAt") as? Date,
                              now: now, hour: Calendar.current.component(.hour, from: now), talkChord: settings.pushToTalkChord.title)
        guard let tip = Tip.pick(ctx) else { return }
        d.set(Array(ctx.shown) + [tip.id], forKey: "tips.shown")
        d.set(now, forKey: "tips.lastAt")
        record("tip.shown", tip.id)
        showBubble(tip.text, seconds: 9)
    }

    /// The front window is a PDF (Acrobat or Reader always are; Preview by its window title, which needs Accessibility).
    static func frontIsPDF() -> Bool {
        guard let front = NSWorkspace.shared.frontmostApplication, !ScreenPrivacy.blocked(front), let id = front.bundleIdentifier else { return false }
        if id.hasPrefix("com.adobe.Acrobat") || id == "com.adobe.Reader" { return true }
        guard id == "com.apple.Preview" || id.contains("Skim") || id.contains("PDF"), AXIsProcessTrusted() else { return false }
        let ax = AXUIElementCreateApplication(front.processIdentifier)
        var win: CFTypeRef?, title: CFTypeRef?
        guard AXUIElementCopyAttributeValue(ax, kAXFocusedWindowAttribute as CFString, &win) == .success, let win,
              AXUIElementCopyAttributeValue(win as! AXUIElement, kAXTitleAttribute as CFString, &title) == .success else { return false }
        return (title as? String)?.lowercased().contains(".pdf") ?? false
    }

    // MARK: "What can you do?"

    static let capabilityPhrases = ["what can you do", "what can you help with", "what are you able to do", "what do you do",
                                    "help me get started", "what can i ask you", "what are your features"]

    static func isCapabilityQuestion(_ text: String) -> Bool {
        let t = text.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " ,.!?"))
        // "what can you do", "hey, what can you do", "what can you do for me" — but not "what can you do about this error".
        let tails = ["", " for me", " kumoro", " exactly", " here", " again"]
        return capabilityPhrases.contains { p in tails.contains { t == p + $0 || t.hasSuffix(" " + p + $0) } }
    }

    /// A short grouped list, one example each, from what's turned on.
    func capabilityGroups() -> [(title: String, example: String)] {
        let chord = settings.pushToTalkChord.title
        var g: [(String, String)] = []
        if settings.pushToTalkEnabled { g.append(("Your screen", "Hold \(chord) and ask “what's this error?” — or “show me where the export button is”.")) }
        g.append(("Do things", "“Open Slack and Mail”, “turn the volume down”, “play some jazz”."))
        g.append(("Reminders and routines", "“Remind me in 2 minutes to stretch”, “every weekday at 9 summarize my email”."))
        g.append(("Documents", "Drop a file on the notch, or select text anywhere and ask about it."))
        g.append(("Your own stuff", "“What did Priya say about the budget?” — from your notes, meetings, chats and mail."))
        if !agents.isEmpty { g.append(("Agents", "“Ask \(agents.first?.name ?? "Researcher") to compare SQLite and Postgres” — they work in the background.")) }
        g.append(("Meetings", "“Take meeting notes” — I write them up when it ends."))
        g.append(settings.wakeWordEnabled
                 ? ("Hands-free", "Say “\(settings.wakePhrase.isEmpty ? "hey kumoro" : settings.wakePhrase)” any time.")
                 : ("Hands-free", "Say “turn on the wake word” and you won't need the keys."))
        return g
    }

    /// Typed: the grouped list is the answer. Spoken: one sentence, with the list put in the chat.
    func answerCapabilities(fromVoice: Bool) -> String {
        let groups = capabilityGroups()
        let text = "Here's what I can do:\n\n" + groups.map { "**\($0.title)** — \($0.example)" }.joined(separator: "\n")
        record("capabilities", "groups=\(groups.count)")
        guard fromVoice else { return text }
        let convID = talkConversationID()
        mutateConversation(convID) { $0.messages.append(Message(role: .coordinator, authorName: "Kumoro", text: text)) }
        scheduleSave()
        return "Quite a lot: your screen, apps, reminders, documents, your notes, agents and meetings. I put examples in the chat."
    }
}
