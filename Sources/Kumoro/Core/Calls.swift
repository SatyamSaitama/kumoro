import AVFoundation
import Foundation

/// A voice/"video" call with one or more characters: you talk, they answer out loud in their own voices,
/// in character, and can react to each other. Runs on the same listen → answer → listen loop as conversation mode.
@MainActor @Observable
final class CallSession: Identifiable {
    struct Line: Identifiable {
        let id = UUID()
        let speaker: String
        let agentID: UUID?
        let text: String
    }
    enum Phase { case connecting, listening, thinking, speaking }

    let id = UUID()
    /// Who's on the call. Grows when someone is brought in (Operator, to do something on your Mac).
    var agentIDs: [UUID]
    let title: String
    let started = Date()
    var phase: Phase = .connecting
    var speakingAgentID: UUID?
    var thinkingAgentID: UUID?
    var lines: [Line] = []
    var muted = false
    var captions = true
    var endAfterSpeaking = false

    // Loop state
    @ObservationIgnored var lastTranscript = ""
    @ObservationIgnored var lastChange = Date()
    @ObservationIgnored var listenStarted = Date()
    @ObservationIgnored var lastHeard = Date()
    @ObservationIgnored var spokeAt = Date.distantPast
    @ObservationIgnored var listenRequestedAt = Date.distantPast
    @ObservationIgnored var queue: [(agentID: UUID, text: String)] = []
    @ObservationIgnored var busy = false
    @ObservationIgnored var turn = 0
    @ObservationIgnored var timer: Timer?
    /// Who answers for the app's screen features (find-all, drawing, tutorials) on this call.
    @ObservationIgnored var voiceAgentID: UUID?

    init(agentIDs: [UUID], title: String) {
        self.agentIDs = agentIDs
        self.title = title
    }
}

extension AppState {
    // MARK: start / end

    /// Calls one or more characters.
    func startCall(agentIDs: [UUID]) {
        let ids = agentIDs.filter { agent($0) != nil }
        guard !ids.isEmpty else { return }
        if call != nil { endCall() }
        if conversationActive { endConversation() }
        speech.stopSpeaking()
        let title = ids.compactMap { agent($0)?.name }.joined(separator: ", ")
        let c = CallSession(agentIDs: ids, title: title)
        call = c
        record("call.start", "people=\(ids.count)")
        Router.shared.hideHomeForCapture()   // fold the notch panel so it doesn't cover the call
        Router.shared.showCall()
        c.timer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { _ in
            Task { @MainActor in AppState.shared.callTick() }
        }
        // They pick up and say hi.
        Task { await callRespond(to: nil, turn: c.turn) }
    }

    func endCall() {
        guard let c = call else { return }
        c.timer?.invalidate()
        c.timer = nil
        c.turn += 1
        bargeIn.stop()
        if speech.isRecording { speech.cancelListening() }
        speech.stopSpeaking()
        if voiceMode == .call { voiceMode = .assistant }
        record("call.end", "seconds=\(Int(Date().timeIntervalSince(c.started))) lines=\(c.lines.count)")
        call = nil
        Router.shared.hideCall()
    }

    func toggleCallMute() {
        guard let c = call else { return }
        c.muted.toggle()
        if c.muted, speech.isRecording { speech.cancelListening() }
    }

    // MARK: loop

    func callTick() {
        guard let c = call else { return }
        switch speech.state {
        case .listening:
            c.phase = .listening
            if c.muted { speech.cancelListening(); return }
            let t = speech.liveTranscript
            if t != c.lastTranscript {
                c.lastTranscript = t
                c.lastChange = Date()
                if !t.isEmpty { c.lastHeard = Date() }
            }
            if !t.isEmpty, Date().timeIntervalSince(c.lastChange) > 0.9 {
                c.lastTranscript = ""
                speech.endListening()
            } else if t.isEmpty, Date().timeIntervalSince(c.listenStarted) > 40 {
                speech.cancelListening()   // recycle long silent sessions
            }
        case .speaking:
            c.phase = .speaking
            c.spokeAt = Date()
            // Talking over them cuts them off, like a real call.
            if !c.muted && !bargeIn.running {
                bargeIn.start(ignoring: { AppState.shared.speech.captionText }) { AppState.shared.interruptCall() }
            }
        case .idle, .error:
            bargeIn.stop()
            speech.clearError()
            c.speakingAgentID = nil
            // Next queued line from whoever is talking.
            if !c.queue.isEmpty {
                let next = c.queue.removeFirst()
                c.speakingAgentID = next.agentID
                c.phase = .speaking
                let voice = callVoice(for: next.agentID)
                speech.speakAs(next.text, vibeVoice: voice.vibe, systemVoice: voice.system)
                c.spokeAt = Date()
                return
            }
            if c.endAfterSpeaking { endCall(); return }
            if c.busy { c.phase = .thinking; return }
            guard !c.muted, Date().timeIntervalSince(c.spokeAt) > 0.4,
                  Date().timeIntervalSince(c.listenRequestedAt) > 1.5 else { return }
            c.listenRequestedAt = Date()
            c.listenStarted = Date()
            c.lastChange = Date()
            c.phase = .listening
            Task { await beginVoice(mode: .call) }
        default:
            break
        }
    }

    func interruptCall() {
        guard let c = call, speech.state == .speaking || speech.state == .paused else { return }
        record("call.barge_in", "")
        c.queue.removeAll()
        c.turn += 1
        speech.stopSpeaking()
        bargeIn.stop()
        c.spokeAt = .distantPast
    }

    func handleCallUtterance(_ text: String) async {
        guard let c = call else { return }
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        c.lines.append(.init(speaker: "You", agentID: nil, text: t))
        c.lastHeard = Date()
        c.turn += 1
        if await handleCallAction(t, in: c) { return }
        let hangUp = Self.isHangUp(t)
        await callRespond(to: t, turn: c.turn, goodbye: hangUp)
        if hangUp { call?.endAfterSpeaking = true }
    }

    // MARK: doing things from a call

    static let callYes = ["yes", "yeah", "yep", "yup", "sure", "ok", "okay", "go ahead", "do it", "please do", "sounds good", "allow", "approve"]
    static let callNo = ["no", "nope", "don't", "do not", "cancel", "stop", "never mind", "nevermind", "not now", "deny"]

    /// Anything on a call that's about getting something done rather than talking: screen features, or a new "open YouTube"
    /// request (the assistant does it). True when handled.
    func handleCallAction(_ t: String, in c: CallSession) async -> Bool {
        let s = t.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " ,.!?"))
        func starts(_ words: [String]) -> Bool { words.contains { s == $0 || s.hasPrefix($0 + " ") || s.hasPrefix($0 + ",") } }
        let people = c.agentIDs.compactMap { agent($0) }
        // Screen features work on calls too: whoever you asked answers in the call while it happens on your screen.
        let (said, addressed) = Self.stripCallAddress(t, people: people)
        if canvas != nil || drawingTask != nil, drawingControl(said) { return true }
        if Self.isScreenRequest(said) {
            c.voiceAgentID = addressed?.id ?? c.lines.last(where: { $0.agentID != nil })?.agentID ?? c.agentIDs.first
            c.busy = true
            defer { if call === c { c.busy = false } }
            record("call.screen_request", "")
            let s = said.lowercased()
            if Self.findAllRequest(s) != nil || Self.isDrawRequest(s) { await runDrawing(said, fromVoice: true) }
            else if Self.isWalkthroughRequest(s) { await talkAboutScreen(said, startWalkthrough: true) }
            else { await talkAboutScreen(said) }
            return true
        }
        // "Open YouTube", "send a message…": the assistant does it, while whoever you asked says so in character.
        guard let (task, asked) = Self.callActionRequest(t, people: people) else { return false }
        record("call.action", "chars=\(task.count)")
        assistantTakes(task, fromVoice: true)
        callSay(as: asked?.id ?? people.first?.id, "On it.", in: c)
        return true
    }

    /// Someone on the call says `text` in their own voice: `agentID`, else whoever spoke last, else the first person.
    func callSay(as agentID: UUID?, _ text: String, in c: CallSession) {
        guard let id = agentID ?? c.lines.last(where: { $0.agentID != nil })?.agentID ?? c.agentIDs.first, let a = agent(id) else { return }
        if !c.agentIDs.contains(id) { c.agentIDs.append(id) }
        let line = Self.spoken(text, name: a.name)
        guard !line.isEmpty else { return }
        c.lines.append(.init(speaker: a.name, agentID: id, text: line))
        c.queue.append((id, line))
    }

    /// Things you'd ask the companion about your screen: find-all, drawing, a tutorial, “where is…”.
    static func isScreenRequest(_ t: String) -> Bool {
        let s = t.lowercased()
        if findAllRequest(s) != nil || isDrawRequest(s) || isWalkthroughRequest(s) { return true }
        return ["on my screen", "on the screen", "on screen", "where is", "where's", "show me where", "point to", "point at",
                "what is this", "what's this", "what am i looking at", "read this", "this page", "this window"].contains { s.contains($0) }
    }

    /// “Kakashi, can you open YouTube?” → ("open YouTube", Kakashi). “Ask Operator to check my calendar” works too.
    /// Only clear “do this” requests count (the same verbs as out-of-call voice), and Operator still asks first.
    /// “Hey Kakashi, find all the O's” → ("find all the O's", Kakashi): who you addressed, and what you asked.
    static func stripCallAddress(_ text: String, people: [Agent]) -> (text: String, asked: Agent?) {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var asked: Agent?
        func dropPrefix(_ p: String) {
            guard s.lowercased().hasPrefix(p) else { return }
            s = String(s.dropFirst(p.count)).trimmingCharacters(in: CharacterSet(charactersIn: " ,:"))
        }
        for p in ["hey ", "hi ", "ok ", "okay ", "so ", "and "] { dropPrefix(p) }
        for a in people.sorted(by: { $0.name.count > $1.name.count }) {
            let n = a.name.lowercased()
            if s.lowercased().hasPrefix(n + ",") || s.lowercased().hasPrefix(n + " ") || s.lowercased().hasPrefix(n + ":") { dropPrefix(n); asked = a; break }
        }
        return (s, asked)
    }

    static func callActionRequest(_ text: String, people: [Agent]) -> (task: String, asked: Agent?)? {
        var (s, asked) = stripCallAddress(text, people: people)
        func dropPrefix(_ p: String) -> Bool {
            guard s.lowercased().hasPrefix(p) else { return false }
            s = String(s.dropFirst(p.count)).trimmingCharacters(in: CharacterSet(charactersIn: " ,:"))
            return true
        }
        let lower = s.lowercased()
        if let r = lower.range(of: #"^(?:can you |could you |please )?(?:ask|get|have|tell) (?:the )?operator (?:to )?"#, options: .regularExpression) {
            s = String(s[r.upperBound...])
        } else if lower.hasPrefix("operator") {
            _ = dropPrefix("operator")
        }
        var changed = true
        while changed {
            changed = false
            for p in ["can you ", "could you ", "would you ", "will you ", "please ", "i want you to ", "i need you to ", "go ahead and ", "just "] where dropPrefix(p) { changed = true }
        }
        s = s.trimmingCharacters(in: CharacterSet(charactersIn: " ?.!"))
        if s.lowercased().hasSuffix(" please") { s = String(s.dropLast(7)) }
        guard s.count >= 4, isActionRequest(s.lowercased()) else { return nil }
        return (s, asked)
    }

    static func lowercasedFirst(_ s: String) -> String { s.prefix(1).lowercased() + s.dropFirst() }

    static func isHangUp(_ t: String) -> Bool {
        let s = t.lowercased()
        return ["bye", "goodbye", "hang up", "end the call", "end call", "gotta go", "got to go", "talk later", "see you later", "that's all"]
            .contains { s.contains($0) }
    }

    // MARK: who talks

    private func callRespond(to text: String?, turn: Int, goodbye: Bool = false) async {
        guard let c = call else { return }
        c.busy = true
        defer { if call === c { c.busy = false; c.thinkingAgentID = nil } }
        let people = c.agentIDs.compactMap { agent($0) }
        guard !people.isEmpty else { return }
        let lower = text?.lowercased() ?? ""
        let named = people.filter { CallText.mentions(lower, $0.name) }
        var speakers: [Agent]
        if people.count == 1 {
            speakers = people
        } else if text == nil {
            // Pick-up: the PM (or first person) answers, someone else often says hi too.
            speakers = [people[0]]
            if let other = people.filter({ $0.id != speakers[0].id }).randomElement(), Double.random(in: 0...1) < 0.6 { speakers.append(other) }
        } else if !named.isEmpty {
            speakers = named
        } else {
            let toAll = ["everyone", "everybody", "all of you", "guys", "team", "you all"].contains { lower.contains($0) }
            if toAll {
                speakers = people.shuffled()
                speakers = Array(speakers.prefix(3))
            } else {
                let lastSpeaker = c.lines.last(where: { $0.agentID != nil })?.agentID
                speakers = [people.first { $0.id == lastSpeaker } ?? people.randomElement()!]
            }
        }
        // In group calls someone may chime in after, by temperament.
        if people.count > 1, text != nil, speakers.count == 1, !goodbye,
           let extra = people.filter({ $0.id != speakers[0].id }).randomElement(),
           Double.random(in: 0...1) < (extra.character?.chattiness ?? 0.4) * 0.6 {
            speakers.append(extra)
        }
        let hasTopic = text != nil
        var held: (agent: Agent, line: String)?   // a line kept back because someone may cut into it
        func say(_ a: Agent, _ line: String) {
            c.lines.append(.init(speaker: a.name, agentID: a.id, text: line))
            c.queue.append((a.id, line))
        }
        for (i, a) in speakers.enumerated() {
            guard call === c, c.turn == turn else { return }
            c.thinkingAgentID = a.id
            // Pick-ups and goodbyes stay simple turns; cross-talk is for real conversation.
            guard i > 0, text != nil, !goodbye, let prev = held ?? c.lines.last(where: { $0.agentID != nil && $0.agentID != a.id }).flatMap({ l in agent(l.agentID!).map { ($0, l.text) } }) else {
                let line = await callLine(a, in: c, userText: text, reacting: i > 0, goodbye: goodbye)
                guard call === c, c.turn == turn, !line.isEmpty, !CallText.isPass(line) else { continue }
                // Someone's about to jump in: keep this line back so they can cut into it before it's spoken.
                if i == 0, speakers.count > 1, text != nil, !goodbye { held = (a, line) } else { say(a, line) }
                continue
            }
            // Jumping in on someone: a move that fits who they are, sometimes cutting them off mid-thought.
            let move = CrossTalk.pick(for: a.character, onTopic: hasTopic)
            let cutAt = held != nil && move.interrupts && Double.random(in: 0...1) < 0.5 ? CrossTalk.cutPoint(prev.1) : nil
            let heard = cutAt.map { $0 + " —" } ?? prev.1
            let situation = cutAt != nil
                ? "\(prev.0.name) is saying “\(prev.1)” and you cut in right after “\(cutAt!)”. \(move.instruction) Start like someone cutting in (“Hold on —”, “Wait —”, “Sorry, but —”, your own way). One short sentence." + CrossTalk.fallback
                : "\(prev.0.name) just said: “\(prev.1)”. \(move.instruction) One or two short sentences." + CrossTalk.fallback + " Or answer exactly PASS if you'd stay quiet."
            let line = await callLine(a, in: c, userText: text, reacting: true, goodbye: goodbye, situation: situation)
            guard call === c, c.turn == turn else { return }
            if let h = held { say(h.agent, line.isEmpty || CallText.isPass(line) ? h.line : heard); held = nil }
            guard !line.isEmpty, !CallText.isPass(line) else { continue }
            say(a, line)
            record("call.crosstalk", "move=\(move) cut=\(cutAt != nil)")
            // Cut off: they answer the interruption, then finish their thought if it still matters.
            if cutAt != nil {
                c.thinkingAgentID = prev.0.id
                let back = await callLine(prev.0, in: c, userText: text, reacting: true, goodbye: false,
                                          situation: "You were saying “\(prev.1)” and \(a.name) cut you off: “\(line)”. Answer them in one or two short sentences, in character — clarify, defend or concede — and finish your point only if it still matters.")
                guard call === c, c.turn == turn else { return }
                if !back.isEmpty, !CallText.isPass(back) { say(prev.0, back) }
            }
        }
        if let h = held, call === c, c.turn == turn { say(h.agent, h.line) }
    }

    /// One spoken line, in character.
    private func callLine(_ a: Agent, in c: CallSession, userText: String?, reacting: Bool, goodbye: Bool, situation override: String? = nil) async -> String {
        guard case .success(let (provider, model, _)) = await callModel() else { return "" }
        let others = c.agentIDs.filter { $0 != a.id }.compactMap { agent($0)?.name }
        let work = ""
        let who = a.character.map { "\(a.name) from \($0.series)" } ?? a.name
        let myRecent = c.lines.filter { $0.agentID == a.id }.suffix(6).map(\.text)
        let ch = settings.characterPersonalities ? a.character : nil
        let personality = settings.characterPersonalities
            ? (a.character?.personalityPrompt ?? "") + "\nTone: " + settings.chatTone.rule + (ch?.catchphraseNote(recent: myRecent) ?? "") : settings.chatTone.rule
        var situation: String
        if userText == nil {
            situation = reacting ? "The call just connected and a teammate already picked up. Say a quick hi of your own."
                                 : "The call just connected. Pick up and greet them the way you really would."
        } else if goodbye {
            situation = "They're wrapping up the call. Say bye your way."
        } else if reacting {
            situation = "Jump in after your teammate — react to what they or the user just said, your own take, don't repeat it."
        } else {
            situation = "Answer what they just said."
        }
        if let override { situation = override }
        let system = instructionsFirst + """
        You are \(who) (\(a.role)), on a live video call with the user — your boss and friend\(others.isEmpty ? "" : ", with \(others.joined(separator: ", ")) also on the call").
        Talk exactly like \(a.name) would: in character, your own opinions and humor, natural and never stiff or assistant-like. This is SPOKEN out loud: one or two \
        short sentences, natural speech, no emoji, no *actions*, no markdown, no lists, never start with your own name.\(work)
        \(personality)\(privateInstructionsPrompt)
        """
        let history = c.lines.suffix(12).map { "\($0.speaker): \($0.text)" }.joined(separator: "\n")
        let user = (history.isEmpty ? "" : "Call so far:\n\(history)\n\n") + (userText.map { "The user just said: \($0)\n" } ?? "") + situation
        let result = try? await ModelGateway.complete(provider, model: model,
                                                      messages: [["role": "system", "content": system], ["role": "user", "content": user]],
                                                      reasoningEffort: "none", maxTokens: 140)
        let line = Self.spoken(AppState.sanitize(result?.content ?? ""), name: a.name)
        return ch?.freshen(line, recent: myRecent) ?? line
    }

    /// Whichever large model is already loaded (no swap mid-call), else the quick one.
    private func callModel() async -> Result<(ProviderConfig, String, String), RouteProblem> {
        if let t = conversationTarget { return resolve(.quick, explicit: t) }   // small, fast, never behind agents
        if let resident = await ModelLanes.shared.resident,
           let t = [settings.guideTarget ?? guideTarget, settings.deepTarget].compactMap({ $0 }).first(where: { $0.model == resident }) {
            return resolve(.quick, explicit: t)
        }
        return resolve(.quick, explicit: settings.quickTarget)
    }

    /// Cleans a reply for speech: no stage directions, emoji, markdown or self-labels.
    static func spoken(_ text: String, name: String) -> String {
        var s = text.replacingOccurrences(of: "**", with: "")   // bold is just emphasis — keep the words
        s = s.trimmingCharacters(in: CharacterSet(charactersIn: "\"“”").union(.whitespacesAndNewlines))
        s = s.replacingOccurrences(of: #"\*[^*]{1,120}\*"#, with: "", options: .regularExpression)   // *sighs*
        s = s.replacingOccurrences(of: #"\([^)]{1,60}\)"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"[#_`>]"#, with: "", options: .regularExpression)
        s = String(s.unicodeScalars.filter { !($0.properties.isEmojiPresentation || ($0.properties.isEmoji && $0.value > 0x2100)) })
        for prefix in ["\(name):", "@\(name):", "\(name) :"] where s.hasPrefix(prefix) { s = String(s.dropFirst(prefix.count)) }
        s = s.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
        return s
    }

    /// “call Kakashi”, “video call Sai and Kakashi”, “call the team” / “call the netflix team”.
    func callTarget(in text: String) -> [UUID]? {
        let t = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        let prefixes = ["video call ", "facetime ", "call ", "ring ", "phone ", "get on a call with ", "hop on a call with "]
        guard let prefix = prefixes.first(where: { t.hasPrefix($0) || t.hasPrefix("can you " + $0) || t.hasPrefix("please " + $0) }) else { return nil }
        let rest = String(t[(t.range(of: prefix)?.upperBound ?? t.endIndex)...])
        guard rest.count < 80 else { return nil }
        let people = agents.filter { CallText.mentions(rest, $0.name) }
        return people.isEmpty ? nil : people.map(\.id)
    }

    // MARK: voices

    /// Each character's own voice: their VibeVoice speaker if installed, else a distinct installed one;
    /// with system voices, a distinct English voice per agent.
    func callVoice(for agentID: UUID) -> (vibe: String?, system: String?) {
        guard let a = agent(agentID) else { return (nil, nil) }
        let installed = VoiceServer.shared.voices
        var vibe: String?
        if !installed.isEmpty {
            let wanted = a.character?.vibeVoice ?? ""
            vibe = installed.first { $0.lowercased() == wanted.lowercased() }
                ?? installed[abs(a.id.hashValue) % installed.count]
        }
        let english = AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix("en") }.sorted { $0.identifier < $1.identifier }
        let seed = a.name.unicodeScalars.reduce(0) { $0 &* 31 &+ Int($1.value) }
        let system = english.isEmpty ? nil : english[abs(seed) % english.count].identifier
        return (vibe, system)
    }
}


/// Small text checks the voice calls use.
enum CallText {
    /// “@Kakashi”, “Kakashi,” or “hey kakashi” — a name as a whole word counts as addressing them.
    static func mentions(_ text: String, _ name: String) -> Bool {
        let pattern = "(^|[^\\p{L}])@?" + NSRegularExpression.escapedPattern(for: name) + "($|[^\\p{L}])"
        return text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// A character who has nothing to add says PASS.
    static func isPass(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters)).uppercased()
        return t == "PASS" || t.hasPrefix("PASS ") || t.isEmpty
    }
}
