import AppKit
import Foundation

/// Meeting notes: "take meeting notes" → live on-device transcript → "stop taking notes" → summary, decisions and
/// action items, saved to ~/Kumoro/Meetings, with your action items added to your follow-ups.
extension AppState {
    static let meetingStartPhrases = ["take meeting notes", "start meeting notes", "start taking notes", "take notes for this meeting",
                                      "take notes for the meeting", "take notes in this meeting", "record this meeting", "record the meeting",
                                      "transcribe this meeting", "transcribe the meeting", "take notes of this meeting", "take notes on this meeting"]
    static let meetingStopPhrases = ["stop taking notes", "stop meeting notes", "stop the meeting notes", "stop recording the meeting",
                                     "stop recording this meeting", "end meeting notes", "finish the meeting notes", "the meeting is over",
                                     "meeting is over", "meeting's over", "stop transcribing", "stop notes"]
    static let meetingAskPhrases = ["meeting so far", "what did they say about", "what did he say about", "what did she say about",
                                    "what have we decided", "what was decided", "what did we decide", "any action items so far",
                                    "what was just said", "what did i miss"]

    static let meetingOpenPhrases = ["open the meeting notes", "open meeting notes", "show the meeting notes", "show me the meeting notes", "open my meeting notes"]

    static func looksLikeMeetingCommand(_ text: String) -> Bool {
        let t = text.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " ,.!?"))
        return t == "take notes" || meetingStartPhrases.contains { t.contains($0) } || meetingStopPhrases.contains { t.contains($0) }
            || meetingOpenPhrases.contains { t.contains($0) }
        // (Questions about the meeting are voice-only, and only while there's a meeting to ask about.)
    }

    /// True when handled.
    func handleMeetingCommand(_ text: String, reply: (String) -> Void) async -> Bool {
        let t = text.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " ,.!?"))
        if t == "take notes" || Self.meetingStartPhrases.contains(where: { t.contains($0) }) {
            reply(await startMeetingNotes()); return true
        }
        if Self.meetingStopPhrases.contains(where: { t.contains($0) }) {
            guard meetingRecorder.running else { reply("I'm not taking notes right now."); return true }
            reply("Okay, writing up the notes…")
            reply(await finishMeetingNotes()); return true
        }
        if Self.meetingOpenPhrases.contains(where: { t.contains($0) }) {
            let dir = workspaceURL.appendingPathComponent("Meetings")
            if let url = lastMeetingNotesURL ?? (FileManager.default.fileExists(atPath: dir.path) ? dir : nil) {
                NSWorkspace.shared.open(url); reply("Opening them.")
            } else {
                reply("There are no meeting notes yet. Say “take meeting notes” when a meeting starts.")
            }
            return true
        }
        if Self.meetingAskPhrases.contains(where: { t.contains($0) }) {
            guard meetingRecorder.running || !lastMeetingTranscript.isEmpty else { return false }
            let transcript = meetingRecorder.running ? meetingRecorder.transcript() : lastMeetingTranscript
            guard !transcript.isEmpty else { reply("I haven't heard anything yet."); return true }
            let answer = await askModel(system: """
                You answer questions about a meeting from its transcript. "Me" is the user; "Them" is everyone else on the call. \
                Answer in two or three short spoken sentences, only from the transcript. If it isn't there, say so.
                """, "Transcript:\n\(String(transcript.suffix(40_000)))\n\nQuestion: \(text)")
            reply(answer ?? "I couldn't reach the model to answer that.")
            return true
        }
        return false
    }

    func startMeetingNotes() async -> String {
        guard !meetingRecorder.running else { return "I'm already taking notes. Say “stop taking notes” when the meeting ends." }
        guard await permissions.ensure(.speechRecognition) else { return "I need Speech Recognition permission to take notes." }
        // The other people come through the Mac's sound output, which ScreenCaptureKit captures under Screen Recording.
        let systemAudio = await permissions.ensure(.screenRecording)
        let mic = settings.meetingNotesMic ? await permissions.ensure(.microphone) : false
        guard systemAudio || mic else { return "I need Screen Recording (to hear the call) or the microphone to take notes." }
        wakeWord.stop()
        do {
            try await meetingRecorder.start(includeMic: mic, systemAudio: systemAudio,
                                            locale: settings.recognitionLocale.map { Locale(identifier: $0) })
        } catch {
            return "I couldn't start taking notes: \(error.localizedDescription)"
        }
        meetingNotesActive = true
        meetingTitle = await currentMeetingTitle()
        record("meeting.notes_start", "system=\(meetingRecorder.capturingSystemAudio) mic=\(mic)")
        logActivity("Started meeting notes\(meetingTitle.map { " for \($0)" } ?? "")")
        var s = "Taking notes\(meetingTitle.map { " for \($0)" } ?? ""). It all stays on this Mac. It's good manners to tell everyone you're transcribing."
        if !meetingRecorder.capturingSystemAudio { s += " I can only hear your mic, so I'll miss what others say unless it's out loud in the room." }
        s += " Say “stop taking notes” when you're done."
        return s
    }

    /// Stops, summarizes, saves the notes and adds your action items to follow-ups. Returns what to say.
    func finishMeetingNotes() async -> String {
        let lines = await meetingRecorder.stop()
        meetingNotesActive = false
        let minutes = max(1, Int(Date().timeIntervalSince(meetingRecorder.startedAt) / 60))
        let transcript = meetingRecorder.transcript(lines)
        lastMeetingTranscript = transcript
        guard !lines.isEmpty else { return "I didn't catch anything to take notes on." }
        let title = meetingTitle ?? "Meeting"
        let notes = await meetingNotes(from: transcript, title: title)
        let url = saveMeetingNotes(title: title, notes: notes, transcript: transcript, minutes: minutes)
        let mine = Self.myActionItems(notes)
        for item in mine {
            followUps.append(FollowUp(text: item, person: "", due: nil, source: "Meeting: \(title)"))
        }
        scheduleSave()
        logActivity("Wrote meeting notes for \(title)", whereRan: url?.path)
        postNotchMessage(NotchMessage(from: "Meeting notes", symbol: "note.text",
                                      text: "\(title): notes ready\(mine.isEmpty ? "" : ", \(mine.count) action item\(mine.count == 1 ? "" : "s") for you")",
                                      target: url.map { .file($0) }),
                         notification: ("Meeting notes ready", title))
        let convID = ensureConversation()
        mutateConversation(convID) { $0.messages.append(Message(role: .coordinator, authorName: "Kumoro", text: notes)) }
        if let url { lastMeetingNotesURL = url }
        let summary = Self.firstSummaryLine(notes)
        var said = "Done — \(minutes) minute\(minutes == 1 ? "" : "s") of notes."
        if let summary { said += " \(summary)" }
        if !mine.isEmpty { said += " I added \(mine.count) action item\(mine.count == 1 ? "" : "s") for you to your follow-ups." }
        said += url != nil ? " Saved in Meetings — say “open the meeting notes” to see them." : ""
        return said
    }

    /// Notes in Markdown. Long meetings are summarized in parts first, then combined.
    func meetingNotes(from transcript: String, title: String) async -> String {
        let system = """
            You write meeting notes from a transcript. "Me" is the user; "Them" is everyone else on the call (the transcript \
            can't tell them apart, so use names only when people say them). Be faithful: only what was said. Use exactly these \
            Markdown sections, skipping any that would be empty:
            ## Summary
            (3–6 bullets)
            ## Decisions
            ## Action items
            (one per line as "- [ ] Owner: task (due …)"; the Owner is "Me" when the user took it on)
            ## Open questions
            """
        let chunk = 20_000
        var source = transcript
        if transcript.count > chunk {
            var parts: [String] = []
            var rest = Substring(transcript)
            while !rest.isEmpty {
                let piece = rest.prefix(chunk)
                rest = rest.dropFirst(piece.count)
                if let p = await askModel(system: "Condense this part of a meeting transcript into detailed bullet notes: who said what, decisions, commitments with owners and dates. Keep \"Me\"/\"Them\".",
                                          String(piece)) { parts.append(p) }
            }
            source = parts.joined(separator: "\n\n")
        }
        return await askModel(system: system, "Meeting: \(title)\n\n\(source)")
            ?? "## Summary\n- I couldn't reach the model to summarize; the full transcript is saved below."
    }

    func saveMeetingNotes(title: String, notes: String, transcript: String, minutes: Int) -> URL? {
        let dir = workspaceURL.appendingPathComponent("Meetings")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HHmm"
        let safe = title.replacingOccurrences(of: "[/:\\\\?%*|\"<>]", with: "-", options: .regularExpression).prefix(60)
        let url = dir.appendingPathComponent("\(f.string(from: meetingRecorder.startedAt)) \(safe).md")
        let body = "# \(title)\n\n\(meetingRecorder.startedAt.formatted(date: .complete, time: .shortened)) · \(minutes) min\n\n\(notes)\n\n---\n\n## Transcript\n\n\(transcript)\n"
        do { try body.write(to: url, atomically: true, encoding: .utf8); return url } catch { return nil }
    }

    /// The calendar event happening now, if any.
    func currentMeetingTitle() async -> String? {
        guard CalendarBridge.hasEventAccess else { return nil }
        let now = Date()
        return await CalendarBridge.events(from: now.addingTimeInterval(-3 * 3600), to: now.addingTimeInterval(15 * 60), ask: false)
            .filter { !$0.isAllDay && $0.startDate <= now.addingTimeInterval(15 * 60) && $0.endDate >= now }
            .min { abs($0.startDate.timeIntervalSince(now)) < abs($1.startDate.timeIntervalSince(now)) }?.title
    }

    /// "- [ ] Me: send the deck (due Friday)" → "send the deck (due Friday)".
    nonisolated static func myActionItems(_ notes: String) -> [String] {
        notes.components(separatedBy: .newlines).compactMap { line in
            let l = line.trimmingCharacters(in: .whitespaces)
            guard l.hasPrefix("- [ ]") || l.hasPrefix("* [ ]") else { return nil }
            let item = l.dropFirst(5).trimmingCharacters(in: .whitespaces)
            for owner in ["Me:", "me:", "I:", "Me -", "Me –"] where item.hasPrefix(owner) {
                let task = item.dropFirst(owner.count).trimmingCharacters(in: .whitespaces)
                return task.isEmpty ? nil : task
            }
            return nil
        }
    }

    nonisolated static func firstSummaryLine(_ notes: String) -> String? {
        guard let r = notes.range(of: "## Summary") else { return nil }
        return notes[r.upperBound...].components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { $0.hasPrefix("- ") || $0.hasPrefix("* ") }
            .map { String($0.dropFirst(2)) }
    }

    /// Once a minute: stop by itself after 15 quiet minutes (the call ended) or 4 hours.
    func meetingNotesTick() {
        guard meetingRecorder.running else { return }
        let quiet = Date().timeIntervalSince(meetingRecorder.lastHeard) > 15 * 60
        let long = Date().timeIntervalSince(meetingRecorder.startedAt) > 4 * 3600
        guard quiet || long else { return }
        Task {
            let said = await finishMeetingNotes()
            if call == nil { say(said) } else { showBubble(said, seconds: 12) }
        }
    }
}
