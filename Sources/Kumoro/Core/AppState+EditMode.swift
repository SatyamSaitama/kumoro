import AppKit
import Foundation

/// Edit mode: you allow it once, then the screen assistant uses the mouse and keyboard without asking per step (it
/// still asks before send, delete or buy). No handoff to Operator. "Exit edit mode" turns it off.
extension AppState {
    /// Turns edit mode on (asking for permission the first time) or off. Returns whether it's on afterwards.
    @discardableResult
    func setEditMode(_ on: Bool, quiet: Bool = false) -> Bool {
        if on == editMode { return editMode }
        if on {
            guard settings.editModeGranted || askEditModePermission() else { return false }
            editMode = true
            record("editmode.on", "")
            if !quiet { showBubble("Edit mode is on. Tell me what to do — press Esc to stop an action.", seconds: 5) }
        } else {
            editMode = false
            editModeTemporary = false
            record("editmode.off", "")
            if !quiet { showBubble("Edit mode is off. You have control.", seconds: 4) }
        }
        return editMode
    }

    /// The one-time "full control" permission. Revoke it in Settings.
    private func askEditModePermission() -> Bool {
        let alert = NSAlert()
        alert.messageText = "Allow edit mode?"
        alert.informativeText = """
        In edit mode the assistant looks at your screen and uses your mouse and keyboard to do what you ask — clicking, typing, \
        dragging and drawing — without asking before each step. An orange frame shows while it's in control; press Esc \
        any time to stop it. \(settings.editModeAskSensitive ? "It still asks before send, delete or buy-type buttons." : "")

        It needs Accessibility and Screen Recording permission.
        """
        alert.addButton(withTitle: "Allow")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return false }
        settings.editModeGranted = true
        record("editmode.granted", "")
        return true
    }

    /// "Turn on edit mode", "take control and …", "click the …": switch edit mode on, then do the rest of the request.
    func startEditMode(with text: String, attachments: [ContextAttachment], fromVoice: Bool) -> Bool {
        guard setEditMode(true) else {
            banner = "Edit mode needs your permission first."
            return false
        }
        if Self.isBareEditModeToggle(text) {
            if fromVoice { say("Edit mode is on. What should I do?") }
            return true
        }
        return sendToEditMode(text, attachments: attachments, fromVoice: fromVoice)
    }

    /// Sends a message in edit mode: an instant Mac control, an answer or correction for the running task, a follow-up
    /// that continues the finished one, or a new task.
    @discardableResult
    func sendToEditMode(_ text: String, attachments: [ContextAttachment] = [], fromVoice: Bool, newTask: Bool = false) -> Bool {
        let lower = text.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " ,.!?"))
        if Self.isEditModeExit(lower) {
            setEditMode(false)
            if fromVoice { say("Okay, you have control.") }
            return true
        }
        // The assistant does it itself — no handoff to Operator (agent mode is separate, and only when you pick it).
        if attachments.isEmpty, LocalRoutine.requested(text) {
            runRoutine(text, voice: fromVoice)
            return true
        }
        if SystemControls.quickCommand(text) != nil { return runQuickControl(text, fromVoice: fromVoice) }
        assistantTakes(text, fromVoice: fromVoice)
        return true
    }

    /// A built-in control couldn't finish (the song needs a click, the app wasn't found): Operator does the rest.
    /// Screen work turns edit mode on for just that task (asking once if you've never allowed it) and off again after.
    func handOffToOperator(_ need: NeedsOperator, original: String, fromVoice: Bool, conversationID: UUID?) {
        let task = "\(original)\n\n(\(need.note) \(need.task))"
        record("mac.handoff", "screen=\(need.screen)")
        // The assistant finishes it itself: it looks at the screen and acts (click play, find the app, …).
        assistantTakes(task, fromVoice: fromVoice)
    }

    /// "Send a WhatsApp to …": Operator opens the chat app and sends it on screen (edit mode for just this task).
    @discardableResult
    func runMessaging(_ text: String, fromVoice: Bool, conversationID: UUID?) -> Bool {
        guard let app = SystemControls.messagingApp(text) else { return false }
        record("mac.message", "app=\(app)")
        let ack = "On it — opening \(app)."
        if fromVoice { say(ack) } else { showBubble(ack, seconds: 3) }
        handOffToOperator(NeedsOperator(task: SystemControls.messagingTask(app: app), screen: true, note: "Send this with \(app)."),
                          original: text, fromVoice: fromVoice, conversationID: conversationID)
        return true
    }

    static func isEditModeExit(_ t: String) -> Bool {
        ["exit edit mode", "leave edit mode", "stop edit mode", "turn off edit mode", "edit mode off", "end edit mode",
         "give me control", "give me back control", "i'll take it from here", "stop controlling"].contains { t.contains($0) }
    }

    /// "Turn on edit mode" with nothing else to do yet.
    static func isBareEditModeToggle(_ text: String) -> Bool {
        var t = " " + text.lowercased() + " "
        for phrase in ["take control", "take over", "edit mode", "turn on", "switch to", "go into", "can you", "could you"] {
            t = t.replacingOccurrences(of: phrase, with: " ")
        }
        let filler: Set<String> = ["please", "enable", "start", "enter", "on", "the", "of", "my", "screen", "mac", "computer", "now", "into", "to", "go", "mode"]
        return t.split { !$0.isLetter }.allSatisfy { filler.contains(String($0)) }
    }

    /// Edit mode is on (the menu bar icon turns red).
    var operatorActive: Bool { editMode }

    /// Anything working for you right now: the voice assistant acting, Operator running, or edit mode on.
    var assistantWorking: Bool { assistantActing || operatorActive || meetingNotesActive || !runningCodingJobs.isEmpty }
}
