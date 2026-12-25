import AppKit
import AVFoundation
import Observation

/// A standing rule: "every time I snap my fingers, hit send".
struct KumoroRule: Codable, Identifiable, Equatable {
    var id = UUID()
    /// "snap", "clap", or a phrase to listen for.
    var when: String
    var then: String
    var enabled = true

    var isSound: Bool { ["snap", "clap", "finger snap", "snap my fingers", "snap fingers"].contains(when.lowercased()) }
    var title: String { "When \(isSound ? "you snap" : "you say “\(when)”"), \(then)" }

    /// "every time I snap my fingers, hit send" / "from now on when I say ship it, press send".
    static func parse(_ text: String) -> KumoroRule? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        let pattern = #"(?i)^(?:from now on,?\s*)?(?:every\s*time|whenever|each time|when)\s+i\s+(.+?)(?:,\s*|\s+)(?:can you\s+|please\s+|then\s+)?((?:hit|press|click|send|do|open|go|take|start|stop|play|pause|submit|post|save|run)\b.*)$"#
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)),
              let a = Range(m.range(at: 1), in: t), let b = Range(m.range(at: 2), in: t) else { return nil }
        var trigger = String(t[a]).trimmingCharacters(in: .whitespaces.union(.punctuationCharacters))
        let then = String(t[b]).trimmingCharacters(in: .whitespaces)
        let lower = trigger.lowercased()
        if lower.contains("snap") { trigger = "snap" } else if lower.contains("clap") { trigger = "clap" }
        else if lower.hasPrefix("say ") { trigger = String(trigger.dropFirst(4)).trimmingCharacters(in: CharacterSet(charactersIn: " \"“”'").union(.punctuationCharacters)) }
        guard !trigger.isEmpty, !then.isEmpty else { return nil }
        return KumoroRule(when: trigger, then: then)
    }

    /// The rule's action confirms a pending send/delete rather than starting a new task.
    var confirms: Bool { KumoroGate.isConfirmation(then) || ["hit send", "press send", "send it", "send"].contains(then.lowercased()) }
}

/// Listening and acting time, counted separately, plus model calls. Kept per day, counts only.
struct KumoroUsage: Codable, Equatable {
    var day = KumoroUsage.today
    var listeningSeconds: Double = 0
    var actingSeconds: Double = 0
    var calls = 0
    static var today: String { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return f.string(from: Date()) }
}

/// A line in the session's activity log (in memory only).
struct KumoroLogLine: Identifiable, Equatable {
    enum Kind { case user, say, step, result, reply, warning }
    var id = UUID()
    var at = Date()
    var kind: Kind
    var text: String
}

/// A finished task, for the window's Recents (titles only, this run only).
struct KumoroRecent: Identifiable, Equatable {
    var id = UUID()
    var goal: String
    var outcome: String
    var at = Date()
}

/// A consequential step waiting for the user's OK.
struct KumoroApproval: Identifiable, Equatable {
    var id = UUID()
    var step: KumoroStep?  // nil for a local command or workflow
    var reason: String
    var label: String
    var since = Date()
    // Section B: explicit action/destination/effect metadata and authorization binding.
    var actionSummary: String = ""
    var destination: String = ""
    var effect: String = ""
    var payloadDigest: String = ""
    var revision: Int = 0
    var privacyEpoch: Int = 0
    var permission: KumoroPermission = .pauseOnRisk
}

/// The session. One per app; owns capture, voice, planner, overlay state and the approval gate.
/// Every async return checks the session generation and goal revision, so a stale reply can never act.
@MainActor @Observable
final class KumoroSession {
    static let shared = KumoroSession(persistPreferences: true)

    // MARK: state the UI shows
    private(set) var phase: KumoroPhase = .off
    private(set) var scope: KumoroScope?
    @ObservationIgnored private(set) var screenshot: KumoroScreenshot?
    @ObservationIgnored private var pendingScreenshot: String?
    @ObservationIgnored private var lastScreenshotSource: String?
    @ObservationIgnored var raycastSettings: KumoroRaycastSettings = .shared
    @ObservationIgnored var raycastProvider: KumoroRaycastProviding = KumoroRaycastClient()
    @ObservationIgnored var raycastOpenURL: @MainActor (URL) async -> Bool = { url in
        if let browser = NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://example.com")!) {
            let cfg = NSWorkspace.OpenConfiguration()
            cfg.activates = true
            do {
                _ = try await NSWorkspace.shared.open([url], withApplicationAt: browser, configuration: cfg)
                return true
            } catch {
                return false
            }
        }
        return NSWorkspace.shared.open(url)
    }
    @ObservationIgnored private var pendingRaycastChoice: KumoroRaycastRouter.PendingChoice?
    @ObservationIgnored var desktopSnapshot: (() -> KumoroDesktop?)?
    @ObservationIgnored var pointerDisplay: () -> CGDirectDisplayID? = { KumoroDesktop.pointerDisplay() }
    @ObservationIgnored var raiseWindow: (KumoroDesktop.Window) async -> Bool = { await KumoroDesktop.raise($0) }
    private(set) var say = ""
    /// The step running now, in a few words for the orb's label ("Opening Excel").
    private(set) var doing = ""
    private(set) var reply: String?
    /// The last replies, as bubbles under the orb: each stays until it's read, clicked away or pushed out by newer ones.
    private(set) var bubbles: [KumoroBubble] = []
    /// The current reply is (or was) a bubble, so the panel repeats it only when you open the orb.
    private(set) var replyInBubble = false
    /// Brightness of the window at the last look (64×48), for a display the live view doesn't cover.
    @ObservationIgnored private var backdrop: (frame: CGRect, cells: [UInt8])?
    /// Steps of the current task that ran and changed something, for the "What I did" list under the reply.
    private(set) var activity: [String] = []
    /// One-shot context for the first look of the next request (see `previousTaskNote(goal:activity:ago:)`).
    @ObservationIgnored private var previousTaskNote: String?
    /// When you and Kumoro last talked to each other: a request it took, a reply, turning the mic on.
    @ObservationIgnored var lastExchange: Date?
    /// The words being handed to `submit` were heard without the name, outside a conversation.
    @ObservationIgnored private var heardUnaddressed = false
    /// This task's words may not have been for Kumoro: its first reply may be `ignore`.
    @ObservationIgnored private var overheardTask = false
    /// The camera (tests stand in for it) and its picture waiting to go with the next turn.
    @ObservationIgnored var eyes: KumoroLiveEyes = KumoroCamera.shared
    @ObservationIgnored private var photo: Data?
    @ObservationIgnored private var overheardNote: String?
    /// Talking over a running task without the name: its next action waits until you finish (or `talkHoldLimit`).
    @ObservationIgnored private(set) var talkedOverAt: Date?
    @ObservationIgnored var talkHoldLimit: TimeInterval = 6
    /// What was said over the running task, for its next look: the model decides whether it changes anything.
    @ObservationIgnored private(set) var heardDuringTask: [String] = [] { didSet { if !heardDuringTask.isEmpty { heardThisTask = true } } }
    /// Something was said over this task, even if the model has since been told: it may have called a step off.
    @ObservationIgnored private var heardThisTask = false
    func noteHeardForTests(_ words: String) { heardDuringTask.append(words) }
    /// Drawing along while you talk (the first reply chose `m live`): speech extends the drawing until you're done.
    private(set) var sketchAlong: KumoroSketchAlong?
    @ObservationIgnored private var sketchAlongChosen = false
    /// The last words judged not for Kumoro, so "that was for you" can run them.
    @ObservationIgnored private(set) var lastIgnored: (text: String, at: Date)?

    private(set) var partialTranscript = ""
    private(set) var log: [KumoroLogLine] = []
    private(set) var recents: [KumoroRecent] = []
    /// The goal that just finished, so "Actually, the green one" a moment later still means that goal.
    private var lastFinished: (goal: String, at: Date)?
    private(set) var approval: KumoroApproval?
    private(set) var goal: String?
    private(set) var revision = 0
    private(set) var callsThisSession = 0
    private(set) var lastError: String?
    private(set) var resolvedModel: String?
    private(set) var micLevel: CGFloat = 0
    private(set) var feedStatus = "Off"
    @ObservationIgnored private var pendingPurge: Task<Void, Never>?
    private(set) var marks: [KumoroOverlayMark] = [] {
        didSet {
            noteTones = noteTones.filter { id, _ in marks.contains { $0.id == id } }
            notes = Self.layoutNotes(marks, screens: Self.globalScreens(), tones: noteTones)
            if marks.isEmpty { ink.sketch = []; ink.paper = nil }
            if marksInChalk { chalkMarks(keeping: Array(marks.prefix(oldValue.count)) == oldValue ? oldValue.count : 0); return }
            ink.onDark = []
            ink.onLight = []
            if marks.count > oldValue.count, !oldValue.isEmpty, Array(marks.prefix(oldValue.count)) == oldValue {
                // Added to what's there (a screen tour): the earlier marks stay drawn, the new ones draw after them.
                let now = Date().timeIntervalSince(ink.marksAt)
                ink.marks += KumoroInkBuilder.shapes(Array(marks.dropFirst(oldValue.count)), accent: KumoroInkBuilder.accent)
                    .map { var s = $0; s.at = ($0.at ?? 0) + now; return s }
                return
            }
            ink.marks = KumoroInkBuilder.shapes(marks, accent: KumoroInkBuilder.accent)
            ink.marksAt = Date()
        }
    }
    /// The marks belong to an answer, so they're written in chalk that suits what's behind them.
    @ObservationIgnored private var marksInChalk = false
    @ObservationIgnored private var lightMarks: Set<UUID> = []
    @ObservationIgnored private var chalkTaken: [CGRect] = []
    private func chalkMarks(keeping old: Int) {
        ink.marks = []
        if old == 0 || marks.isEmpty { ink.onDark = []; ink.onLight = []; chalkTaken = []; ink.marksAt = Date() }
        // One thing after another, like a hand.
        var at = max(Date().timeIntervalSince(ink.marksAt), (ink.onDark + ink.onLight).map { ($0.at ?? 0) + DrawShape.strokeDuration($0.length) }.max() ?? 0)
        let colors = KumoroInkBuilder.loopColors
        for (i, m) in marks.enumerated().dropFirst(old) where m.kind != .text && m.kind != .write {
            let light = lightMarks.contains(m.id)
            for var shape in KumoroInkBuilder.pointed(m, color: colors[i % colors.count], light: light, screens: Self.globalScreens(), taken: &chalkTaken) {
                shape.at = at
                at += DrawShape.strokeDuration(shape.length) * 0.6
                if light { ink.onLight.append(shape) } else { ink.onDark.append(shape) }
            }
        }
    }
    /// Replies written on screen next to what they're about (text marks), on glass cards.
    private(set) var notes: [KumoroNote] = []
    /// The request whose notes are on screen: more notes for it join them.
    @ObservationIgnored private var notesRevision: Int?
    @ObservationIgnored private var marksAway: Task<Void, Never>?
    @ObservationIgnored private var noteTones: [UUID: KumoroNoteInk.Tone] = [:]

    /// Displays in global points with a top-left origin (the ink's coordinates).
    static func globalScreens() -> [CGRect] {
        let primary = NSScreen.screens.first?.frame.height ?? 0
        return NSScreen.screens.map { CGRect(x: $0.frame.minX, y: primary - $0.frame.maxY, width: $0.frame.width, height: $0.frame.height) }
    }

    nonisolated static func layoutNotes(_ marks: [KumoroOverlayMark], screens: [CGRect],
                                        tones: [UUID: KumoroNoteInk.Tone] = [:]) -> [KumoroNote] {
        var out: [KumoroNote] = []
        for m in marks where m.kind == .text || m.kind == .write {
            guard let text = m.text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { continue }
            if m.kind == .write {
                let frame = KumoroNoteLayout.written(text, at: m.rect?.origin, screens: screens)
                out.append(KumoroNote(id: m.id, text: text, target: nil, frame: frame, tone: tones[m.id] ?? .lightInk, written: true))
                continue
            }
            let frame = KumoroNoteLayout.frame(text: text, target: m.rect, screens: screens, placed: out.map(\.frame))
            out.append(KumoroNote(id: m.id, text: text, target: m.rect, frame: frame, tone: tones[m.id] ?? .lightInk))
        }
        return out
    }

    /// Reads what's behind each note in the look's picture and picks its ink.
    private func toneNotes(_ look: KumoroLook) {
        guard !notes.isEmpty else { return }
        for n in notes where noteTones[n.id] == nil {
            noteTones[n.id] = isLight(n.frame, look) ? .darkInk : .lightInk
        }
        notes = Self.layoutNotes(marks, screens: Self.globalScreens(), tones: noteTones)
    }

    /// A plain click on a note puts it away. True when the click was on a note.
    @discardableResult
    func dismissNote(at point: CGPoint) -> Bool {
        guard let hit = notes.last(where: { $0.frame.insetBy(dx: -4, dy: -4).contains(point) }) else { return false }
        marks.removeAll { $0.id == hit.id }
        return true
    }

    /// The marks and sketches as Kumoro's ink strokes, for the overlay.
    private(set) var ink = KumoroInk()
    /// The lesson being taught right now, if any: it takes questions, "pause", "again", "slower"…
    private(set) var lessonLive: KumoroLessonLive?
    /// How long a finished lesson stays open for questions (scaled by the lesson pace).
    @ObservationIgnored var lessonQuestionWindow: TimeInterval = 25
    /// The paper you picked for every lesson. Nil is Automatic: each lesson gets one that suits its topic.
    var paper: KumoroPaper? = KumoroPaper(rawValue: UserDefaults.standard.string(forKey: "kumoro.paper") ?? "") {
        didSet {
            if persistsMode { UserDefaults.standard.set(paper?.rawValue, forKey: "kumoro.paper") }
            if ink.paper != nil, let paper { paperChoice = paper }   // the sheet that's up changes with it
        }
    }
    /// The line being said now, shown as one short subtitle under the orb (hands-free) instead of a text wall.
    private(set) var caption = ""
    /// "Step 2" while teaching.
    private(set) var captionTag: String?
    /// A spoken reply plays as subtitles; the full text stays in Activity.
    private(set) var replyAsCaptions = false
    private var captionGen = 0
    /// Teach mode's way of teaching this request.
    private(set) var teachStyle: KumoroMode.TeachStyle = .tutorial
    /// This request's look, once settled (see `settleLook`).
    var paperChoice: KumoroPaper?
    var inkChoice: DrawingStyle?
    var paperNow: KumoroPaper { paperChoice ?? paper ?? .plain }
    var inkNow: DrawingStyle { inkChoice ?? drawingStyle ?? (taskMode == .teach ? .sketchbook : .chalk) }
    /// The paper under the drawing, or nil when nothing is laid over your apps.
    var sheetPaper: KumoroPaper? { ink.paper == nil ? nil : paperNow }
    /// The last look given, so the next topic gets a different one.
    @ObservationIgnored private var lastLook: (goal: String, style: KumoroLessonStyle)?
    /// Until the model's first reply of a request: it may still choose a lesson, tour, tutorial or drawing.
    @ObservationIgnored private var outputOpen = false
    /// Scales lesson and subtitle pauses (tests use 0).
    @ObservationIgnored var lessonPace = 1.0
    /// Whiteboard lessons (tests replace these).
    @ObservationIgnored var boardLessonStart: (ExternalBoard, CGRect) async -> Void = { await KumoroBoard.startLesson(on: $0, viewBox: $1) }
    @ObservationIgnored var boardLessonStep: (String) async -> Bool = { await KumoroBoard.pasteStep($0) }
    /// How Kumoro helps (Auto picks per request): do it, teach it step by step, or draw it.
    var mode: KumoroMode = KumoroMode(rawValue: UserDefaults.standard.string(forKey: "kumoro.mode") ?? "") ?? .auto {
        didSet { if persistsMode { UserDefaults.standard.set(mode.rawValue, forKey: "kumoro.mode") } }
    }
    /// The pen you picked for every drawing. Nil is Automatic: it suits the topic.
    var drawingStyle: DrawingStyle? = DrawingStyle(rawValue: UserDefaults.standard.string(forKey: "kumoro.drawingStyle") ?? "") {
        didSet {
            if persistsMode { UserDefaults.standard.set(drawingStyle?.rawValue, forKey: "kumoro.drawingStyle") }
            if let drawingStyle, !ink.sketch.isEmpty { inkChoice = drawingStyle }   // what's on screen changes with it
        }
    }
    /// Only the actual app session writes user preferences; test and fixture sessions stay isolated.
    var persistsMode = false
    /// The mode of the request running now (Auto resolved).
    private(set) var taskMode: KumoroMode = .act
    /// Tutorial step numbers keep counting across turns of one request.
    private var tutorialSteps = 0
    private(set) var waitingForLearner = false
    private(set) var tutorialPaused = false
    private var checkStep = false
    private var handoff = false
    private var tutorialClick: (KumoroStep, KumoroLook)?
    private var consequentialAttempted = false
    private var stoppedPartial = false
    private var approvalStarted: TimeInterval = 0
    private var processingVoice = false
    @ObservationIgnored private var learnerInput: TimeInterval?
    @ObservationIgnored var simulateLearner = false

    /// A lesson, tutorial or tour is running, or what it (or a drawing) left is still on screen.
    var teachingUp: Bool {
        lessonLive != nil || waitingForLearner || ink.paper != nil
            || taskMode == .teach && (work != nil || !marks.isEmpty) || taskMode == .draw && !ink.sketch.isEmpty
    }
    /// "Hey Kumo, next" is "next".
    private static func unnamed(_ text: String) -> String { KumoroSpokenCommand.addressed(KumoroGate.normalized(text)) ?? text }
    private func leavesTeaching(_ text: String) -> Bool {
        teachingUp && approval == nil && KumoroLessonCommand.parse(Self.unnamed(text)) == .stop
    }
    /// Out of the lesson in one go: it stops, and everything it drew leaves the screen.
    func leaveTeaching() {
        finishAsking()
        stopTask(lessonLive != nil ? "Lesson stopped" : taskMode == .teach ? "Tutorial stopped" : "Stopped")
        clearMarks()
        clearCaption()
    }

    private func resetTeaching(clearing: Bool = true) {
        if clearing, taskMode == .teach || lessonLive != nil {
            marks = []
            pointing = []
            clearCaption()
        }
        handoff = false
        tutorialClick = nil
        waitingForLearner = false
        lessonLive = nil
        lessonAudio = nil
    }
    private(set) var stepCount = 0
    private(set) var takeoverNotice: String?
    /// Section B: exclusive composer ownership, takeover freeze, privacy epoch, and explicit follow-up queue.
    private(set) var composerState = KumoroComposerState()
    private(set) var takeoverFrozen = false
    private(set) var privacyEpoch = 0
    private(set) var checkpoint = KumoroTaskCheckpoint()
    var taskQueue: [KumoroQueuedTask] { checkpoint.queued }
    private var activeQueuedID: UUID?
    var queuePaused: Bool { checkpoint.paused }

    func pauseQueue() {
        // Allow a pending edit to finish and verify, but dispatch no new job.
        checkpoint.pause(purgeSensitive: false)
        queueAutoStartBlocked = true
    }
    var compactContext = UserDefaults.standard.bool(forKey: "kumoro.compactContext") {
        didSet { if persistsMode { UserDefaults.standard.set(compactContext, forKey: "kumoro.compactContext") } }
    }
    private(set) var savedScreenshot: URL?
    private var imageClipboardVersion: Int?
    var hasScreenshot: Bool { screenshot != nil && permission != .observeOnly && phase != .paused }
    private(set) var routines = KumoroRoutineLibrary()
    private(set) var routineOffer: String?
    private var offerLayout = ""
    private struct ReviewedEdit {
        let command: KumoroFieldCommand
        let expectedLayout: String?
        let target: KumoroKeyboardTarget?
        let receiptID: String?
    }
    private var pendingRoutine: ReviewedEdit?
    private(set) var receiptDraft: KumoroReceiptDraft?
    private(set) var readingReceipt = false
    private var receiptReadID = UUID()

    func closeReceipt() {
        receiptReadID = UUID()
        readingReceipt = false
        receiptDraft = nil
    }

    func reviewReceipt() async {
        guard hasScreenshot, let shot = screenshot, !ScreenPrivacy.paused, work == nil,
              !ScreenPrivacy.blocked(id: nil, name: shot.source, extra: ScreenPrivacy.exclusions),
              let image = NSBitmapImageRep(data: shot.png)?.cgImage else { return }
        closeReceipt()
        let id = receiptReadID
        readingReceipt = true
        let lines = await ScreenGuide.elements(from: image)
        guard id == receiptReadID else { return }
        readingReceipt = false
        guard hasScreenshot, screenshot?.png == shot.png, !ScreenPrivacy.paused, !Task.isCancelled else { return }
        receiptDraft = .review(lines)
    }

    func skipReceiptField(_ id: String) { receiptDraft?.skipField(id: id) }

    func enterReceiptField(_ id: String, value: String) {
        guard let item = receiptDraft?.fields.first(where: { $0.id == id }), !item.filledInDraft, !item.skippedByUser,
              let scope, let target = keyboardTarget(scope), work == nil, !isComposerOwned, !ScreenPrivacy.paused,
              phase == .ready || phase == .listening, permission != .observeOnly, mode.acts, receiptCheck == nil,
              !value.isEmpty, !value.contains(where: \.isNewline), value.count <= 120,
              !KumoroGate.looksLikeSecret(value) else { return }
        let command = KumoroFieldCommand(label: id.capitalized, value: value)
        pendingRoutine = ReviewedEdit(command: command, expectedLayout: nil, target: target, receiptID: id)
        begin("Review \(id) in \(target.app) without submitting")
    }
    private(set) var queueAutoStartBlocked = false
    @ObservationIgnored private var pendingTakeoverToken: UInt64 = 0
    @ObservationIgnored private var approvalFocusElement: Int?
    @ObservationIgnored private var approvalAnchorSnapshot: KumoroAnchor?
    @ObservationIgnored private var approvalStartedMonotonic: TimeInterval = 0
    @ObservationIgnored private var lastTaskRunID: String?
    var composerReadyForTyping: Bool { composerState.readyForTyping }
    var composerDraft: String { composerState.draft }
    var composerPromptHint: String { composerState.promptHint }
    var isComposerOwned: Bool { composerState.isOwned }

    // MARK: preferences
    /// Runs Siri-style commands; tests swap it so nothing touches the real Mac.
    var assistantRunner: (KumoroAssistantCommand) async -> String = { await KumoroAssistant.run($0) }
    var permission: KumoroPermission = KumoroPermission(rawValue: UserDefaults.standard.string(forKey: "kumoro.permission") ?? "") ?? .pauseOnRisk {
        didSet { if persistsMode { UserDefaults.standard.set(permission.rawValue, forKey: "kumoro.permission") } }
    }
    var speed: KumoroSpeed = KumoroSpeed(rawValue: UserDefaults.standard.string(forKey: "kumoro.speed") ?? "") ?? .standard {
        didSet {
            if persistsMode { UserDefaults.standard.set(speed.rawValue, forKey: "kumoro.speed") }
            if !claudeModel.isEmpty { claudeModel = "" }   // picking a speed goes back to that family
            resetPlanner()
        }
    }
    /// An exact Claude version ("claude-sonnet-5-6"); empty lets Claude Code decide the version for the speed's family.
    private(set) var claudeModel: String = {
        let saved = UserDefaults.standard.string(forKey: "kumoro.claudeModel") ?? ""
        return KumoroClaudeModels.exact.contains(saved) ? saved : ""
    }() {
        didSet { if persistsMode { UserDefaults.standard.set(claudeModel, forKey: "kumoro.claudeModel") }; resetPlanner() }
    }
    /// What the model menu shows and sets: a family name ("sonnet") or an exact version.
    var claudeChoice: String {
        get { claudeModel.isEmpty ? speed.modelAlias : claudeModel }
        set {
            guard newValue != claudeChoice else { return }
            if let s = KumoroSpeed.allCases.first(where: { $0.modelAlias == newValue }) { speed = s; return }
            guard KumoroClaudeModels.exact.contains(newValue) else { return }
            speed = KumoroClaudeModels.speed(of: newValue)
            claudeModel = newValue
        }
    }
    /// The version Claude Code last ran for each family.
    private(set) var claudeVersions = UserDefaults.standard.dictionary(forKey: "kumoro.claudeVersions") as? [String: String] ?? [:]
    private func learnClaudeVersion(_ id: String) {
        guard engine == .claude, claudeModel.isEmpty, KumoroClaudeModels.speed(of: id) == speed, claudeVersions[speed.modelAlias] != id else { return }
        claudeVersions[speed.modelAlias] = id
        if persistsMode { UserDefaults.standard.set(claudeVersions, forKey: "kumoro.claudeVersions") }
    }
    init(engine: KumoroEngine = KumoroEngine(rawValue: UserDefaults.standard.string(forKey: "kumoro.engine") ?? "") ?? .claude,
         localModel: KumoroLocalModel? = try? JSONDecoder().decode(KumoroLocalModel.self, from: UserDefaults.standard.data(forKey: "kumoro.localModel") ?? Data()),
         persistPreferences: Bool = false) {
        self.persistsMode = persistPreferences
        self.engine = engine
        engineChosen = !persistPreferences || Self.hasChosenEngine(.standard)
        self.localModel = localModel
    }

    /// On a new Mac nothing is used until the person picks it, even if Claude Code or Codex is installed.
    private(set) var engineChosen: Bool
    var chosenEngine: KumoroEngine? { engineChosen ? engine : nil }

    /// Copies from before this was asked used Claude Code without saving it. Only a Mac that has never opened Kumoro
    /// starts with no choice; the empty value remembers that until one is made.
    nonisolated static func hasChosenEngine(_ defaults: UserDefaults) -> Bool {
        if let saved = defaults.string(forKey: "kumoro.engine") { return !saved.isEmpty }
        guard !defaults.bool(forKey: KumoroOnboardingStore.launchedKey) else { return true }
        defaults.set("", forKey: "kumoro.engine")
        return false
    }

    var engine: KumoroEngine {
        didSet { engineChosen = true; if persistsMode { UserDefaults.standard.set(engine.rawValue, forKey: "kumoro.engine") }; resetPlanner() }
    }
    var codexEffort = KumoroCodexEffort(rawValue: UserDefaults.standard.string(forKey: "kumoro.codexEffort") ?? "") ?? .low {
        didSet {
            guard oldValue != codexEffort else { return }
            if persistsMode { UserDefaults.standard.set(codexEffort.rawValue, forKey: "kumoro.codexEffort") }
            if engine == .codex { resetPlanner() }
        }
    }
    var codexModel = UserDefaults.standard.string(forKey: "kumoro.codexModel") ?? CodexRunner.defaultModel {
        didSet {
            guard oldValue != codexModel else { return }
            if persistsMode { UserDefaults.standard.set(codexModel, forKey: "kumoro.codexModel") }
            if engine == .codex { resetPlanner() }
        }
    }
    private(set) var codexModels = CodexRunner.cachedModels
    private(set) var findingCodexModels = false

    // Keep a saved choice visible even if a refresh returns an incomplete catalog.
    var codexChoices: [ModelInfo] {
        if codexModels.contains(where: { $0.id == codexModel }) { return codexModels }
        return codexModels + [ModelInfo(id: codexModel, supportsVision: nil)]
    }

    var selectedCodexModel: ModelInfo {
        codexModels.first { $0.id == codexModel } ?? ModelInfo(id: codexModel, supportsVision: nil)
    }

    func refreshCodexModels() async {
        guard !findingCodexModels else { return }
        findingCodexModels = true
        defer { findingCodexModels = false }
        let models = await CodexRunner.listModels()
        guard !Task.isCancelled else { return }
        codexModels = models
    }

    func useCodex(_ id: String) {
        codexModel = id
        if engine != .codex { engine = .codex }
    }

    var localModel: KumoroLocalModel? {
        didSet {
            if persistsMode { UserDefaults.standard.set(try? JSONEncoder().encode(localModel), forKey: "kumoro.localModel") }
            resetPlanner()
        }
    }
    /// Local models found on this Mac's servers (refreshed when the window opens).
    private(set) var localModels: [KumoroLocalModel] = []
    private(set) var findingLocalModels = false
    func refreshLocalModels() async {
        findingLocalModels = true
        localModels = await KumoroLocalServers.discover()
        findingLocalModels = false
    }
    func useLocal(_ m: KumoroLocalModel) { localModel = m; engine = .local }
    func useClaude(_ choice: String) { claudeChoice = choice; engine = .claude }
    /// Running on this Mac (an open-source model or Apple's): no cloud quota, no call cap.
    var usingLocal: Bool { engine == .apple || engine == .local }
    var capabilities: KumoroCapabilities {
        let provider: KumoroCapabilities.Provider
        if !engineChosen { provider = .missing("choose an AI in Settings.") } else { switch engine {
        case .apple: provider = KumoroAppleModel.problem.map { .missing($0) } ?? .onMac("Apple’s on-device model")
        case .local: provider = localModel.map { .onMac("\($0.id) via \($0.server)") } ?? .missing("choose a local model in Settings.")
        case .claude: provider = .cloud("Claude Code")
        case .codex: provider = .cloud("Codex")
        case .api: provider = KumoroAPIAccount.shared.hasKey(apiChoice) == false
            ? .missing(KumoroAPIProblem.noKey(apiChoice.who).localizedDescription) : .cloud("your \(apiChoice.who) API key")
        } }
        return KumoroCapabilities(provider: provider, callCapReached: !usingLocal && callCapReached,
                                   accessibility: AXIsProcessTrusted(), screenRecording: CGPreflightScreenCaptureAccess(),
                                   microphone: AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
                                   watchOnly: permission == .observeOnly)
    }
    func useApple() { engine = .apple }
    /// The company, address and model used with the user's own API key. The key itself is only ever in the Keychain.
    var apiChoice = KumoroAPIChoice.saved() {
        didSet {
            guard oldValue != apiChoice else { return }
            if persistsMode { apiChoice.save() }
            if engine == .api { resetPlanner() }
        }
    }
    func useAPI(claude id: String) {
        apiChoice.provider = .anthropic
        apiChoice.claudeModel = id
        if engine != .api { engine = .api }
    }

    var sendPictures: Bool = UserDefaults.standard.bool(forKey: "kumoro.pictures") {
        didSet { if persistsMode { UserDefaults.standard.set(sendPictures, forKey: "kumoro.pictures") } }
    }
    var preferShortcuts = UserDefaults.standard.object(forKey: "kumoro.preferShortcuts") == nil || UserDefaults.standard.bool(forKey: "kumoro.preferShortcuts") {
        didSet { if persistsMode { UserDefaults.standard.set(preferShortcuts, forKey: "kumoro.preferShortcuts") } }
    }
    /// Muscle memory: repeat a goal done before from its remembered steps, without a model call per step.
    var muscleMemory: Bool = UserDefaults.standard.object(forKey: "kumoro.muscleOn") as? Bool ?? false {
        didSet { if persistsMode { UserDefaults.standard.set(muscleMemory, forKey: "kumoro.muscleOn") } }
    }
    @ObservationIgnored var muscleStore = KumoroMuscleStore(defaults: .standard)
    /// What worked in games played before, learned per document or window.
    @ObservationIgnored var gameProfiles = KumoroGameProfiles(defaults: .standard)
    /// What this task's watched plans did, and routes of cleared levels kept between runs.
    @ObservationIgnored var attempts = KumoroAttempts()
    @ObservationIgnored var routes = KumoroRouteStore()
    /// Which game the routes belong to: the focused page or window (no title text is logged).
    private func routeGame() -> String? {
        guard let scope, let target = keyboardTarget(scope), let focus = KumoroGameFocus.current(target) else { return nil }
        return KumoroGameProfile.key(app: target.app, focus: focus)
    }

    /// One watched plan: run it, log what happened, save the route when it cleared a level.
    private func runPlan(_ setup: KumoroGamePlan, look: KumoroLook?) async -> String? {
        guard let r = await playRealtime("maneuver", setup: setup, look: look) else { return nil }
        if setup.avatar != nil, !r.hasPrefix("FAILED"), let done = attempts.record(setup.moves, outcome: r), let game = routeGame() {
            routes.save(game: game, level: done.level, route: done.route)
            Log.app.notice("kumoro realtime: saved a route of \(done.route.count) plans for a cleared level")
        }
        return r
    }

    /// Replays a cleared level's saved plans locally, one after another, until one goes wrong (then the model takes over).
    private func replayRoute(_ setup: KumoroGamePlan, look: KumoroLook?) async -> String {
        guard let level = setup.level, let game = routeGame(), let plans = routes.route(game: game, level: level), !plans.isEmpty else {
            return "FAILED: No saved route for that level here. Plan it with maneuver."
        }
        var done = 0
        for moves in plans {
            var step = setup
            step.moves = moves
            step.avatar = setup.avatar ?? .named(.red)
            guard let r = await runPlan(step, look: nil) else { return "Replay stopped: the window couldn't be watched." }
            if r.hasPrefix("FAILED") { return "Replay stopped after \(done) of \(plans.count) saved plans: " + r }
            done += 1
            if r.contains("level is complete") { return "Replayed level \(level)'s saved route (\(done) plans). " + r }
            if r.contains("Lost a life") || r.contains("disappeared") || r.contains("Nothing moved") {
                return "Replay of level \(level) went wrong at saved plan \(done) of \(plans.count): " + r + " Plan from here."
            }
        }
        return "Replayed all \(plans.count) saved plans of level \(level), but the level didn't report complete. Look and continue."
    }
    /// Learned goals, for Settings.
    var learnedRoutines: [KumoroRoutine] { _ = muscleVersion; return KumoroMuscle.all(muscleStore) }
    private var muscleVersion = 0
    func forgetRoutines(_ goal: String? = nil) { KumoroMuscle.forget(goal, muscleStore); muscleVersion += 1 }
    /// Silent until someone asks for a voice. Lessons do speak: there your eyes are on the drawing.
    var speakReplies: Bool = UserDefaults.standard.bool(forKey: "kumoro.speak") {
        didSet {
            if persistsMode { UserDefaults.standard.set(speakReplies, forKey: "kumoro.speak") }
            if !speakReplies { interruptSpeech() }
        }
    }
    /// Speak lessons and tutorials even when replies are silent. Everything else keeps following `speakReplies`.
    var speakLessons: Bool = UserDefaults.standard.object(forKey: "kumoro.speakLessons") as? Bool ?? true {
        didSet { if persistsMode { UserDefaults.standard.set(speakLessons, forKey: "kumoro.speakLessons") } }
    }
    /// The speaker button on a lesson: for this lesson only, then the settings decide again.
    private(set) var lessonAudio: Bool?
    var speaksLesson: Bool { lessonAudio ?? (speakReplies || speakLessons) }
    func toggleLessonAudio() {
        let on = !speaksLesson
        lessonAudio = on
        if !on { interruptSpeech() } else if !caption.isEmpty, lessonLive?.paused != true, !tutorialPaused { speakNow(caption) }
    }
    /// 0.2 slow (easy to follow) … 4 fast.
    var mouseSpeed: Double = UserDefaults.standard.object(forKey: "kumoro.mouseSpeed") == nil ? 1.6 : UserDefaults.standard.double(forKey: "kumoro.mouseSpeed") {
        didSet { if persistsMode { UserDefaults.standard.set(mouseSpeed, forKey: "kumoro.mouseSpeed") } }
    }
    var callCap: Int = UserDefaults.standard.object(forKey: "kumoro.callCap") == nil ? 200 : UserDefaults.standard.integer(forKey: "kumoro.callCap") {
        didSet { if persistsMode { UserDefaults.standard.set(callCap, forKey: "kumoro.callCap") } }
    }
    /// 0 turns the session limit off.
    var callCapReached: Bool { callCap > 0 && callsThisSession >= callCap }
    static let overlayDefault = "#141414"
    /// The old navy default, and what the colour picker turned it into just by opening Settings, were never a choice.
    nonisolated static func overlayColor(saved: String?) -> String {
        saved.flatMap { ["#0B1E3A", "#0A1D37"].contains($0.uppercased()) ? nil : $0 } ?? overlayDefault
    }
    var overlayBackground: String = KumoroSession.overlayColor(saved: UserDefaults.standard.string(forKey: "kumoro.overlayBg")) {
        didSet { if persistsMode { UserDefaults.standard.set(overlayBackground, forKey: "kumoro.overlayBg") } }
    }
    var overlayText: String = UserDefaults.standard.string(forKey: "kumoro.overlayText") ?? "#FFFFFF" {
        didSet { if persistsMode { UserDefaults.standard.set(overlayText, forKey: "kumoro.overlayText") } }
    }
    var rules: [KumoroRule] = (try? JSONDecoder().decode([KumoroRule].self, from: UserDefaults.standard.data(forKey: "kumoro.rules") ?? Data())) ?? [] {
        didSet { if persistsMode { UserDefaults.standard.set(try? JSONEncoder().encode(rules), forKey: "kumoro.rules") } }
    }
    private(set) var usage: KumoroUsage = (try? JSONDecoder().decode(KumoroUsage.self, from: UserDefaults.standard.data(forKey: "kumoro.usage") ?? Data())) ?? KumoroUsage()
    var transcription = UserDefaults.standard.string(forKey: "kumoro.transcription") ?? KumoroParakeet.defaultEngine(python: KumoroParakeet.python) {
        didSet {
            guard persistsMode else { return }
            UserDefaults.standard.set(transcription, forKey: "kumoro.transcription")
            let app = AppState.shared
            app.wakeWord.stop()
            app.wakeRetryAt = .distantPast
            if transcription == "apple", wakeEnabled { Task { _ = await app.permissions.ensure(.speechRecognition) } }
        }
    }
    private(set) var installingParakeet = false
    private(set) var parakeetStatus: String?
    /// How far the whole install is, 0…1. It never goes back.
    private(set) var parakeetPart = 0.0
    /// Asked for but not finished: carried on after a restart, which macOS itself asks for during setup.
    static let parakeetWantedKey = "kumoro.parakeetWanted"

    /// Installs Parakeet in the background. Apple Speech keeps listening until Parakeet has been checked, then it takes over.
    func installParakeet() {
        guard !installingParakeet else { return }
        installingParakeet = true
        parakeetStatus = KumoroParakeetInstaller.Stage.tools.line
        UserDefaults.standard.set(true, forKey: Self.parakeetWantedKey)
        Task {
            let outcome = await KumoroParakeetInstaller.shared.install { stage in
                Task { @MainActor in 
                    guard self.installingParakeet else { return }
                    self.parakeetStatus = stage.line
                    self.parakeetPart = max(self.parakeetPart, stage.overall)
                }
            }
            // A session that is listening keeps the recognizer it started with.
            while outcome == .ready, isActive { try? await Task.sleep(for: .seconds(1)) }
            installingParakeet = false
            parakeetPart = 0
            switch outcome {
            case .ready:
                parakeetStatus = nil
                // Apple Speech may have been picked while this was finishing: the newest choice counts.
                if UserDefaults.standard.bool(forKey: Self.parakeetWantedKey) { transcription = "parakeet" }
                UserDefaults.standard.removeObject(forKey: Self.parakeetWantedKey)
                if transcription == "parakeet" {
                    AppState.shared.settings.ttsEngine = .local   // used only for what is read aloud
                    UISound.done.play()
                    KumoroToast.show("The natural voice is ready.", symbol: "checkmark.circle.fill", color: .green)
                }
            case .failed(let why):
                parakeetStatus = why
                KumoroToast.show("The natural voice didn’t install. Apple’s voice still works. Try again in Settings › Voice.", symbol: "exclamationmark.triangle.fill", color: .orange)
            case .cancelled: parakeetStatus = nil
            }
            AppState.shared.wakeRetryAt = .distantPast
        }
    }

    func useAppleSpeech() {
        UserDefaults.standard.removeObject(forKey: Self.parakeetWantedKey)
        if installingParakeet { KumoroParakeetInstaller.shared.cancel() }
        parakeetStatus = nil
        if transcription != "apple" { transcription = "apple" }
        AppState.shared.settings.ttsEngine = .system
    }

    func useParakeet() {
        if KumoroParakeet.ready { transcription = "parakeet" } else { installParakeet() }
    }

    func resumeParakeetInstall() {
        if UserDefaults.standard.bool(forKey: Self.parakeetWantedKey) { installParakeet() }
    }

    var wakeEnabled = UserDefaults.standard.bool(forKey: "kumoro.wake") {
        didSet {
            guard persistsMode else { return }
            UserDefaults.standard.set(wakeEnabled, forKey: "kumoro.wake")
            let app = AppState.shared
            app.wakeWord.stop()
            app.wakeRetryAt = .distantPast
            if wakeEnabled {
                wakeMuted = false
                Task {
                    for kind in KumoroVoice.permissions {
                        guard wakeEnabled, await app.permissions.ensure(kind) else { return }
                    }
                    app.wakeRetryAt = .distantPast
                }
            }
        }
    }
    var wakeMuted = UserDefaults.standard.bool(forKey: "kumoro.wakeMuted") {
        didSet { if persistsMode { UserDefaults.standard.set(wakeMuted, forKey: "kumoro.wakeMuted") } }
    }
    var standbyListening = false
    var lastWakeError: String?
    var numbersEnabled = UserDefaults.standard.bool(forKey: "kumoro.numbers") {
        didSet {
            if !numbersEnabled { labels = nil }
            if persistsMode { UserDefaults.standard.set(numbersEnabled, forKey: "kumoro.numbers") }
        }
    }
    var dictationEnabled = UserDefaults.standard.bool(forKey: "kumoro.dictation") {
        didSet {
            if !dictationEnabled { field = nil }
            if persistsMode { UserDefaults.standard.set(dictationEnabled, forKey: "kumoro.dictation") }
        }
    }
    /// Spoken words come out as the text you meant (filler gone, punctuation, lists), like Wispr Flow. On unless turned off.
    var dictationFormatted = UserDefaults.standard.object(forKey: "kumoro.dictationFormat") as? Bool ?? true {
        didSet { if persistsMode { UserDefaults.standard.set(dictationFormatted, forKey: "kumoro.dictationFormat") } }
    }
    /// Seconds of stillness after the user's own mouse or keyboard input before a paused task carries on.
    /// 0: the user's input stops the task instead.
    var resumeAfterInput = UserDefaults.standard.object(forKey: "kumoro.resumeAfterInput") as? Double ?? KumoroUserHold.defaultResume {
        didSet {
            userHold.resumeAfter = resumeAfterInput
            if persistsMode { UserDefaults.standard.set(resumeAfterInput, forKey: "kumoro.resumeAfterInput") }
        }
    }
    /// The task is waiting for the user to finish with the mouse or keyboard.
    private(set) var pausedForUser = false
    @ObservationIgnored private(set) var userHold = KumoroUserHold(
        resumeAfter: UserDefaults.standard.object(forKey: "kumoro.resumeAfterInput") as? Double ?? KumoroUserHold.defaultResume)
    /// The step being sent right now, cancelled on its own when the user takes the mouse or keyboard.
    @ObservationIgnored private var currentAction: Task<String, Error>?
    /// A real-time game is being played: the user's input there means they took over.
    @ObservationIgnored private var playingRealtime = false
    /// The frontmost app when a pause began; switching apps while paused ends the task.
    @ObservationIgnored var frontApp: () -> pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier }
    @ObservationIgnored private var pausedInApp: pid_t?
    /// Speech heard while the last utterance is still being tidied up, typed next in order.
    @ObservationIgnored private var dictationQueue: [String] = []
    var controlsEnabled = UserDefaults.standard.bool(forKey: "kumoro.controls") {
        didSet { if persistsMode { UserDefaults.standard.set(controlsEnabled, forKey: "kumoro.controls") } }
    }
    private(set) var labels: KumoroLabels?
    private var field: KumoroField? {
        didSet {
            if (oldValue == nil) != (field == nil) {
                voice?.pause = field == nil ? KumoroVoice.requestPause : 1.8
                voice?.discardUtterance()
            }
        }
    }
    private var waiting = false
    private var heldGoal: String?
    private var paragraph: (source: KumoroField, text: String)?
    private var newNote: KumoroField?
    private var noteTitleLength = 0
    private var lastHeard = ""
    private var lastScroll: String?
    private var ending = false
    private var followWindow = false
    private(set) var voiceOn = false
    private(set) var voiceConnection = KumoroVoiceConnection()
    var connectingVoice: Bool { voiceConnection.pending }
    var voiceLive: Bool { voiceOn && !connectingVoice && phase != .paused }
    var orbMeter: KumoroOrbMeter? { voiceLive ? voice?.orbMeter : nil }

    func announceScope() {
        followWindow = true
        if case .window(_, let app, _) = scope { showReply("Listening in the active \(app) window.") }
    }

    /// Verified completion, time to first action, and local versus model work, across launches.
    private(set) var metrics = KumoroMetrics.load()
    @ObservationIgnored private var trace: KumoroMetrics.Trace?
    /// The last finished task's trace (for tests and timing).
    @ObservationIgnored private(set) var lastTrace: KumoroMetrics.Trace?
    /// True while a step comes from a local path (a shortcut or a learned routine), not a model reply.
    @ObservationIgnored private var actingLocally = false
    /// When the last input went out, for timing labels on stitched frames.
    @ObservationIgnored private var waitBaseline: TimeInterval?
    @ObservationIgnored private var lastActionAt: TimeInterval?

    // MARK: parts (injectable for tests)
    @ObservationIgnored var makePlanner: ((KumoroPlannerRole) -> KumoroPlanning?)?
    @ObservationIgnored private var activeArtist: KumoroPlanning?
    @ObservationIgnored var savedFunctions: () -> [SavedFunction] = { AppState.shared.settings.savedFunctions }
    @ObservationIgnored var keyboardTarget: (KumoroScope) -> KumoroKeyboardTarget? = { KumoroKeyboardTarget.current($0) }
    /// What is in front, for the input guard (the same check every step's input passes).
    @ObservationIgnored var inputState: () -> KumoroInputState = { KumoroInputGuard.read() }
    /// Why there's no keyboard target (for a specific error); tests leave it at the live check.
    @ObservationIgnored var targetProblem: (KumoroScope) -> Result<KumoroKeyboardTarget, KumoroFocusProblem> = { KumoroKeyboardTarget.resolve($0) }
    /// The app and window in front now, to check a reading still applies before input. Nil in tests: no check.
    @ObservationIgnored var anchorNow: () -> KumoroAnchor? = { KumoroAnchor.current() }
    @ObservationIgnored var menuReader: ((pid_t) async -> KumoroMenu)?
    @ObservationIgnored private var menuCache: (target: KumoroKeyboardTarget, at: TimeInterval, menu: KumoroMenu)?
    @ObservationIgnored var actor: KumoroActing = KumoroExecutor()
    @ObservationIgnored lazy var looker: (KumoroScope, Bool) async throws -> KumoroLook = { [weak self] scope, pictures in
        guard let self else { throw CancellationError() }
        // A popup or autocomplete bubble can come and go during the read: settle briefly and read again
        // (twice at most) instead of ending the task.
        for attempt in 0..<3 {
            do { return self.followed(try await self.capture.look(scope, picture: pictures)) } catch CaptureError.changed(let why) where attempt < 2 {
                Log.app.notice("kumoro look: screen changed during the read, reading again (\(why, privacy: .public))")
                try await Task.sleep(for: .milliseconds(150))
            }
        }
        return self.followed(try await self.capture.look(scope, picture: pictures))
    }

    /// Moves the floating control to the monitor of the window Kumoro just read (multiple monitors).
    private func followed(_ look: KumoroLook) -> KumoroLook {
        guard startCapture else { return look }
        let window = look.keyboardTarget.flatMap { Self.windowBounds($0.window) }
        followStage(reading: window ?? look.viewport.frame)
        return look
    }

    nonisolated static func windowBounds(_ id: CGWindowID) -> CGRect? {
        guard id != 0, let info = CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]],
              let dict = info.first?[kCGWindowBounds as String] as? NSDictionary,
              let rect = CGRect(dictionaryRepresentation: dict as CFDictionary), !rect.isEmpty else { return nil }
        return rect
    }
    @ObservationIgnored var lookTimeout: Double = 15
    /// Speaks with the voice chosen in settings (the local VibeVoice engine when it's on and ready).
    @ObservationIgnored var speak: (String, @escaping () -> Void) -> Void = { text, finished in
        AppState.shared.speech.speak(text, voiceIdentifier: AppState.shared.settings.voiceIdentifier, completion: finished)
    }
    @ObservationIgnored var stopSpeaking: () -> Void = { AppState.shared.speech.stopSpeaking() }
    private var playbackID: UUID?
    var isSpeaking: Bool { playbackID != nil }
    @ObservationIgnored var clock: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    @ObservationIgnored var startCapture = true
    @ObservationIgnored let memory = KumoroMemory(ocr: KumoroMemory.visionOCR)
    @ObservationIgnored private lazy var capture = KumoroCapture(memory: memory)
    @ObservationIgnored private var planner: KumoroPlanning?
    @ObservationIgnored private var inputTiming: KumoroInputTiming?
    @ObservationIgnored private var speechTiming: KumoroSpeechTiming?
    private var approvalBeforeFirstInput = 0
    private var speechEnd: TimeInterval = 0
    private var speechRevision = 0
    private var coldSpeech = true
    private var quiet = false
    /// Spoken feedback detail: "concise" speaks only the first sentence (the caption keeps the whole reply).
    var concise = UserDefaults.standard.object(forKey: "kumoro.concise") as? Bool ?? true {
        didSet { if persistsMode { UserDefaults.standard.set(concise, forKey: "kumoro.concise") } }
    }

    /// The first sentence of a reply, for concise narration.
    nonisolated static func firstSentence(_ text: String) -> String {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var i = t.startIndex
        while i < t.endIndex {
            let c = t[i]
            let next = t.index(after: i)
            if ".!?".contains(c), next == t.endIndex || t[next].isWhitespace {
                // Skip decimals and abbreviations such as "e.g." by requiring a following capital or the end.
                if next == t.endIndex { return t }
                let rest = t[next...].drop(while: \.isWhitespace)
                if let f = rest.first, f.isUppercase || f.isNumber || f == "“" || f == "\"" { return String(t[...i]) }
            }
            i = next
        }
        return t
    }

    private var speechMs: Int {
        KumoroSpeechTiming.elapsed(speechEnd, clock(), approval: speechTiming?.approvalMs ?? 0)
    }

    private func recordScreen() {
        if trace?.captureAxAt == nil { trace?.captureAxAt = clock() }
        guard speechTiming != nil, speechTiming?.screenMs == nil else { return }
        let ms = speechMs
        speechTiming?.screenMs = ms
    }

    private func verifiedNow() {
        trace?.verified = true
        if trace?.verifiedAt == nil { trace?.verifiedAt = clock() }
        if speechTiming?.verificationMs == nil {
            let ms = speechMs
            speechTiming?.verificationMs = ms
        }
    }

    private func finishSpeechTiming(_ reason: String) {
        guard var timing = speechTiming else { return }
        timing.completionMs = speechMs
        timing.glideP95Ms = inputTiming?.glideP95
        if let first = inputTiming?.first {
            timing.moved(KumoroSpeechTiming.elapsed(speechEnd, first, approval: approvalBeforeFirstInput))
        }
        timing.date = Date()
        timing.build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        timing.runID = trace?.runID
        timing.calls = trace?.timing.compactMap(\.reason)
        timing.reason = reason
        if let trace, callsThisSession > trace.calls { timing.route = "model" }
        speechTiming = nil
    }

    /// Finish plain settings and fields from what the Mac reads back, without another model call.
    /// Off: two reviews kept finding requests it would call finished with work left, and no live run ever used it.
    @ObservationIgnored var hostProof = UserDefaults.standard.object(forKey: "kumoro.hostProof") as? Bool ?? false
    @ObservationIgnored private var voice: KumoroVoice?
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var approvalWaiter: CheckedContinuation<Bool, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var monitors: [Any] = []
    @ObservationIgnored private var actingUntil: Date = .distantPast
    @ObservationIgnored private var meterTask: Task<Void, Never>?
    @ObservationIgnored private var speculative: (text: String, revision: Int)?
    @ObservationIgnored private var finalized = true
    @ObservationIgnored private var finalWaiter: CheckedContinuation<Bool, Never>?
    @ObservationIgnored private var stablePartial: Task<Void, Never>?
    /// Called when the UI should show or hide the orb and overlay.
    @ObservationIgnored var onPresent: (Bool) -> Void = { _ in }

    static let maxRounds = 30
    /// A task keeps going while it makes progress; the session's model-call cap bounds cost. This is only a backstop.
    static let roundCeiling = 600
    /// Turns in a row where nothing on screen changed before Kumoro stops and hands back.
    static let stallRounds = 10

    /// Opening a web address or pressing Return usually loads a new page: let it settle (up to 2.5 s) before the
    /// next look, so the model doesn't spend turns reporting "still loading".
    nonisolated static func navigates(_ step: KumoroStep) -> Bool {
        switch step {
        case .openURL, .open: true
        case .key(let k): ["return", "enter"].contains(k.lowercased())
        default: false
        }
    }

    /// A turn made progress when one of its steps changed the screen.
    nonisolated static func madeProgress(_ results: [String]) -> Bool {
        // A step that was refused or failed did nothing: a model repeating it would otherwise go on for ever.
        results.contains { !$0.contains("nothing changed on screen") && !$0.hasPrefix("No targets matched") && !$0.hasPrefix("FAILED") && !$0.hasPrefix("BLOCKED") }
    }

    var isActive: Bool { phase != .off }
    var modelLabel: String {
        guard engineChosen else { return "Choose an AI" }
        if engine == .codex {
            let name = codexModel == CodexRunner.defaultModel ? (resolvedModel ?? "Default") : codexModel
            return "Codex · " + name
        }
        if engine == .apple { return KumoroAppleModel.label }
        if engine == .local { return localModel?.id ?? "Choose local model" }
        if engine == .api { return apiChoice.label }
        return "Claude Code · " + KumoroClaudeModels.name(resolvedModel ?? (claudeModel.isEmpty ? speed.family : claudeModel))
    }

    nonisolated static func pretty(_ id: String) -> String {
        // "claude-haiku-5-5" → "Claude Haiku 5.5"
        let parts = id.split(separator: "-").map(String.init)
        guard parts.first == "claude", parts.count >= 2 else { return id }
        let name = parts[1].capitalized
        let version = parts.dropFirst(2).prefix { $0.allSatisfy(\.isNumber) }.joined(separator: ".")
        return "Claude \(name)" + (version.isEmpty ? "" : " \(version)")
    }

    // MARK: start / stop

    /// Starts a session on a scope. Nothing is captured until this is called; it is never called at launch.
    func start(scope: KumoroScope, voice wantVoice: Bool) async {
        guard !ending, !startCapture || !ScreenPrivacy.paused else { return }
        if isActive { await end(reason: nil) }
        guard !startCapture || AppState.shared.permissions.state(.screenRecording) == .allowed else {
            lastError = "Kumoro needs Screen Recording. Turn it on in System Settings › Privacy & Security › Screen & System Audio Recording."
            return
        }
        guard !startCapture || AXIsProcessTrusted() else {
            lastError = "Kumoro needs Accessibility to use the mouse and keyboard. Turn it on in System Settings › Privacy & Security › Accessibility."
            return
        }
        generation &+= 1
        let startingGeneration = generation
        self.scope = scope
        lastError = nil
        reply = nil
        say = ""
        log = []
        marks = []
        coldSpeech = true
        quiet = false
        stoppedPartial = false
        callsThisSession = 0
        let voiceRequest = wantVoice ? voiceConnection.begin() : nil
        phase = .ready
        onPresent(true)
        if startCapture { installMonitors() }
        startMeter()
        if startCapture {
            feedStatus = "Starting…"
            capture.onStopped = { [weak self] why in
                if why == ScreenPrivacy.notice { self?.pause() }
                self?.note(.warning, "Live view stopped: \(why)")
            }
            do { try await capture.start(scope) } catch { note(.warning, "Live view didn't start: \(error.localizedDescription). Kumoro will look before each step instead.") }
            guard generation == startingGeneration, phase != .paused else { return }
            if preferShortcuts { Task { [weak self] in
                guard let self else { return }
                _ = await self.menu(for: self.keyboardTarget(scope))
            } }
        }
        if let voiceRequest, voiceConnection.request == voiceRequest { setVoice(true) }
    }

    /// Ends the session: stops capture and mic, cancels model work, clears overlays and forgets everything seen.
    private func purgeTaskState() {
        eyes.close()
        checkpoint = KumoroTaskCheckpoint()
        activeQueuedID = nil
        clearMarks()
        backdrop = nil
        bubbles = []
        starters = []
        batchProgress = nil
        closeReceipt()
        pendingRoutine = nil
        routineOffer = nil
        routines = KumoroRoutineLibrary()
        savedScreenshot = nil
        imageClipboardVersion = nil
        queueAutoStartBlocked = true
        takeoverFrozen = false
        receiptCheck = nil
        composerState.cancel(at: clock())
        composerState.saveDraft("", at: clock())
        KumoroControlController.setComposerOwnership(false, token: composerState.token)
    }

    func end(reason: String?) async {
        guard isActive, !ending else { return }
        circleQuestion = nil
        finishSpeechTiming("ended")
        ending = true
        purgeTaskState()
        defer { ending = false }
        stablePartial?.cancel()
        speculative = nil
        setVoice(false)
        labels = nil
        waiting = false
        followWindow = false
        heldGoal = nil
        lastHeard = ""
        paragraph = nil
        newNote = nil
        lastScroll = nil
        generation &+= 1
        revision &+= 1
        resetTeaching()
        work?.cancel(); work = nil
        resolveApproval(false)
        resolveFinal(false)
        planner?.cancel()
        activeArtist?.cancel()
        actor.releaseHeld()
        capture.stop()
        menuCache = nil
        feedStatus = "Off"
        await pendingPurge?.value
        pendingPurge = nil
        removeMonitors()
        meterTask?.cancel(); meterTask = nil
        await memory.purge()
        if let goal { recents.insert(KumoroRecent(goal: goal, outcome: reason ?? "Stopped"), at: 0) }
        goal = nil
        lastFinished = nil
        screenshot = nil
        lastScreenshotSource = nil
        pendingScreenshot = nil
        pendingRaycastChoice = nil
        conversation = []          // the conversation is this session's only
        answerParts = []
        approval = nil
        marks = []
        reply = nil
        say = ""
        partialTranscript = ""
        speculative = nil
        phase = .off
        onPresent(false)
        if let reason { lastError = reason }
        saveUsage()
    }

    /// The stop button can stop just the task while keeping the session open.
    /// Stop wins over queued requests, voice finals, delayed provider output, and approvals.
    func stopTask(_ why: String = "Stopped", preserveUtterance: Bool = false) {
        queueAutoStartBlocked = true
        if why == "Stopped" { eyes.close() }       // you said stop, or pressed Esc
        pendingRoutine = nil
        work?.cancel()
        currentAction?.cancel()
        actor.releaseHeld()
        clearUserHold()
        finishSpeechTiming("interrupted")
        interruptSpeech()
        if !preserveUtterance {
            voice?.discardUtterance()
            stoppedPartial = false
            pendingScreenshot = nil
            pendingRaycastChoice = nil
        }
        if composerState.isOwned {
            composerState.cancel(at: clock())
            KumoroControlController.setComposerOwnership(false, token: composerState.token)
        }
        labels = nil
        field = nil
        waiting = false
        heldGoal = nil
        if captionTag == "Reflex" { clearCaption() }
        stablePartial?.cancel()
        speculative = nil
        revision &+= 1
        resetTeaching()
        work?.cancel(); work = nil
        resolveApproval(false)
        resolveFinal(false)
        planner?.cancel()
        activeArtist?.cancel()
        approval = nil
        if let g = goal { recents.insert(KumoroRecent(goal: g, outcome: why), at: 0); remember(g, outcome: why); goal = nil }
        say = why
        if isActive { phase = voiceOn ? .listening : .ready }
    }

    func pause() {
        guard isActive, phase != .paused else { return }
        privacyEpoch &+= 1
        purgeTaskState()
        screenshot = nil
        lastScreenshotSource = nil
        pendingScreenshot = nil
        pendingRaycastChoice = nil
        stopTask("Paused")
        paragraph = nil
        newNote = nil
        capture.stop()
        menuCache = nil
        feedStatus = "Paused"
        pendingPurge = Task { [memory] in await memory.purge() }
        voice?.stop()
        if voiceLive { UISound.listenEnd.play() }
        voiceConnection.cancel()
        phase = .paused
    }

    // MARK: Section B — exclusive correction composer & explicit task queue

    /// Suspends outgoing dispatch immediately, invalidates in-flight callbacks, releases held input,
    /// and grants exclusive ownership to the correction composer until submit or cancel.
    @discardableResult
    func beginCorrection() -> UInt64 {
        let now = clock()
        revision &+= 1
        stablePartial?.cancel()
        speculative = nil
        resolveFinal(false)
        if work != nil {
            work?.cancel()
            actor.releaseHeld()
            planner?.cancel()
            activeArtist?.cancel()
        }
        clearUserHold()   // the box held the task until the first letter; from here the correction does
        resolveApproval(false)
        approval = nil
        let target = startCapture ? anchorNow() : nil
        let token = composerState.beginCorrection(target: target, revision: revision, at: now)
        KumoroControlController.setComposerOwnership(true, token: token)
        return token
    }

    @discardableResult
    func confirmComposerFocus(token: UInt64, panelKey: Bool, editorFocused: Bool, firstResponderClass: String) -> Bool {
        composerState.confirmFocus(token: token, panelKey: panelKey, editorFocused: editorFocused,
                                   firstResponderClass: firstResponderClass, at: clock())
    }

    /// The typing box opened or closed over a running task. Opening it only holds the task; it's typing that corrects
    /// it, so closing an empty box lets it carry on.
    func composerOpen(_ open: Bool) {
        guard open else {
            userHold.pin(false, at: clock())
            return
        }
        guard work != nil, taskMode.acts, userHold.pauses, !playingRealtime, approval == nil else { return }
        let first = !userHold.paused
        userHold.pin(true, at: clock())
        currentAction?.cancel()
        actor.releaseHeld()
        if first {
            pausedInApp = frontApp()
            pausedForUser = true
        }
    }

    func updateComposerDraft(_ text: String) {
        composerState.saveDraft(text, at: clock())
    }

    func userSwitchedAppDuringCorrection() {
        guard composerState.isOwned else { return }
        composerState.noteUserAppSwitch(at: clock())
        if work != nil { stopTask("The active app changed. Task stopped.") }
        KumoroControlController.setComposerOwnership(false, token: composerState.token)
    }

    func cancelCorrection(token: UInt64? = nil) {
        guard composerState.cancel(token: token, at: clock()) else { return }
        KumoroControlController.setComposerOwnership(false, token: composerState.token)
        if work != nil { stopTask("Correction cancelled. Task stopped.") }
    }

    /// Submits a correction only after verifying token and target anchor; keeps draft on drift.
    @discardableResult
    func submitCorrection(token: UInt64, text: String, requireSameTarget: Bool = true) -> Bool {
        guard composerReadyForTyping, !startCapture || KumoroControlController.current?.editorReady == true else { return false }
        if requireSameTarget && startCapture && composerState.targetAnchor?.window == nil {
            lastError = "Select the intended window before correcting this task."
            return false
        }
        let current = startCapture ? anchorNow() : nil
        if requireSameTarget && startCapture && current?.window == nil { return false }
        switch composerState.submit(token: token, text: text, currentAnchor: current,
                                    requireSameTarget: requireSameTarget && startCapture, at: clock()) {
        case .accepted(let clean, _):
            KumoroControlController.setComposerOwnership(false, token: composerState.token)
            KumoroControlController.releaseKeyboard()
            takeoverFrozen = false
            queueAutoStartBlocked = false
            if case .addNext(let queued) = KumoroTaskIntent.classify(clean, hasActiveTask: work != nil) {
                stopTask("Previous task interrupted. Review the queue to continue.")
                addNext(queued)
            } else { submit(clean) }
            return true
        case .rejectedTargetDrifted(let reason):
            KumoroControlController.setComposerOwnership(true, token: composerState.token)
            lastError = "Target changed before resuming (\(reason)). Your draft was kept."
            return false
        case .staleToken, .empty:
            return false
        }
    }

    func addNext(_ raw: String) {
        let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        let sensitive = KumoroGate.looksLikeSecret(clean)
        guard !ScreenPrivacy.paused, phase != .paused, isActive else { return }
        guard !sensitive else { showReply("Sensitive details cannot be queued."); return }
        checkpoint.enqueue(clean)
        note(.user, "Queued: \(sensitive ? "[sensitive item redacted]" : clean)")
        // Queueing must not replace an active reply or approval.
    }

    func removeQueuedTask(id: UUID) {
        checkpoint.removeQueued(id: id)
    }

    func moveQueuedTask(from: Int, to: Int) {
        checkpoint.reorderQueued(from: from, to: to)
    }

    func clearQueue() {
        for item in taskQueue { checkpoint.removeQueued(id: item.id) }
        checkpoint.resumeQueue()
    }

    func continueQueue() {
        guard !taskQueue.isEmpty, work == nil, phase == .ready || phase == .listening,
              !composerState.isOwned, approval == nil, receiptCheck == nil, !ScreenPrivacy.paused else { return }
        takeoverFrozen = false
        checkpoint.resumeQueue()
        queueAutoStartBlocked = false
        runNextQueuedTaskIfAllowed()
    }

    func runNextQueuedTaskIfAllowed() {
        guard isActive, phase == .ready || phase == .listening,
              work == nil, !takeoverFrozen, !queueAutoStartBlocked, !composerState.isOwned,
              !taskQueue.isEmpty, receiptCheck == nil, !ScreenPrivacy.paused else { return }
        guard let next = checkpoint.dequeueNextIfAllowed() else { return }
        begin(next.text)
        activeQueuedID = next.id
        checkpoint.markPendingProof(stepID: next.id.uuidString)
    }

    func resume() async {
        guard phase == .paused, let scope else { return }
        guard !ScreenPrivacy.paused else { lastError = ScreenPrivacy.notice; return }
        guard !startCapture || (AXIsProcessTrusted() && CGPreflightScreenCaptureAccess()) else {
            lastError = "Restore Accessibility and Screen Recording, then resume."
            return
        }
        let gen = generation
        await pendingPurge?.value
        guard phase == .paused, generation == gen else { return }
        pendingPurge = nil
        if startCapture { try? await capture.start(scope) }
        guard phase == .paused, gen == generation, !ending, !ScreenPrivacy.paused else { return }
        lastError = nil
        phase = .ready
        if voiceOn { setVoice(true) }
    }

    /// Risky everyday steps (send, post, delete) get a quick model check instead of always stopping to ask.
    var autoReview = UserDefaults.standard.object(forKey: "kumoro.autoReview") as? Bool ?? true {
        didSet { if persistsMode { UserDefaults.standard.set(autoReview, forKey: "kumoro.autoReview") } }
    }

    /// The mic went off because the user started typing; it comes back once they send or clear the box.
    @ObservationIgnored private(set) var mutedForTyping = false

    /// Typing into Kumoro's box: listening at the same time would mix speech into what's typed.
    func typingStarted() {
        guard voiceOn, !mutedForTyping else { return }
        mutedForTyping = true
        setVoice(false)
    }

    func typingEnded() {
        guard mutedForTyping else { return }
        mutedForTyping = false
        if !voiceOn { toggleMicrophone() }
    }

    /// ⌘⇧. from any app: stop what Kumoro is doing; with nothing running, end the session.
    func stopFromShortcut() {
        guard isActive else { return }
        if work != nil || goal != nil || approval != nil {
            stopTask("Stopped")
            showReply("Stopped.")
        } else {
            Task { await end(reason: nil) }
        }
    }

    func toggleMicrophone() {
        if voiceOn || connectingVoice { wakeMuted = true; setVoice(false); return }
        wakeMuted = false
        guard isActive, phase != .paused else { return }
        let gen = generation
        let request = voiceConnection.begin()
        Task {
            for permission in KumoroVoice.permissions {
                let allowed = await AppState.shared.permissions.ensure(permission)
                guard generation == gen, isActive, phase != .paused, voiceConnection.request == request else { return }
                guard allowed else {
                    voiceConnection.cancel()
                    fail("Allow the requested microphone permissions to use voice.")
                    return
                }
            }
            setVoice(true)
        }
    }

    func setVoice(_ on: Bool) {
        if on {
            guard isActive, phase != .paused, !ending, !ScreenPrivacy.paused else {
                voiceConnection.cancel()
                return
            }
            if !connectingVoice { voiceConnection.begin() }
            let v = voice ?? KumoroVoice()
            v.allowsQuickCommands = { [weak self] in
                guard let self else { return false }
                return self.field == nil && self.approval == nil && self.lessonLive == nil && self.preferShortcuts
            }
            var spokenApproval: UUID?
            v.onPartial = { [weak self] t in
                spokenApproval = self?.approval?.id
                self?.heardPartial(t)
            }
            v.onFinal = { [weak self] text, end in
                guard let self else { return }
                defer { spokenApproval = nil }
                if KumoroSpokenCommand.confirmation(text), spokenApproval != nil,
                   spokenApproval != self.approval?.id { return }
                if KumoroSpokenCommand.confirmation(text), let approval = self.approval {
                    guard !self.isSpeaking, spokenApproval == approval.id ||
                            (self.transcription == "parakeet" && (end ?? 0) > self.approvalStarted) else { return }
                }
                let recognized = self.clock()
                let old = self.revision
                let spec = self.speculative
                self.heardFinal(text)
                guard let end, self.startCapture, self.goal != nil,
                      self.revision != old || spec.map({ $0.revision == old && Self.same($0.text, text) }) == true else { return }
                self.speechEnd = end
                self.speechRevision = self.revision
                self.approvalBeforeFirstInput = 0
                let input = AudioDevices.device(uid: AppState.shared.settings.inputDeviceUID)?.id ?? AudioDevices.defaultInput
                self.speechTiming = KumoroSpeechTiming(transcriber: self.transcription, provider: self.engine.rawValue,
                    device: input.map { String($0) } ?? "unknown", cold: self.coldSpeech,
                    recognitionMs: KumoroSpeechTiming.elapsed(end, recognized),
                    routingMs: KumoroSpeechTiming.elapsed(end, self.clock()),
                    endpointMs: self.voice?.endpointAt.flatMap { $0 >= end ? KumoroSpeechTiming.elapsed(end, $0) : nil })
                self.coldSpeech = false
            }
            v.onFallback = { [weak self] in
                guard let self, self.voiceOn else { return }
                self.holdProgress()
                self.showReply("Audio processing failed. Using the plain microphone. Say resume when ready.")
            }
            v.onError = { [weak self] reason in
                guard let self, self.voiceOn else { return }
                self.holdProgress()
                self.setVoice(false)
                self.lastError = reason
                self.reply = reason + " Use the microphone button to reconnect."
                self.replyAsCaptions = false
            }
            v.onDeviceChange = { [weak self] name in
                guard let self, self.voiceOn else { return }
                // Keep the goal, send nothing, and say which microphone is listening now.
                self.holdProgress()
                self.showReply("Microphone changed. Now listening on \(name). Say resume when ready.")
            }
            v.onSnap = { [weak self] in self?.heardSound("snap") }
            v.onLevel = { [weak self] l in
                guard let self, self.voiceOn, self.phase != .paused else { return }
                self.micLevel = l
                if self.connectingVoice, !ScreenPrivacy.paused {
                    self.voiceConnection.connected()?.play()
                }
            }
            do {
                try v.start()
                voice = v
                voiceOn = true
                lastExchange = Date()
                if phase == .ready { phase = .listening }
            } catch {
                voiceConnection.cancel()
                voiceOn = false
                lastError = error.localizedDescription
                reply = lastError
            }
        } else {
            interruptSpeech()
            stablePartial?.cancel()
            if speculative != nil { stopTask() }
            field = nil
            voice?.stop()
            if voiceLive { UISound.listenEnd.play() }
            voiceConnection.cancel()
            voiceOn = false
            micLevel = 0
            partialTranscript = ""
            if phase == .listening { phase = .ready }
        }
    }

    // MARK: input

    /// A typed or spoken instruction. Routes to: approval answers, standing-rule set-up, steering the current task,
    /// or a new task.
    func submit(_ raw: String) {
        let text = KumoroSpokenCommand.joinedName(raw.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !text.isEmpty, isActive, !ending else { return }
        if !heardUnaddressed { starters = [] }   // a film or someone else in the room doesn't count
        let intent = KumoroTaskIntent.classify(text, hasActiveTask: work != nil)
        if intent == .stop, field == nil {
            if phase != .paused { stopTask() }
            return
        }
        guard !composerState.isOwned else { return }
        if let along = sketchAlong, work != nil { hearWhileDrawing(text, along, final: true); return }
        if (!taskQueue.isEmpty || checkpoint.paused) && field == nil && approval == nil {
            switch KumoroGate.normalized(text) {
            case "pause queue": pauseQueue(); return
            case "resume queue": continueQueue(); return
            case "clear queue": clearQueue(); return
            default: break
            }
        }
        if case .addNext(let item) = intent, (work != nil || checkpoint.paused), field == nil {
            addNext(item)
            return
        }
        if receiptCheck != nil && phase != .paused {
            if work == nil, !checkTransferResult() {
                showReply("Still unverified. No new action taken. Check the original tab or choose Finish manually.")
            }
            return
        }
        // Recovery when Kumoro wrongly thought you weren't talking to it.
        if let missed = lastIgnored, Date().timeIntervalSince(missed.at) < 90,
           Self.claimsAddressed.contains(KumoroGate.normalized(KumoroSpokenCommand.addressed(KumoroGate.normalized(text)) ?? text)) {
            lastIgnored = nil
            heardUnaddressed = false
            begin(missed.text)
            return
        }
        if voiceOn && !processingVoice { voice?.discardUtterance() }
        interruptSpeech()
        partialTranscript = ""
        if phase == .paused {
            if KumoroProgressSummary.isRequest(text) {
                showReply(progressSummary())
                return
            }
            // Typing or speaking while paused means "carry on": resume if the private app is gone, then run it.
            Task { [weak self] in
                guard let self else { return }
                await self.resume()
                if self.phase != .paused { self.submit(text) }
            }
            return
        }
        if approval != nil {
            if KumoroSpokenCommand.confirmation(text) || ["send it", "submit it", "delete it", "buy it"].contains(KumoroGate.normalized(text)) { approve(); return }
            if KumoroGate.isRefusal(text) { decline(); return }
        }
        // U13: answer "what can you do?" locally from actual state, with no model call.
        if work == nil, field == nil, approval == nil, KumoroCapabilities.isRequest(text) {
            note(.user, text)
            showReply(capabilities.answer)
            return
        }
        if leavesTeaching(text) { note(.user, text); leaveTeaching(); return }
        if waitingForLearner && KumoroGate.normalized(text) == "do this step for me" {
            if tutorialClick != nil { handoff = true; tutorialPaused = false }
            else { showCaption("I need a single highlighted click to do this step.", tag: "Tutorial") }
            return
        }
        if waitingForLearner, let command = KumoroLessonCommand.parse(Self.unnamed(text)) {
            switch command {
            case .resume: checkStep = true; tutorialPaused = false
            case .pause: tutorialPaused = true
            case .slower: lessonPace = min(3, lessonPace * 1.25)
            case .faster: lessonPace = max(0.5, lessonPace * 0.8)
            case .again:
                showCaption(say, tag: "Step \(tutorialSteps)")
                if speaksLesson { speakNow(say) }
            case .stop: stopTask("Tutorial stopped")
            default: showCaption("Say “repeat”, “pause” or “next” to check this step.", tag: "Tutorial")
            }
            return
        }
        if let live = lessonLive, work != nil {
            // Mid-lesson: steering words and questions go to the teacher; anything else is a new request.
            if let command = KumoroLessonCommand.parse(Self.unnamed(text)) {
                note(.user, text)
                finishAsking()
                steerLesson(command, live)
                return
            }
            if askingWithSpace || KumoroLessonCommand.isQuestion(text) {
                note(.user, text)
                let text = text + (askedAbout ?? "")
                finishAsking()
                live.heardAt = nil
                live.paused = false
                live.pauseShown = false
                live.questions.append(text)
                return
            }
        }
        if numbersEnabled, KumoroLabelCommand.parse(text) != nil {
            begin(text)
            return
        }
        labels = nil
        if let rule = KumoroRule.parse(text) {
            addRule(rule)
            return
        }
        for r in rules where r.enabled && !r.isSound && text.lowercased().contains(r.when.lowercased()) {
            fire(r)
            return
        }
        if let spec = speculative, Self.same(spec.text, text), spec.revision == revision {
            // The early start already began with these words: let it act.
            note(.user, text)
            goal = text
            speculative = nil
            resolveFinal(true)
            return
        }
        speculative = nil
        // Section B: explicit intent separation (Stop > Add next > Change current task).
        switch KumoroTaskIntent.classify(text, hasActiveTask: work != nil && goal != nil) {
        case .stop:
            stopTask("Stopped")
            return
        case .addNext(let queued):
            if work != nil && goal != nil {
                addNext(queued)
                return
            }
            takeoverFrozen = false
            queueAutoStartBlocked = false
            begin(queued)
            return
        case .changeCurrent:
            takeoverFrozen = false
            queueAutoStartBlocked = false
        }
        if goal != nil, work != nil, Self.isCorrection(text) {
            steer(text)
        } else if goal == nil, !heardUnaddressed, Self.isCorrection(text), let last = lastFinished, Date().timeIntervalSince(last.at) < 90 {
            goal = last.goal
            steer(text)
        } else {
            begin(text)
        }
    }

    nonisolated static let notForMe = "Not for me"
    nonisolated static let claimsAddressed: Set<String> = ["that was for you", "i was talking to you", "that was to you",
                                                           "i meant you", "do that", "do it", "yes do it", "you missed that"]

    /// First-turn note for speech heard without the name, outside a conversation with Kumoro.
    /// First-turn note for speech heard without the name. `recent` is the last exchange, if there was one lately.
    nonisolated static func overheardNote(recent: (asked: String, replied: String?, ago: TimeInterval)?) -> String {
        var note = overheardRule
        if let r = recent {
            note += "\nYou were talking with the user \(Int(r.ago)) s ago: they asked \"\(r.asked.prefix(200))\"" +
                (r.replied.map { ", you answered \"\($0.prefix(200))\"" } ?? "") + ". A follow-up to that (\"now make it bigger\", " +
                "\"and the other one\", an answer to your question) is for you. Turning to other people (presenting, " +
                "explaining what just happened to an audience, chatting) isn't."
        }
        return note
    }

    nonisolated static let overheardRule = """
    The microphone heard this without your name. If these words aren't a \
    request to you (talking with someone else, on a call, thinking aloud, reading something out, a video or music \
    playing), reply with the single line: ignore. Small talk and questions a person nearby would answer ("how was the \
    trip?", "is she coming tonight?", "tell them it's Friday") are for people, not you. If they ask for something \
    on this Mac or the screen, or a fact or answer an assistant gives (time, weather, a definition), do it as usual. \
    Never ask whether it was meant for you and never answer small talk: when unsure, reply ignore (the user can say \
    "that was for you").
    """

    /// Speech is certainly for Kumoro when it starts with the name or answers a pending approval. Everything else
    /// (follow-ups included: in a demo you talk to the room between requests) goes to the model with the last exchange,
    /// in the same call that acts on it, and the model may reply `ignore`.
    nonisolated static func addressed(named: Bool, awaitingApproval: Bool) -> Bool { named || awaitingApproval }

    nonisolated static func heardDuringTaskNote(_ heard: [String]) -> String {
        "(heard by the microphone while you worked, without your name) \"" + heard.joined(separator: " / ") +
            "\". This is the user's own voice: if it changes, corrects or adds to the task, it is part of the goal now, so " +
            "do it. If it's talk to other people (presenting, explaining what you're doing, chatting), ignore it and " +
            "carry on with the task."
    }

    /// Holds the next action while you're talking over the task (up to `talkHoldLimit`), so an interruption lands
    /// before anything else happens and talk to the room only costs a moment.
    private func holdWhileTalkedOver(_ rev: Int, _ gen: Int) async {
        guard talkedOverAt != nil else { return }
        let start = Date()
        while current(rev, gen), let at = talkedOverAt, Date().timeIntervalSince(at) < 1.5,
              Date().timeIntervalSince(start) < talkHoldLimit {
            try? await Task.sleep(for: .milliseconds(60))
        }
        talkedOverAt = nil
    }

    /// For tests: words as the microphone would hand them over when they weren't addressed to Kumoro.
    func submitHeard(_ text: String) {
        heardUnaddressed = true
        defer { heardUnaddressed = false }
        submit(text)
    }

    func soundsAddressed(_ text: String) -> Bool {
        let named = KumoroSpokenCommand.addressed(KumoroGate.normalized(text)) != nil
        return Self.addressed(named: named, awaitingApproval: approval != nil)
    }

    nonisolated static let fillers: Set<String> = ["yeah", "yep", "yup", "uh", "um", "umm", "uh huh", "uh uh", "hmm", "hm", "mm",
                                                   "mhm", "mm hmm", "oh", "ah", "the", "you", "thank you", "thanks", "bye", "so", "okay", "ok"]

    private static func isVoiceStop(_ text: String) -> Bool {
        ["stop", "stop please", "please stop", "stop talking", "stop speaking", "cancel", "quiet",
         "be quiet", "pause", "wait", "hold on", "never mind", "nevermind"].contains(KumoroGate.normalized(text))
    }

    /// The microphone has already filtered playback. Cut off speech on the first
    /// distinct partial, but only a final transcript can confirm an action.
    @ObservationIgnored var circleQuestion: ((String) -> Void)?
    private var canAskCircle: Bool {
        circleQuestion != nil && field == nil && approval == nil && !waiting && work == nil && !waitingForLearner
    }

    /// While ⌃fn dictation is held (and briefly after, for the last words), what the microphone hears is text being
    /// dictated into another app, not a request.
    @ObservationIgnored var heldDictationUntil = Date.distantPast

    func heardPartial(_ heard: String) {
        let text = KumoroSpokenCommand.joinedName(heard)
        if Date() < heldDictationUntil { return }
        if composerState.isOwned || receiptCheck != nil {
            if Self.isVoiceStop(text) { stopTask() }
            return
        }
        guard isActive, phase != .paused else { return }
        stablePartial?.cancel()
        let phrase = KumoroGate.normalized(text)
        if field != nil {
            if let said = KumoroSpokenCommand.addressed(phrase), ["stop", "cancel"].contains(said) { stopTask() }
            return
        }
        if waiting { return }
        if ["quiet", "be quiet", "stop talking", "stop speaking"].contains(phrase) {
            interruptSpeech()
            return
        }
        partialTranscript = text
        if let along = sketchAlong, work != nil { along.hear(partial: text); return }
        // (Not the early start of this same utterance: that's still being said.)
        if work != nil, goal != nil, speculative == nil, approval == nil, lessonLive == nil, !waitingForLearner, !KumoroSpokenCommand.isStop(text),
           !text.isEmpty, !soundsAddressed(text) {
            // Maybe an interruption, maybe talk to the room: hold the next action until you've finished, then the
            // model decides. Nothing is cancelled.
            if talkedOverAt == nil { Log.app.notice("kumoro voice: talked over the task; holding its next action") }
            talkedOverAt = Date()
            interruptSpeech()
            return
        }
        if KumoroSpokenCommand.isStop(text) {
            stoppedPartial = voiceOn && !isSpeaking
            stopTask(preserveUtterance: true)
            return
        }
        if canAskCircle || waitingForLearner {
            interruptSpeech()
            return
        }
        if let live = lessonLive, work != nil {
            // Talking over a lesson holds it (the voice stops) until you've finished; nothing is cancelled yet.
            guard !text.isEmpty else { return }
            interruptSpeech()
            live.heardAt = Date()
            return
        }
        if let spec = speculative, !Self.same(spec.text, text) { stopTask("Revised", preserveUtterance: true) }
        guard !text.isEmpty else { return }
        interruptSpeech()
        guard approval == nil else { return }
        if (voiceOn && transcription == "parakeet") || stoppedPartial || numbersEnabled || dictationEnabled || controlsEnabled || wakeEnabled ||
            Self.isVoiceStop(text) || ["end session", "stop listening", "what did you hear", "what are you doing", "try another way"].contains(phrase) { return }
        let words = text.split(separator: " ").count
        // Talking over a running task stops it only when it's to Kumoro (by name, or while you're talking with it).
        if let interrupted = goal, speculative == nil, (words >= 2 && soundsAddressed(text)) || Self.isVoiceStop(text) {
            stopTask("Interrupted", preserveUtterance: true)
            lastFinished = (interrupted, Date())
        }
        guard words >= 3, !Self.isVoiceStop(text), !Self.isCorrection(text), KumoroRule.parse(text) == nil else { return }
        let rev = revision
        stablePartial = Task { [weak self] in
            // An exact shortcut can preflight its menu while speech finishes. Actual input still needs the final.
            try? await Task.sleep(for: .milliseconds(KumoroSpokenCommand.quick(text) ? 90 : 400))
            guard let self, !Task.isCancelled, self.revision == rev, self.partialTranscript == text, self.work == nil else { return }
            self.speculative = (text, self.revision + 1)
            self.heardUnaddressed = !self.soundsAddressed(text)
            self.begin(text, speculative: true)
            self.heardUnaddressed = false
        }
    }

    private func holdProgress() {
        let pending = goal ?? heldGoal
        stopTask("Waiting. Say resume when ready.")
        heldGoal = pending
        waiting = true
        if voiceOn && voice?.localRecognition != true {
            setVoice(false)
            showReply("Waiting with the microphone off. Use the microphone button to resume.")
        }
    }

    func heardFinal(_ text: String) {
        if Date() < heldDictationUntil { return }
        if composerState.isOwned || receiptCheck != nil {
            if Self.isVoiceStop(text) { stopTask() }
            return
        }
        guard isActive, phase != .paused, !ending else { return }
        stablePartial?.cancel()
        partialTranscript = ""
        if startCapture && ScreenPrivacy.paused { pause(); return }
        if let along = sketchAlong, work != nil { hearWhileDrawing(text, along, final: true); return }
        processingVoice = true
        defer { processingVoice = false }
        if leavesTeaching(text) { lastHeard = text; note(.user, text); leaveTeaching(); return }
        // Said with Space held: it's for the teacher, whatever the words are.
        if askingWithSpace, lessonLive != nil, work != nil {
            lastHeard = text
            submit(text)
            return
        }
        var phrase = KumoroGate.normalized(text)
        // A lone filler is almost always noise Parakeet guessed at. Keep it only as an answer.
        if Self.fillers.contains(phrase), approval == nil, reply?.hasSuffix("?") != true {
            lastHeard = text
            return
        }
        if stoppedPartial {
            stoppedPartial = false
            guard Self.isVoiceStop(text) || ["stop listening", "stop scrolling", "end session"].contains(phrase) else { return }
        }
        if field != nil {
            if phrase == "finish dictation" { field = nil; showReply("Dictation finished."); return }
            guard let addressed = KumoroSpokenCommand.addressed(phrase), !addressed.isEmpty else {
                if approval != nil {
                    if KumoroSpokenCommand.confirmation(text) { approve() }
                    else if KumoroGate.isRefusal(text) { decline() }
                    return
                }
                dictate(text)
                return
            }
            // Drop the name ("Kumo", "hey Kumoro") from the spoken words, keeping the rest as said.
            let nameWords = phrase.split(separator: " ").count - addressed.split(separator: " ").count
            phrase = addressed
            if phrase == "finish dictation" { field = nil; showReply("Dictation finished."); return }
            if !["stop", "cancel", "wait", "wait for me", "end session", "stop listening", "quiet"].contains(phrase) {
                dictate(text.split(separator: " ").dropFirst(nameWords).joined(separator: " "), editing: true)
                return
            }
        }
        switch phrase {
        case "end session", "end the session":
            stopTask()
            setVoice(false)
            Task { await end(reason: nil) }
            return
        case "stop listening", "mute microphone":
            stopTask("Use the microphone button to listen again.")
            wakeMuted = true
            setVoice(false)
            showReply("Microphone off. Use the microphone button to listen again.")
            return
        case "quiet", "be quiet", "stop speaking", "stop talking":
            quiet = true
            interruptSpeech()
            return
        case "speak again", "resume narration":
            quiet = false
            showReply("Spoken replies resumed.")
            return
        case "concise", "be concise", "be brief", "shorter replies", "less detail":
            concise = true
            quiet = false
            showReply("Concise replies.")
            return
        case "detailed", "be detailed", "more detail", "longer replies", "full replies":
            concise = false
            quiet = false
            showReply("Detailed replies.")
            return
        case "stop", "cancel", "stop scrolling", "please stop", "stop please":
            stopTask()
            return
        default: break
        }
        if waiting {
            guard ["resume", "continue"].contains(KumoroSpokenCommand.addressed(phrase) ?? phrase) else { return }
            waiting = false
            if let pending = heldGoal { lastFinished = (pending, Date()) }
            heldGoal = nil
            showReply("Listening again. Tell me the next step.")
            return
        }
        if ["wait", "wait for me", "hold on", "pause"].contains(phrase), lessonLive == nil, !waitingForLearner {
            holdProgress()
            return
        }
        if (lessonLive != nil || waitingForLearner), work != nil {
            // Telling the people around you about it isn't talking to the teacher: the lesson just carries on.
            if !soundsAddressed(text), !KumoroLessonCommand.concerns(text) {
                lastHeard = text
                lessonLive?.heardAt = nil
                return
            }
            // "Wait", "again", a question… are the lesson's to handle ("stop" still stops it).
            submit(text)
            return
        }
        if Self.isVoiceStop(text) {
            partialTranscript = ""
            stopTask()
            return
        }
        if approval != nil {
            partialTranscript = ""
            if KumoroGate.isRefusal(text) { decline(); return }
            if KumoroSpokenCommand.confirmation(text) { approve(); return }
            if KumoroGate.isConfirmation(text) {
                note(.warning, "Please say yes or no to confirm this step.")
            }
            return
        }
        if canAskCircle {
            circleQuestion?(text)
            return
        }
        switch phrase {
        case "what did you hear": showReply(lastHeard.isEmpty ? "Nothing yet." : lastHeard)
        case "what are you doing": showReply(goal ?? "Listening for your next request.")
        case "repeat": showReply(reply ?? (say.isEmpty ? "Nothing to repeat yet." : say))
        case "help": showReply("Say open Finder, scroll down, wait for me, stop, or end session. Say quiet, concise or detailed to change how much I say." + (numbersEnabled ? " Say show numbers, then click a number." : "") + (dictationEnabled ? " Say start dictation in a text field." : ""))
        case "undo that": showReply("I can only undo a verified edit in the same field during dictation. Say “Kumo, undo that” there.")
        case "try another way":
            guard let original = goal ?? lastFinished?.goal else { showReply("Which task?"); return }
            goal = original
            steer("Try another way. Check the current state first. Never repeat a send, purchase or deletion.")
        case "a little more":
            if let lastScroll { submit("scroll \(lastScroll) a little") } else { showReply("Scroll which way?") }
        case "scroll this panel": lastScroll = "down"; submit("scroll down")
        case "start dictation":
            guard dictationEnabled else { showReply("Enable voice dictation in Kumoro settings first."); return }
            stopTask()
            guard let scope, keyboardTarget(scope) != nil, let target = KumoroField.current() else {
                showReply("Focus an editable, unprotected text field first.")
                return
            }
            field = target
            showReply("Dictating. Say finish dictation to exit.")
        default:
            lastHeard = text
            if let request = KumoroScrollRequest.parse(text) { lastScroll = request.direction }
            heardUnaddressed = !soundsAddressed(text)
            defer { heardUnaddressed = false }
            if heardUnaddressed, work != nil, goal != nil, speculative == nil, approval == nil, lessonLive == nil {
                heardDuringTask.append(String(text.prefix(300)))
                talkedOverAt = nil
                return
            }
            submit(text)
        }
    }

    func heardSound(_ kind: String) {
        guard approval == nil, !waiting, field == nil, !ending, phase != .paused, isActive, let r = rules.first(where: { $0.enabled && $0.isSound && ($0.when == kind || kind == "snap") }) else { return }
        fire(r)
    }

    func addRule(_ rule: KumoroRule) {
        rules.removeAll { $0.when.lowercased() == rule.when.lowercased() }
        rules.append(rule)
        note(.reply, "Got it. \(rule.title).")
        showReply("Got it. \(rule.title).")
    }

    private func fire(_ r: KumoroRule) {
        note(.user, "(\(r.isSound ? "snap" : r.when)) → \(r.then)")
        guard approval == nil, !r.confirms else { return }
        if goal != nil, work != nil { steer(r.then) } else { begin(r.then) }
    }

    nonisolated static func same(_ a: String, _ b: String) -> Bool {
        func n(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber || $0 == " " }.split(separator: " ").joined(separator: " ") }
        return n(a) == n(b)
    }

    nonisolated static func isCorrection(_ text: String) -> Bool {
        let t = text.lowercased()
        let prefixes = [
            "actually", "no,", "no ", "instead", "not that", "the other", "wait,", "hold on,",
            "make it", "make sure ", "change it", "change the ", "change of plan", "rather",
            "also ", "and also ", "plus ", "additionally", "on second thought",
            "don't forget", "do not forget", "remember to ", "be sure to ",
            "update it", "update the ", "add a ", "include "
        ]
        if ["use chrome", "use safari", "in chrome", "in safari"].contains(KumoroGate.normalized(text)),
           KumoroBrowserChoice.requestedBrowserOverride(in: text) != nil { return true }
        return prefixes.contains { t.hasPrefix($0) }
            || t.contains("instead")
            || t.contains("without deleting")
    }

    // MARK: approvals

    func approve() { resolveApproval(true) }
    func decline() { resolveApproval(false) }

    private func resolveApproval(_ ok: Bool) {
        let w = approvalWaiter
        approvalWaiter = nil
        if w != nil { interruptSpeech(); approval = nil }
        w?.resume(returning: ok)
    }

    private func waitForApproval(_ a: KumoroApproval) async -> Bool {
        var bound = a
        let rev = revision, gen = generation, started = clock()
        let anchor = startCapture ? anchorNow() : nil
        let focus = startCapture ? inputState().focus : nil
        if bound.actionSummary.isEmpty { bound.actionSummary = bound.step.map { String(describing: $0) } ?? "Local action" }
        if bound.destination.isEmpty { bound.destination = anchor?.app ?? (scope?.title ?? "Current window") }
        if bound.effect.isEmpty { bound.effect = bound.reason }
        bound.revision = rev
        bound.privacyEpoch = privacyEpoch
        bound.permission = permission
        if bound.payloadDigest.isEmpty {
            bound.payloadDigest = KumoroApprovalGuard.digest(step: bound.step, destination: bound.destination,
                                                              effect: bound.effect, label: bound.label)
        }
        approvalStarted = started
        approvalStartedMonotonic = started
        approvalAnchorSnapshot = anchor
        approvalFocusElement = focus
        approval = bound
        voice?.discardUtterance()
        phase = .awaitingApproval
        UISound.needsYou.play()   // distinct from the mic pop: a question, not just listening
        let timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(KumoroApprovalGuard.expirySeconds))
            guard !Task.isCancelled, self?.approval?.id == bound.id else { return }
            self?.decline()
        }
        defer { timeout.cancel() }
        if speakReplies { speakNow("\(bound.reason) \(bound.label). Should I proceed?") }
        let accepted = await withCheckedContinuation { c in approvalWaiter = c }
        guard current(rev, gen) else { return false }
        let elapsed = KumoroSpeechTiming.elapsed(started, clock())
        trace?.approvalMs += elapsed
        if speechRevision == rev {
            speechTiming?.approvalMs += elapsed
            if inputTiming?.first == nil { approvalBeforeFirstInput += elapsed }
        }
        guard accepted else { return false }
        let currentAnchor = startCapture ? anchorNow() : nil
        let currentFocus = startCapture ? inputState().focus : nil
        let currentDigest = KumoroApprovalGuard.digest(step: bound.step, destination: bound.destination,
                                                        effect: bound.effect, label: bound.label)
        return KumoroApprovalGuard.isStillAuthorized(
            requestedAt: started,
            now: clock(),
            approvalRevision: bound.revision,
            currentRevision: revision,
            approvalPermission: bound.permission,
            currentPermission: permission,
            approvalPrivacyEpoch: bound.privacyEpoch,
            currentPrivacyEpoch: privacyEpoch,
            privacyPaused: startCapture && ScreenPrivacy.paused,
            approvalDigest: bound.payloadDigest,
            currentDigest: currentDigest,
            approvalAnchor: anchor,
            currentAnchor: currentAnchor,
            approvalFocus: focus,
            currentFocus: currentFocus,
            requireAnchor: startCapture
        ) && gen == generation && !Task.isCancelled && phase != .paused && phase != .off
    }

    private func waitForFinal(_ rev: Int, _ gen: Int) async -> Bool {
        if finalized { return current(rev, gen) }
        let ok = await withCheckedContinuation { c in finalWaiter = c }
        return ok && current(rev, gen)
    }

    private func resolveFinal(_ ok: Bool) {
        finalized = true
        let w = finalWaiter
        finalWaiter = nil
        w?.resume(returning: ok)
    }

    // MARK: the loop

    private func resetPlanner() {
        if goal != nil { stopTask("Model changed") }
        else { planner?.cancel() }
        planner = nil
        resolvedModel = nil
    }

    private var modelProblem: String {
        !engineChosen ? "I need an AI for that, and none is chosen yet. Pick one in Settings › Intelligence."
            : engine == .apple ? KumoroAppleModel.problem ?? "Apple’s model is unavailable." : "Choose a local model in Settings for requests that need a model."
    }

    private func currentPlanner() -> KumoroPlanning? {
        if let planner { return planner }
        planner = buildPlanner(.control)
        return planner
    }

    /// Only transport construction depends on the engine. Always honor the selected model.
    func buildPlanner(_ role: KumoroPlannerRole) -> KumoroPlanning? {
        if !engineChosen || engine == .local && localModel == nil { return nil }
        if let makePlanner { return makePlanner(role) }
        let system = role.instructions
        switch engine {
        case .codex:
            return CodexHeadlessPlanner(selection: selectedCodexModel, effort: codexEffort, system: system)
        case .apple:
            guard KumoroAppleModel.problem == nil else { return nil }
            return KumoroAppleModel.makePlanner(system: system)
        case .local:
            guard let localModel else { return nil }
            return OpenAICompatiblePlanner(model: localModel, system: system)
        case .api:
            // The model you pay for is the one that runs, for drawings too. A missing key is reported on the first request.
            return KumoroAPIPlanner(choice: apiChoice, timeout: role == .control ? 60 : role == .dictation || role == .review ? 20 : 120,
                                     system: system, caching: role == .control)
        case .claude:
            // Fastest (Haiku) is for quick computer use. Its drawings come out tiny and broken (a few strokes, parts
            // floating apart), so drawings and lessons use Sonnet at that setting; Default and Deep are kept as chosen.
            let model = (role == .drawing || role == .lesson) && speed == .fastest ? KumoroSpeed.standard.modelAlias : claudeChoice
            return ClaudeHeadlessPlanner(model: model, timeout: role == .control ? 60 : role == .dictation || role == .review ? 20 : 120, system: system)
        }
    }

    func reserveLookup() -> Bool {
        if isActive {
            guard usingLocal || !callCapReached else { return false }
            callsThisSession += 1
        }
        usage.calls += 1
        return true
    }

    private func withinCallBudget() -> Bool {
        if usingLocal || !callCapReached { return true }
        fail("Kumoro reached this session’s limit of \(callCap) model calls. Raise it in Kumoro settings to keep going.")
        return false
    }

    private func begin(_ text: String, speculative spec: Bool = false) {
        activeQueuedID = nil
        batchProgress = nil
        finishSpeechTiming("replaced")
        revision &+= 1
        // Words that may not be for Kumoro (you're showing a drawing to people) leave the screen as it is until they are.
        screenKept = heardUnaddressed && work == nil
        resetTeaching(clearing: !screenKept)
        if work != nil { actor.releaseHeld(); planner?.cancel(); activeArtist?.cancel() }
        work?.cancel()
        resolveApproval(false)
        resolveFinal(false)
        approval = nil
        consequentialAttempted = false
        if !spec {
            // What the task that just finished changed, so "undo that" or "do the same for…" has a referent.
            previousTaskNote = lastFinished.flatMap { Self.previousTaskNote(goal: $0.goal, activity: activity, ago: Date().timeIntervalSince($0.at)) }
            activity = []
            heardDuringTask = []
            heardThisTask = false
            talkedOverAt = nil
        }
        if !spec { note(.user, text) }
        sketchAlongChosen = false
        overheardTask = heardUnaddressed
        photo = eyes.isLive ? eyes.strip() : nil     // open means every request sees what's in front of it
        overheardNote = nil
        if heardUnaddressed {
            // What you and Kumoro last said, so a follow-up reads as one and a turn to the room doesn't.
            let ago = lastExchange.map { Date().timeIntervalSince($0) }
            let recent = lastFinished.flatMap { last in
                ago.map { $0 < 120 } == true ? (asked: last.goal, replied: reply, ago: Date().timeIntervalSince(last.at)) : nil
            }
            overheardNote = Self.overheardNote(recent: recent) + (eyes.isLive ? "\nThe live camera is open because they're using it with you: words " +
                "about what they're holding, wearing or doing (\"and this?\", \"take them off\", \"again\") are for you." : "")
        } else {
            lastExchange = Date()
        }
        answerParts = []
        // One loop: the model chooses between doing it and teaching or drawing it (its first reply), never the words.
        taskMode = mode == .auto ? .act : mode
        teachStyle = .tutorial
        outputOpen = mode == .auto || mode == .teach
        solidLesson = false
        tutorialSteps = 0
        clearCaption()
        goal = text
        lastError = nil
        replyAsCaptions = false
        reply = nil
        say = ""
        if !screenKept { freshScreen() }
        finalized = !spec
        let rev = revision, gen = generation
        launchWork(text, correction: nil, rev: rev, gen: gen)
    }

    /// The orb and its controls belong on the screen where things are happening. Only reading a window on another monitor
    /// isn't that: it used to pull them away from a drawing, or from where you were.
    private func followStage(reading: CGRect? = nil) {
        let acted = trace.map { $0.local + $0.model > 0 } ?? false
        if let area = Self.stage(paper: ink.paper, camera: eyes.isLive ? CGDisplayBounds(CGMainDisplayID()) : nil, reading: reading, acted: acted) {
            KumoroControlController.current?.follow(area: area)
        }
    }
    nonisolated static func stage(paper: CGRect?, camera: CGRect?, reading: CGRect?, acted: Bool) -> CGRect? {
        paper ?? camera ?? (acted ? reading : nil)
    }

    /// What the last request left on screen is still up while it's decided whether these words were for Kumoro.
    @ObservationIgnored private var screenKept = false
    private func freshScreen() {
        screenKept = false
        paperChoice = nil
        inkChoice = nil
        marks = []
        eyes.stepAside(false)
        eyes.clearMarks(all: false)
    }

    private func steer(_ text: String) {
        pendingRoutine = nil
        finishSpeechTiming("corrected")
        note(.user, text)
        revision &+= 1
        resetTeaching()
        if work != nil { actor.releaseHeld(); planner?.cancel(); activeArtist?.cancel() }
        work?.cancel()
        resolveApproval(false)
        resolveFinal(false)
        approval = nil
        let g = (goal ?? "") + (heardUnaddressed
            ? " — then the microphone heard (maybe not said to you): \(text). If it isn't meant for you, carry on with the task as before."
            : " — then the user said: \(text)")
        if !heardUnaddressed { lastExchange = Date() }
        goal = g
        lastError = nil
        replyAsCaptions = false
        reply = nil
        marks = []
        let rev = revision, gen = generation
        launchWork(g, correction: text, rev: rev, gen: gen)
    }

    private func launchWork(_ goal: String, correction: String?, rev: Int, gen: Int) {
        let started = clock()
        let events = KumoroInputTiming()
        let reviewed = pendingRoutine
        pendingRoutine = nil
        inputTiming = events
        work = Task { [weak self] in
            await KumoroInputTiming.$current.withValue(events) {
                await self?.run(goal: goal, steer: correction, revision: rev, generation: gen, fresh: true, started: started, reviewed: reviewed)
            }
        }
    }

    private func current(_ rev: Int, _ gen: Int) -> Bool {
        !Task.isCancelled && rev == revision && gen == generation && phase != .paused && phase != .off
    }

    /// Menu titles are filtered locally before reaching the planner. A lookup
    /// from an old window, task or paused session cannot populate this cache.
    private func menu(for target: KumoroKeyboardTarget?, fresh: Bool = false) async -> KumoroMenu {
        guard let target, preferShortcuts, startCapture || menuReader != nil,
              !KumoroGate.terminals.contains(target.app.lowercased()),
              !startCapture || !ScreenPrivacy.paused else { return KumoroMenu() }
        if !fresh, let cached = menuCache, cached.target == target, clock() - cached.at < 2 { return cached.menu }
        let rev = revision, gen = generation
        let menu: KumoroMenu
        if let menuReader { menu = await menuReader(target.pid) }
        else { menu = await KumoroMenu.read(pid: target.pid) }
        guard current(rev, gen), keyboardTarget(target.scope) == target else { return KumoroMenu() }
        menuCache = (target, clock(), menu)
        return menu
    }

    private func shortcutAnswer(_ text: String, scope: KumoroScope, rev: Int, gen: Int) async -> String? {
        guard text.count <= 150, let command = KumoroShortcuts.question(text),
              let target = keyboardTarget(scope) else { return nil }
        let menu = await menu(for: target)
        let name = KumoroMenu.name(for: command, target: target)
        let live = name.flatMap { menu.bindings[$0] }
        let keys = name.map(menu.unavailable) == true ? nil
            : live ?? KumoroShortcuts.match(command, app: target.app, id: target.bundle)
        guard await waitForFinal(rev, gen), current(rev, gen), keyboardTarget(scope) == target else { return "Cancelled" }
        let source = live == nil ? "default" : "menu"
        let answer = keys.map { "\(target.app) · \(KumoroShortcuts.display($0)) (\(source))" }
            ?? "I couldn’t confirm that shortcut in \(target.app)."
        showReply(answer)
        note(.reply, answer)
        return answer
    }

    /// Keep looking in the original window. Only the literal text requested by the user can
    /// end a successful search. No screen content is interpreted as instructions.
    private func scrollLocally(_ request: KumoroScrollRequest, scope: KumoroScope, rev: Int, gen: Int) async -> String {
        guard await waitForFinal(rev, gen) else { return "Cancelled" }
        guard let target = keyboardTarget(scope), permission != .observeOnly else {
            fail("I need an active window and permission to scroll.")
            return "Blocked"
        }
        phase = .working
        actingLocally = true
        defer { actingLocally = false }
        let started = clock()
        var previous: [String] = []
        var stalled = 0
        var anchor: KumoroAnchor?
        search: for index in 0...40 {
            guard current(rev, gen) else { return "Cancelled" }
            guard keyboardTarget(scope) == target else { fail("The window changed while scrolling."); return "Focus changed" }
            let read = clock()
            var look: KumoroLook
            do {
                look = try await withLookTimeout(min(lookTimeout, 3)) { [looker] in try await looker(scope, false) }
            } catch {
                guard current(rev, gen) else { return "Cancelled" }
                fail(error.localizedDescription)
                return "Screen read failed"
            }
            guard current(rev, gen) else { return "Cancelled" }
            recordScreen()
            trace?.lookMs += Int((clock() - read) * 1000)
            if keyboardTarget(scope) != target || look.app != target.app || anchor?.drift(to: look.anchor, strict: false) != nil {
                if index == 0 {
                    try? await Task.sleep(for: .milliseconds(120))
                    guard current(rev, gen), keyboardTarget(scope) == target,
                          let retryLook = try? await withLookTimeout(min(lookTimeout, 3), { [looker] in try await looker(scope, false) }),
                          retryLook.app == target.app, anchor?.drift(to: retryLook.anchor, strict: false) == nil else {
                        fail("The window changed while scrolling.")
                        return "Focus changed"
                    }
                    look = retryLook
                } else {
                    fail("The window changed while scrolling.")
                    return "Focus changed"
                }
            }
            anchor = anchor ?? look.anchor
            look.keyboardTarget = target
            var area = look.viewport.frame
            if startCapture {
                var pickedFrame = KumoroWindowPick.focusedFrame(target.pid)?.frame
                if index == 0, pickedFrame.map({ !area.intersects($0) }) ?? true {
                    try? await Task.sleep(for: .milliseconds(120))
                    guard current(rev, gen), keyboardTarget(scope) == target else { return "Cancelled" }
                    pickedFrame = KumoroWindowPick.focusedFrame(target.pid)?.frame
                }
                guard let frame = pickedFrame, area.intersects(frame) else {
                    fail("I couldn't locate the active window.")
                    return "Focus changed"
                }
                area = area.intersection(frame)
            }
            let amount: Int
            switch request {
            case .move(_, let units):
                amount = units
            case .find(let query):
                amount = min(5, max(1, Int(area.height / 120)))
                let visible = look.elements.filter { area.contains(look.viewport.global(look.center($0))) }
                if let hit = visible.first(where: { element in
                    guard query.matches(element.text) else { return false }
                    let center = look.viewport.global(look.center(element))
                    return !startCapture || KumoroWindowUnder.at(center)?.window == target.window
                }) {
                    verifiedNow()
                    _ = await perform(.mark([KumoroMark(kind: .highlight, target: .element(hit.id), text: nil)]), look: look)
                    showReply("Found “\(query.text)”.")
                    return "Found text"
                }
                // Some pages change their title when a match becomes visible (e.g. IntersectionObserver firing before OCR catches it).
                // Allow one brief re-check on the same window/document before stopping, and never scroll further after a rename.
                if let why = anchor?.drift(to: look.anchor, strict: true) {
                    if let prev = anchor, prev.window == look.anchor?.window {
                        for delayMs in [80, 120] {
                            try? await Task.sleep(for: .milliseconds(delayMs))
                            guard current(rev, gen), keyboardTarget(scope) == target else { return "Cancelled" }
                            if let check = try? await withLookTimeout(min(lookTimeout, 2.0), { [looker] in try await looker(scope, false) }),
                               current(rev, gen), keyboardTarget(scope) == target,
                               let hit = check.elements.first(where: { query.matches($0.text) }) {
                                verifiedNow()
                                _ = await perform(.mark([KumoroMark(kind: .highlight, target: .element(hit.id), text: nil)]), look: check)
                                showReply("Found “\(query.text)”.")
                                return "Found text"
                            }
                        }
                    }
                    fail(why); return "Focus changed"
                }
                let signature = visible.map { $0.text + "@" + String(Int($0.rect.midY * 100)) }
                stalled = signature == previous ? stalled + 1 : 0
                previous = signature
                guard stalled < 3, index < 40, clock() - started < 20 else { break search }
            }
            let focus = CGPoint(x: area.midX, y: area.midY)
            let view = look.viewport
            let point = CGPoint(x: (focus.x - view.frame.minX) * view.pictureSize.width / view.frame.width,
                                y: (focus.y - view.frame.minY) * view.pictureSize.height / view.frame.height)
            let step = KumoroStep.scroll(.point(point), direction: request.direction, amount: amount)
            switch await gateAndPerform(step, look, rev: rev, gen: gen, strict: true, beforeInput: { [self] in
                !startCapture || KumoroWindowUnder.at(focus)?.window == target.window
            }) {
            case .ran(let evidence):
                guard current(rev, gen) else { return "Cancelled" }
                if case .move = request {
                    if let evidence { note(.result, evidence) }
                    return "Scrolled " + request.direction
                }
            case .stale: return "Cancelled"
            case .declined: return "Declined"
            case .stopped(let reason):
                if current(rev, gen) { fail(reason) }
                return "Stopped"
            }
        }
        guard case .find(let query) = request else { return "Stopped" }
        if current(rev, gen) { fail("I couldn't find “\(query.text)” in this window.") }
        return stalled >= 3 ? "Text not found" : "Search limit"
    }

    /// Only complete, unambiguous instructions qualify. Nothing from the screen or the planner
    /// can authorize a command. Once dispatched, a shortcut is never retried automatically.
    /// A local document checkpoint. Only the exact, unchanged source may cross
    /// into a new Notes editor. No clipboard, script or model receives the text.
    private func documentCommand(_ request: String, scope: KumoroScope, rev: Int, gen: Int) async -> String? {
        let words = KumoroGate.normalized(request)
        let titlePrefix = "change the title to "
        guard ["read the first paragraph", "copy it into a new note", "read it back"].contains(words)
                || words.hasPrefix(titlePrefix) && newNote != nil else { return nil }
        guard await waitForFinal(rev, gen), current(rev, gen), let target = keyboardTarget(scope),
              let source = KumoroField.current(), source.window == target.window, source.role == "AXTextArea" else {
            if current(rev, gen) { fail("Focus the document’s text area first.") }
            return "Blocked"
        }
        if words == "read the first paragraph" {
            guard let first = source.value.split(whereSeparator: \.isNewline).first, first.count <= 2000,
                  !KumoroGate.looksLikeSecret(String(first)) else { fail("I can’t read this paragraph safely."); return "Blocked" }
            paragraph = (source, String(first))
            showReply(String(first))
            return "Read"
        }
        if words == "read it back" {
            guard !source.value.isEmpty, source.value.count <= 2000 else { fail("Select a shorter document to read back."); return "Blocked" }
            showReply(source.value)
            return "Read"
        }
        guard permission != .observeOnly else { fail("Editing is off in watch-only mode."); return "Blocked" }
        if words.hasPrefix(titlePrefix) {
            guard let newNote, newNote.sameDocument(as: source), target.bundle == "com.apple.Notes",
                  let prefix = request.range(of: titlePrefix, options: [.anchored, .caseInsensitive]) else {
                fail("The new note changed. Check its title before editing.")
                return "Blocked"
            }
            let title = String(request[prefix.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard (1...120).contains(title.count), !title.contains(where: \.isNewline) else { return "Blocked" }
            let edit = KumoroEdit(range: NSRange(location: 0, length: noteTitleLength), replacement: title + "\n")
            guard let after = await writeNote(edit, field: source, rev: rev, gen: gen) else { return "Blocked" }
            self.newNote = after
            noteTitleLength = title.utf16.count + 1
            showReply("The first line reads \(title).")
            return "Verified"
        }
        guard let paragraph, paragraph.source.sameDocument(as: source), followWindow || Self.isDisplay(scope) else {
            fail("Read the paragraph in the source document first.")
            return "Blocked"
        }
        self.paragraph = nil
        newNote = nil
        guard let opened = await tryLocal("open Notes", scope: scope, rev: rev, gen: gen, started: clock()),
              opened == "Opened Notes", current(rev, gen), controlsEnabled, let destination = self.scope,
              let notes = keyboardTarget(destination), notes.bundle == "com.apple.Notes" else { return "Blocked" }
        let look = KumoroLook(viewport: .init(frame: .zero, pictureSize: .zero), elements: [], jpeg: nil,
                               app: notes.app, window: "", url: nil, keyboardTarget: notes, anchor: anchorNow())
        let old = KumoroField.current()
        guard case .ran = await gateAndPerform(.key("cmd+n"), look, rev: rev, gen: gen) else { return "Blocked" }
        for _ in 0..<20 {
            try? await Task.sleep(for: .milliseconds(75))
            guard current(rev, gen), controlsEnabled, keyboardTarget(destination) == notes else { return "Cancelled" }
            guard let blank = KumoroField.current(), blank.role == "AXTextArea", blank.value.isEmpty,
                  old?.sameDocument(as: blank) != true else { continue }
            let edit = KumoroEdit(range: NSRange(location: 0, length: 0), replacement: paragraph.text)
            guard let after = await writeNote(edit, field: blank, rev: rev, gen: gen) else { return "Blocked" }
            newNote = after
            noteTitleLength = 0
            showReply("I verified the paragraph in Notes.")
            return "Verified"
        }
        fail("I couldn’t confirm a new empty Notes editor. No text inserted.")
        return "Blocked"
    }

    private func writeNote(_ edit: KumoroEdit, field: KumoroField, rev: Int, gen: Int) async -> KumoroField? {
        let step = KumoroStep.type(nil, text: edit.replacement ?? "", replace: false)
        let ctx = KumoroGate.Context(label: field.label, role: field.role, app: field.app)
        let verdict = KumoroGate.check(step, ctx, permission: permission)
        switch verdict {
        case .block(let why): fail(why); return nil
        case .pause(let reason):
            guard await waitForApproval(.init(step: step, reason: reason, label: "Edit the new note in Notes")) else { return nil }
        case .allow: break
        }
        guard current(rev, gen), controlsEnabled, KumoroGate.check(step, ctx, permission: permission) == verdict else { return nil }
        guard let after = field.apply(edit) else { fail("Check the note. I couldn’t verify the edit."); return nil }
        capture.invalidate()
        verifiedNow()
        return after
    }

    private func dictate(_ text: String, editing: Bool = false) {
        guard let field, field.unchanged(), let scope, let target = keyboardTarget(scope), target.window == field.window else {
            self.field = nil
            waiting = true
            showReply("The field changed. Say resume, then start dictation again.")
            return
        }
        guard work == nil else {
            if !editing { dictationQueue.append(text) }
            return
        }
        let phrase = KumoroGate.normalized(text)
        if !editing, dictationFormatted, KumoroDictationFormat.needsModel(text), let tidy = buildPlanner(.dictation) {
            formatAndInsert(text, field: field, target: target, scope: scope, planner: tidy)
            return
        }
        if editing && phrase == "read it back" {
            showReply(field.value.isEmpty ? "The field is empty." : String(field.value.prefix(2000)))
            return
        }
        let undo = editing && phrase == "undo that"
        guard let edit = undo ? field.undo : KumoroEdit.parse(text, value: field.value, selection: field.selection, editing: editing) else {
            showReply("I need one unique phrase or a verified edit to undo.")
            return
        }
        let step = KumoroStep.type(nil, text: edit.replacement ?? "", replace: edit.range.length > 0)
        let context = KumoroGate.Context(label: field.label, role: field.role, app: field.app)
        let verdict = KumoroGate.check(step, context, permission: permission)
        if case .block(let why) = verdict { showReply(why); return }
        revision &+= 1
        let rev = revision, gen = generation
        work = Task {
            defer {
                if current(rev, gen) { work = nil; phase = voiceOn ? .listening : .ready }
            }
            if case .pause(let reason) = verdict {
                let label = "Edit \(edit.range.length) selected characters in \(field.app) with \(edit.replacement?.count ?? 0) characters"
                guard await waitForApproval(.init(step: step, reason: reason, label: label)) else { return }
            }
            guard current(rev, gen), self.field != nil, dictationEnabled, keyboardTarget(scope) == target,
                  KumoroGate.check(step, context, permission: permission) == verdict else { return }
            guard var after = field.apply(edit) else {
                self.field = nil
                waiting = true
                showReply("I couldn’t verify the edit. Check the field and say resume.")
                return
            }
            if undo { after.undo = nil }
            self.field = after
            capture.invalidate()
        }
    }

    /// Wispr Flow-style dictation: one quick model call turns the utterance into finished text, then it's typed at the
    /// cursor like any dictated words (same gate, same verified edit). The plain words go in if the call fails or drifts.
    private func formatAndInsert(_ speech: String, field: KumoroField, target: KumoroKeyboardTarget, scope: KumoroScope,
                                 planner: KumoroPlanning) {
        revision &+= 1
        let rev = revision, gen = generation
        phase = .thinking
        work = Task {
            defer {
                planner.cancel()
                if current(rev, gen) {
                    work = nil
                    phase = voiceOn ? .listening : .ready
                    if !dictationQueue.isEmpty, self.field != nil {
                        let next = dictationQueue.joined(separator: " ")
                        dictationQueue = []
                        dictate(next)
                    }
                }
            }
            let before = (field.value as NSString).substring(to: min(field.selection.location, (field.value as NSString).length))
            var text = speech
            if withinCallBudget() {
                callsThisSession += 1
                text = await tidy(speech, app: field.app, before: before, planner: planner)
            }
            guard current(rev, gen), let now = self.field, now.unchanged(), dictationEnabled, keyboardTarget(scope) == target else { return }
            let edit = KumoroEdit(range: now.selection, replacement: KumoroDictationFormat.joined(text, after: String(before)))
            let step = KumoroStep.type(nil, text: edit.replacement ?? "", replace: edit.range.length > 0)
            let context = KumoroGate.Context(label: now.label, role: now.role, app: now.app)
            let verdict = KumoroGate.check(step, context, permission: permission)
            switch verdict {
            case .block(let why): showReply(why); return
            case .pause(let reason):
                let label = "Type \(text.count) characters in \(now.app)"
                guard await waitForApproval(.init(step: step, reason: reason, label: label)), current(rev, gen) else { return }
            case .allow: break
            }
            guard let after = now.apply(edit) else {
                self.field = nil
                waiting = true
                showReply("I couldn’t verify the edit. Check the field and say resume.")
                return
            }
            self.field = after
            capture.invalidate()
        }
    }

    /// One utterance tidied by the model, or the words as heard when the call fails or drifts.
    private func tidy(_ speech: String, app: String, before: String, planner: KumoroPlanning) async -> String {
        usage.calls += 1
        await planner.begin(goal: "Dictation")
        let turn = KumoroTurn(goal: "Dictation", revision: revision, screenText: "", picture: nil, pictureSize: .zero, recent: [],
                               results: [], steer: nil, rawPrompt: KumoroDictationFormat.prompt(speech: speech, app: app, before: before))
        if let raw = try? await planner.next(turn, partial: { _ in }), let tidy = KumoroDictationFormat.accept(raw, speech: speech) {
            return tidy
        }
        Log.app.notice("kumoro dictation: typed as heard (format failed or drifted)")
        return speech
    }

    /// The safety check for one risky step: a short model call, never longer than its planner timeout.
    /// No model, a model-call cap, an error or an unclear answer all mean "ask the user".
    private func reviewSafety(_ step: KumoroStep, _ look: KumoroLook, _ ctx: KumoroGate.Context, _ reason: String,
                              request: String) async -> KumoroSafetyReview.Verdict {
        guard !callCapReached || usingLocal, let planner = buildPlanner(.review) else { return .ask(reason) }
        defer { planner.cancel() }
        showCaption("Checking this step for safety…", tag: nil)
        defer { if caption == "Checking this step for safety…" { clearCaption() } }
        usage.calls += 1
        callsThisSession += 1
        await planner.begin(goal: "Safety check")
        let prompt = KumoroSafetyReview.prompt(request: request, action: describe(step, look), app: look.app,
                                                page: [look.window, look.url ?? ""].filter { !$0.isEmpty }.joined(separator: " · "),
                                                target: ctx.label, reason: reason)
        func answer(_ prompt: String) async -> KumoroSafetyReview.Verdict {
            let turn = KumoroTurn(goal: "Safety check", revision: revision, screenText: "", picture: nil, pictureSize: .zero, recent: [],
                                   results: [], steer: nil, rawPrompt: prompt)
            guard let raw = try? await planner.next(turn, partial: { _ in }) else { return .ask(reason) }
            return KumoroSafetyReview.parse(raw)
        }
        var verdict = await answer(prompt)
        if verdict == .unclear, !Task.isCancelled {
            usage.calls += 1
            callsThisSession += 1
            // Asked in full again: local models and Apple's don't remember the first question.
            verdict = await answer(prompt + "\n\nYour answer has to be the single word ALLOW, or ASK: and a reason. Nothing else.")
        }
        Log.app.notice("kumoro safety check: \(verdict == .allow ? "allowed" : "asked", privacy: .public)")
        return verdict == .unclear ? .ask(KumoroSafetyReview.unsure) : verdict
    }

    /// Text within about a quarter of the window around a control, to spot a price next to it.
    private func nearby(_ step: KumoroStep, _ look: KumoroLook) -> [String] {
        guard case .click(.element(let id), _, _) = step, let e = look.element(id) else { return look.elements.map(\.text) }
        return look.elements.filter { abs($0.rect.midX - e.rect.midX) < 0.25 && abs($0.rect.midY - e.rect.midY) < 0.25 }.map(\.text)
    }

    /// Hold-⌃fn dictation in any app: the text to type at the cursor, tidied when that's on, with a space before it
    /// when the field needs one. Reads the focused field (not a password or terminal) for context only.
    func heldDictationText(_ speech: String) async -> String {
        let field = KumoroField.current()
        let before = field.map { ($0.value as NSString).substring(to: min($0.selection.location, ($0.value as NSString).length)) } ?? ""
        let app = field?.app ?? NSWorkspace.shared.frontmostApplication?.localizedName ?? "an app"
        guard dictationFormatted, KumoroDictationFormat.needsModel(speech), !callCapReached || usingLocal,
              let planner = buildPlanner(.dictation) else { return KumoroDictationFormat.joined(speech, after: before) }
        defer { planner.cancel() }
        if isActive { callsThisSession += 1 }
        return KumoroDictationFormat.joined(await tidy(speech, app: app, before: before, planner: planner), after: before)
    }

    @ObservationIgnored var performNative: (KumoroNative, KumoroKeyboardTarget) async throws -> String = { try await $0.perform($1) }

    private func native(_ action: KumoroNative, scope: KumoroScope, rev: Int, gen: Int) async -> String {
        guard let target = keyboardTarget(scope) else { fail("Bring the shared window to the front."); return "Blocked" }
        let verdict = KumoroGate.native(action, permission: permission)
        switch verdict {
        case .block(let why): fail(why); return "Blocked"
        case .pause(let reason):
            guard await waitForApproval(.init(step: nil, reason: reason, label: goal ?? target.app)) else { return "Declined" }
        case .allow: break
        }
        guard current(rev, gen), controlsEnabled, keyboardTarget(scope) == target, !ScreenPrivacy.paused,
              KumoroGate.native(action, permission: permission) == verdict else { return "Blocked" }
        phase = .working
        trace?.local += 1
        if !action.readOnly { trace?.firstAction = clock() }
        do {
            let result = try await performNative(action, target)
            guard current(rev, gen) else { return "Cancelled" }
            verifiedNow()
            showReply(result)
            return "Verified"
        } catch {
            if current(rev, gen) { fail(error.localizedDescription) }
            return "Failed"
        }
    }

    private func targetNumber(_ command: KumoroLabelCommand, scope: KumoroScope, rev: Int, gen: Int) async -> String {
        let old = labels
        labels = nil
        if command == .hide { return "Hidden" }
        phase = .working
        if startCapture {
            capture.controlGoal = "Label active window"
            capture.invalidate()
        }
        guard let look = try? await withLookTimeout(lookTimeout, { [looker] in try await looker(scope, false) }),
              current(rev, gen), numbersEnabled else {
            if current(rev, gen) { fail("I couldn't read the window. Say show numbers again.") }
            return "Blocked"
        }
        recordScreen()
        if startCapture, let id = look.anchor?.window, let frame = Self.windowRect(id),
           Self.isDisplay(scope), !KumoroWindowPick.close(frame, look.viewport.frame) {
            showReply("Share the active window to label it.")
            return "Blocked"
        }
        switch command {
        case .named(let name):
            guard var layout = KumoroLabels(look) else { showReply("Try show grid."); return "Blocked" }
            let matches = look.elements.filter { KumoroScreenUpdate.key($0.text) == name }
            let controls = matches.filter { !$0.role.isEmpty }
            let ids = Set((controls.isEmpty ? matches : controls).map(\.id))
            layout.entries.removeAll { entry in
                guard case .element(let id) = entry.target else { return true }
                return !ids.contains(id)
            }
            guard !layout.entries.isEmpty else { showReply("I can’t find that control. Try show numbers."); return "Blocked" }
            if layout.entries.count == 1 {
                labels = layout
                return await targetNumber(.click(1, right: false, open: false), scope: scope, rev: rev, gen: gen)
            }
            labels = layout
            showReply("Which one? Say click and its number.")
            return "Asked"
        case .show(let links): labels = KumoroLabels(look, links: links)
        case .grid: labels = KumoroLabels(look, grid: CGRect(origin: .zero, size: look.viewport.pictureSize))
        default:
            guard var layout = old, layout.matches(look) else {
                showReply("The labels are out of date. Say show numbers again.")
                return "Blocked"
            }
            let step: KumoroStep
            switch command {
            case .zoom(let n) where layout.grid:
                if let r = layout.entry(n)?.rect { labels = KumoroLabels(look, grid: r) }
                return "Zoom"
            case .preview(let n) where layout.entry(n) != nil:
                layout.preview = n
                labels = layout
                return "Preview"
            case .nudge(let direction) where layout.nudge(direction):
                labels = layout
                return "Preview"
            case .click(let n, let right, let open) where layout.entry(n) != nil:
                step = .click(layout.entries[n - 1].target, button: right ? "right" : "left", count: open ? 2 : 1)
            case .drag(let a, let b) where layout.entry(a) != nil && layout.entry(b) != nil && a != b:
                step = .drag(from: layout.entries[a - 1].target, to: layout.entries[b - 1].target)
            default:
                labels = layout
                showReply("Which visible number?")
                return "Asked"
            }
            guard !startCapture || layout.ownsTargets(of: step, in: look) else {
                showReply("Another window covers the target. Show numbers again.")
                return "Blocked"
            }
            actingLocally = true
            defer { actingLocally = false }
            switch await gateAndPerform(step, look, rev: rev, gen: gen, strict: true, layout: layout) {
            case .ran(let proof):
                if case .click(_, _, true) = command, followWindow, startCapture, look.app == "Finder" {
                    // Follow the document explicitly opened by number, never an unrelated app switch.
                    for _ in 0..<12 {
                        guard current(rev, gen), !ScreenPrivacy.paused else { return "Cancelled" }
                        if let a = anchorNow(), let id = a.window, id != look.anchor?.window,
                           let app = NSRunningApplication(processIdentifier: a.pid),
                           app.bundleIdentifier == "com.apple.TextEdit" {
                            let next = KumoroScope.window(id, app: a.app, title: a.title)
                            self.scope = next
                            menuCache = nil
                            try? await capture.start(next)
                            guard current(rev, gen), keyboardTarget(next) != nil else { return "Blocked" }
                            verifiedNow()
                            showReply("TextEdit is in front.")
                            return "Verified"
                        }
                        try? await Task.sleep(for: .milliseconds(75))
                    }
                }
                if current(rev, gen), proof?.contains("confirmed") != true && proof?.contains("screen changed") != true {
                    showReply("I couldn’t verify a change. Say show numbers to check again.")
                }
                return "Input"
            case .declined: return "Declined"
            default:
                if current(rev, gen) { showReply("Target unavailable. Say show numbers again.") }
                return "Blocked"
            }
        }
        guard let labels else { showReply("No targets found. Try show grid."); return "Blocked" }
        say = "\(labels.entries.count) targets"
        return "Shown"
    }

    private static func isDisplay(_ scope: KumoroScope) -> Bool {
        if case .display = scope { return true }
        return false
    }

    private func localToggle(_ command: KumoroToggleCommand, scope: KumoroScope, rev: Int, gen: Int) async -> String? {
        guard startCapture, let target = keyboardTarget(scope), let anchor = anchorNow(), anchor.window == target.window else { return nil }
        if let page = command.page, !anchor.title.hasPrefix(page) { return nil }
        guard await waitForFinal(rev, gen), current(rev, gen), keyboardTarget(scope) == target else { return "Cancelled" }
        var bindings: [(KumoroToggleCommand.Change, AXHandle)] = []
        for change in command.changes {
            switch await KumoroFieldCommand.resolve(label: change.label, roles: ["AXCheckBox"], pid: target.pid) {
            case .unique(let handle):
                guard KumoroAccess.check(handle) == nil, KumoroAccess.checked(handle) != nil else { return nil }
                bindings.append((change, handle))
            case .ambiguous: showReply("Which \(change.label) checkbox?"); trace?.ending = "asked"; return "Asked"
            case .unavailable: return nil
            }
        }
        guard current(rev, gen), keyboardTarget(scope) == target, anchor.drift(to: anchorNow(), strict: true) == nil else { return "Cancelled" }
        phase = .working
        for (change, handle) in bindings {
            guard current(rev, gen), keyboardTarget(scope) == target, KumoroAccess.check(handle) == nil,
                  let before = KumoroAccess.checked(handle) else { return "Blocked" }
            if before == change.enabled { continue }
            let step = KumoroStep.click(.element("checkbox"), button: "left", count: 1)
            let context = KumoroGate.Context(label: change.label, role: "checkbox", app: target.app)
            let verdict = KumoroGate.check(step, context, permission: permission)
            switch verdict {
            case .block(let why): fail(why); return "Blocked"
            case .pause(let why):
                guard await waitForApproval(.init(step: step, reason: why, label: change.label)), current(rev, gen),
                      case .unique(let fresh) = await KumoroFieldCommand.resolve(label: change.label, roles: ["AXCheckBox"], pid: target.pid), fresh == handle else { return "Declined" }
            case .allow: break
            }
            guard current(rev, gen), keyboardTarget(scope) == target,
                  anchorNow()?.window == target.window,
                  KumoroGate.check(step, context, permission: permission) == verdict,
                  KumoroAccess.checked(handle) == before else { return "Cancelled" }
            switch await KumoroAccess.press(handle, expect: nil, didDispatch: {
                self.trace?.local += 1
                if self.trace?.firstAction == nil { self.trace?.firstAction = self.clock() }
                self.stepCount += 1
                self.capture.invalidate()
            }) {
            case .done: break
            case .skipped(let why), .stopped(let why): fail(why); return "Blocked"
            }
            var verified = false
            for _ in 0..<15 {
                guard current(rev, gen), keyboardTarget(scope) == target else { return "Cancelled" }
                if KumoroAccess.stillReadable(handle), KumoroAccess.checked(handle) == change.enabled { verified = true; break }
                try? await Task.sleep(for: .milliseconds(20))
            }
            guard verified else { fail("The checkbox did not confirm its requested state."); return "Blocked" }
        }
        guard bindings.allSatisfy({ KumoroAccess.checked($0.1) == $0.0.enabled }) else { fail("The checkbox states changed before verification."); return "Blocked" }
        verifiedNow()
        showReply("The requested checkbox states are set.")
        return "Verified"
    }

    private func localFilter(_ command: KumoroFilterCommand, scope: KumoroScope, rev: Int, gen: Int) async -> String? {
        guard startCapture, let target = keyboardTarget(scope), ["com.google.chrome", "com.apple.safari"].contains(target.bundle.lowercased()),
              let anchor = anchorNow(), anchor.window == target.window else { return nil }
        if let page = command.page, !anchor.title.hasPrefix(page) { return nil }
        guard await waitForFinal(rev, gen), current(rev, gen), keyboardTarget(scope) == target else { return "Cancelled" }
        let field = KumoroFieldCommand(label: command.field, value: command.value)
        guard case .unique(let destination) = await KumoroFieldCommand.resolve(field, pid: target.pid), destination.web,
              let page = KumoroTransferCommand.pageIdentity(destination) else { return nil }
        var currentDestination = destination
        var filterDispatched = false
        func samePage() -> Bool {
            current(rev, gen) && keyboardTarget(scope) == target && KumoroAnchor.sameEdit(anchor, now: anchorNow(), dispatched: filterDispatched) &&
                KumoroTransferCommand.pageIdentity(currentDestination) == page
        }
        let existingValue = ScreenControls.rawValue(currentDestination.element)
        if existingValue != command.value {
            let type = KumoroStep.type(nil, text: command.value, replace: true)
            let typeContext = KumoroGate.Context(label: command.field, role: currentDestination.role, app: target.app)
            let verdict = KumoroGate.check(type, typeContext, permission: permission)
            switch verdict {
            case .block(let why): fail(why); return "Blocked"
            case .pause(let why):
                guard await waitForApproval(.init(step: type, reason: why, label: command.field)), current(rev, gen) else { return "Declined" }
            case .allow: break
            }
            func canEdit() -> Bool { samePage() && KumoroGate.check(type, typeContext, permission: permission) == verdict }
            guard canEdit() else { return "Cancelled" }
            phase = .working
            switch await KumoroAccess.replaceField(command.value, in: currentDestination, stillBound: canEdit, didDispatch: {
                filterDispatched = true
                self.trace?.local += 1
                self.trace?.firstAction = self.clock()
                self.stepCount += 1
                self.capture.invalidate()
            }) {
            case .done: break
            case .skipped: return nil
            case .stopped(let why): fail(why); trace?.failed += 1; return "Blocked"
            }
        }
        var result: AXHandle?
        for _ in 0..<8 {
            guard current(rev, gen), keyboardTarget(scope) == target, anchor.drift(to: anchorNow(), strict: true) == nil else {
                return "Cancelled"
            }
            // Re-resolve if a re-render replaced the filter field inside the SAME page.
            if !KumoroAccess.stillReadable(currentDestination) || ScreenControls.rawValue(currentDestination.element) != command.value {
                guard case .unique(let rebound) = await KumoroFieldCommand.resolve(field, pid: target.pid),
                      rebound.web, KumoroTransferCommand.pageIdentity(rebound) == page else {
                    return "Cancelled"
                }
                currentDestination = rebound
            }
            guard samePage() else { return "Cancelled" }
            guard ScreenControls.rawValue(currentDestination.element) == command.value else {
                try? await Task.sleep(for: .milliseconds(50))
                continue
            }
            switch await KumoroFieldCommand.resolve(label: command.resultLabel, roles: ["AXButton", "AXLink"], pid: target.pid) {
            case .unique(let handle) where handle.web && KumoroTransferCommand.pageIdentity(handle) == page:
                result = handle
            case .ambiguous:
                showReply("Which matching result should I open?"); trace?.ending = "asked"; return "Asked"
            default: break
            }
            if result != nil { break }
            try? await Task.sleep(for: .milliseconds(50))
        }
        guard let result else { fail("The filter was filled, but the matching result could not be identified."); return "Blocked" }
        let click = KumoroStep.click(.element("filter-result"), button: "left", count: 1)
        let clickContext = KumoroGate.Context(label: command.resultLabel, role: result.role, app: target.app)
        let clickVerdict = KumoroGate.check(click, clickContext, permission: permission)
        switch clickVerdict {
        case .block(let why): fail(why); return "Blocked"
        case .pause(let why):
            guard await waitForApproval(.init(step: click, reason: why, label: command.resultLabel)), current(rev, gen),
                  case .unique(let fresh) = await KumoroFieldCommand.resolve(label: command.resultLabel, roles: ["AXButton", "AXLink"], pid: target.pid), fresh == result else { return "Declined" }
        case .allow: break
        }
        guard samePage(), ScreenControls.rawValue(currentDestination.element) == command.value,
              KumoroTransferCommand.pageIdentity(result) == page,
              KumoroGate.check(click, clickContext, permission: permission) == clickVerdict else { return "Cancelled" }
        switch await KumoroAccess.press(result, expect: .anyChange, didDispatch: {
            self.trace?.local += 1
            if self.trace?.firstAction == nil { self.trace?.firstAction = self.clock() }
            self.stepCount += 1
            self.capture.invalidate()
        }) {
        case .done(let proof):
            if proof.contains("confirmed") || proof.contains("screen changed") {
                verifiedNow(); showReply("Opened the matching result."); return "Verified"
            }
        case .skipped(let why), .stopped(let why): fail(why); return "Blocked"
        }
        for _ in 0..<12 {
            guard current(rev, gen), keyboardTarget(scope) == target else { return "Cancelled" }
            if let now = anchorNow(), now.title != anchor.title {
                verifiedNow(); showReply("Opened the matching result."); return "Verified"
            }
            try? await Task.sleep(for: .milliseconds(40))
        }
        fail("The result was opened, but the change could not be verified.")
        return "Blocked"
    }

    private struct PendingTransfer {
        let target: KumoroKeyboardTarget
        let original: KumoroAnchor
        let value: String
        let started: TimeInterval
    }
    private var receiptCheck: PendingTransfer?
    var needsReceiptCheck: Bool { receiptCheck != nil }
    var presentation: KumoroPresentationState {
        .derive(phase: phase, goal: goal, scopeTitle: scope?.title ?? "This Mac",
                approval: approval, takeoverFrozen: takeoverFrozen,
                pendingReceiptCheck: receiptCheck == nil ? nil : "Awaiting confirmation",
                elapsedSeconds: receiptCheck.map { Int(clock() - $0.started) } ?? 0,
                reply: lastError == nil ? reply : nil, partialProgress: batchProgress, verifiedFileURL: savedScreenshot)
    }

    func saveScreenshot(copy: Bool) {
        guard hasScreenshot, let shot = screenshot, !ScreenPrivacy.paused, work == nil,
              !ScreenPrivacy.blocked(id: nil, name: shot.source, extra: ScreenPrivacy.exclusions) else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "Kumoro-\(UUID().uuidString.prefix(8)).png"
        let rev = revision, gen = generation, version = NSPasteboard.general.changeCount
        panel.begin { [weak self] result in
            guard let self, result == .OK, let url = panel.url, self.current(rev, gen),
                  self.hasScreenshot, self.screenshot?.png == shot.png, !ScreenPrivacy.paused,
                  !ScreenPrivacy.blocked(id: nil, name: shot.source, extra: ScreenPrivacy.exclusions),
                  let image = NSBitmapImageRep(data: shot.png)?.cgImage else { return }
            let size = CGSize(width: image.width, height: image.height)
            let outcome = KumoroRegionCapture.saveAndCopy(image: image, regionInPoints: CGRect(origin: .zero, size: size),
                displaySizeInPoints: size, displayScale: 1, destinationURL: url,
                saveWriter: { bytes, url in
                    try bytes.write(to: url, options: .withoutOverwriting)
                    guard try Data(contentsOf: url) == bytes else { throw CocoaError(.fileReadCorruptFile) }
                }, clipboardChangeCount: { NSPasteboard.general.changeCount }, expectedChangeCount: version,
                clipboardWriter: { data in
                    guard copy else { return false }
                    let board = NSPasteboard.general
                    board.clearContents()
                    return board.setData(data, forType: .png) && board.data(forType: .png) == data
                })
            self.savedScreenshot = outcome.fileURL
            self.showReply(copy ? outcome.summary : outcome.fileSaved ? "Saved \(url.lastPathComponent)." :
                "Couldn’t save the image. Choose a new file name.")
        }
    }

    func dismissReceiptCheck() {
        guard work == nil else { return }
        receiptCheck = nil
        queueAutoStartBlocked = true
        showReply("Submission unverified. Check the destination before trying again.")
    }

    @discardableResult
    func checkTransferResult() -> Bool {
        guard let pending = receiptCheck, isActive, phase != .paused, !ScreenPrivacy.paused,
              let scope, keyboardTarget(scope) == pending.target,
              let now = anchorNow(), pending.original.drift(to: now, strict: false) == nil,
              now.window == pending.target.window,
              KumoroTransferProof.matchesConfirmation(previous: pending.original.title,
                                                       current: now.title, value: pending.value) else { return false }
        receiptCheck = nil
        lastError = nil
        verifiedNow()
        showReply("The destination confirmed the transferred value.")
        return true
    }

    private func localTransfer(_ command: KumoroTransferCommand, scope: KumoroScope, rev: Int, gen: Int) async -> String? {
        guard startCapture, Self.isDisplay(scope), let source = keyboardTarget(scope), source.bundle == "com.apple.TextEdit",
              let document = KumoroNoteCommand.document(pid: source.pid), document.lastPathComponent == command.filename,
              let field = KumoroField.current(), field.window == source.window, field.role == "AXTextArea",
              let value = command.value(in: field.value) else { return nil }
        var proof = KumoroTransferProof(runToken: UUID().uuidString)
        guard proof.recordSourceRead(value: value, sourceID: document.path) else {
            fail("I couldn’t verify a single non-sensitive value."); return "Blocked"
        }
        let browsers = NSRunningApplication.runningApplications(withBundleIdentifier: command.browser).filter { !ScreenPrivacy.blocked($0) }
        guard browsers.count == 1, let browser = browsers.first, let app = browser.localizedName else { return nil }
        let openStep = KumoroStep.open(app)
        let openContext = KumoroGate.Context(app: app)
        let openVerdict = KumoroGate.check(openStep, openContext, permission: permission)
        guard await waitForFinal(rev, gen), current(rev, gen) else { return "Cancelled" }
        switch openVerdict {
        case .block(let why): fail(why); return "Blocked"
        case .pause(let why):
            guard await waitForApproval(.init(step: openStep, reason: why, label: app)), current(rev, gen) else { return "Declined" }
        case .allow: break
        }
        guard keyboardTarget(scope) == source, field.unchanged(), KumoroNoteCommand.document(pid: source.pid) == document,
              KumoroGate.check(openStep, openContext, permission: permission) == openVerdict else { return "Cancelled" }
        phase = .working
        trace?.local += 1
        trace?.firstAction = clock()
        stepCount += 1
        KumoroInputTiming.current?.post()
        guard await KumoroFront.bring(browser, openIfNeeded: false), current(rev, gen),
              let target = keyboardTarget(scope), target.pid == browser.processIdentifier else {
            return nil
        }
        var settledAnchor: KumoroAnchor?
        for _ in 0..<8 {
            if let a = anchorNow(), a.window == target.window, command.matches(a.title) {
                settledAnchor = a
                break
            }
            try? await Task.sleep(for: .milliseconds(50))
            guard current(rev, gen), keyboardTarget(scope) == target else { return nil }
        }
        guard let anchor = settledAnchor else { return nil }
        func samePage() -> Bool {
            current(rev, gen) && keyboardTarget(scope) == target && anchor.drift(to: anchorNow(), strict: true) == nil
        }
        let fieldCommand = KumoroFieldCommand(label: command.field, value: value)
        var resolvedDest: AXHandle?
        for attempt in 0..<4 {
            let res = await KumoroFieldCommand.resolve(fieldCommand, pid: target.pid)
            if case .unique(let found) = res { resolvedDest = found; break }
            if case .ambiguous = res { return nil }
            guard attempt < 3 else { break }
            try? await Task.sleep(for: .milliseconds(75))
            guard samePage() else { return nil }
        }
        guard let destination = resolvedDest, destination.web,
              samePage(), let page = KumoroTransferCommand.pageIdentity(destination) else { return nil }
        let identity = KumoroTransferProof.Identity(sourceID: document.path, windowID: target.window,
                                                      pageID: page, fieldID: command.field)
        func sourceIntact() -> Bool {
            !ScreenPrivacy.paused && ScreenPrivacy.permitted(field.element)
                && ScreenControls.rawValue(field.element) == field.value
                && KumoroNoteCommand.document(pid: source.pid) == document
        }
        guard sourceIntact(), proof.bindDestination(identity: identity) else {
            fail("The source document changed."); return "Blocked"
        }
        let button: AXHandle?
        if let name = command.button {
            guard case .unique(let found) = await KumoroFieldCommand.resolve(label: name, roles: ["AXButton"], pid: target.pid),
                  found.web, samePage(), KumoroTransferCommand.pageIdentity(found) == page else {
                showReply("Which \(name) button should I use?"); trace?.ending = "asked"; return "Asked"
            }
            button = found
        } else { button = nil }
        let type = KumoroStep.type(nil, text: value, replace: true)
        let context = KumoroGate.Context(label: command.field, role: destination.role, app: target.app)
        let editVerdict = KumoroGate.check(type, context, permission: permission)
        switch editVerdict {
        case .block(let why): fail(why); return "Blocked"
        case .pause(let why):
            guard await waitForApproval(.init(step: type, reason: why, label: command.field)), current(rev, gen) else { return "Declined" }
        case .allow: break
        }
        var dispatched = false
        func sameDocument() -> Bool {
            current(rev, gen) && keyboardTarget(scope) == target &&
                anchorNow()?.window == target.window &&
                KumoroTransferCommand.pageIdentity(destination) == page &&
                KumoroGate.check(type, context, permission: permission) == editVerdict
        }
        func canEdit() -> Bool {
            dispatched ? sameDocument() : (samePage() && sameDocument() && sourceIntact())
        }
        guard canEdit() else { return "Cancelled" }
        switch await KumoroAccess.replaceField(value, in: destination, stillBound: canEdit, didDispatch: {
            dispatched = true
            self.trace?.local += 1
            self.stepCount += 1
            self.capture.invalidate()
        }) {
        case .done: break
        case .skipped: return nil
        case .stopped(let reason): fail(reason); trace?.failed += 1; return "Blocked"
        }
        guard sameDocument(), sourceIntact(), let observed = ScreenControls.rawValue(destination.element),
              proof.confirmReadBack(observedValue: observed, current: identity) else {
            fail("The field or source changed after entry. Nothing was submitted."); return "Blocked"
        }
        guard let button, let name = command.button else {
            guard proof.completeWithoutSubmit() else { return "Blocked" }
            verifiedNow(); showReply("Copied the value into \(command.field)."); return "Verified"
        }
        guard proof.requestSubmitApproval(current: identity) else { return "Blocked" }
        let click = KumoroStep.click(.element("transfer-button"), button: "left", count: 1)
        let submitContext = KumoroGate.Context(label: name, role: "button", app: target.app)
        // Every explicit form submission gets approval, even when its label is not one of the known risk words.
        guard permission != .observeOnly else { fail("The field was filled, but permission changed before submission."); return "Blocked" }
        if case .block(let why) = KumoroGate.check(click, submitContext, permission: permission) { fail(why); return "Blocked" }
        let approvalPermission = permission
        guard await waitForApproval(.init(step: click, reason: "Press \(name) on the verified destination page?", label: [target.app, name, command.page].joined(separator: " · "))), current(rev, gen) else {
            return "Declined"
        }
        guard samePage(), permission == approvalPermission, permission != .observeOnly,
              case .unique(let freshField) = await KumoroFieldCommand.resolve(fieldCommand, pid: target.pid), freshField == destination,
              ScreenControls.rawValue(freshField.element) == value,
              case .unique(let freshButton) = await KumoroFieldCommand.resolve(label: name, roles: ["AXButton"], pid: target.pid), freshButton == button,
              samePage(), KumoroTransferCommand.pageIdentity(freshField) == page,
              KumoroTransferCommand.pageIdentity(freshButton) == page else {
            fail("The destination changed during approval; the form was not submitted."); return "Blocked"
        }
        phase = .working
        consequentialAttempted = true
        switch await KumoroAccess.press(freshButton, expect: nil, stillBound: {
            samePage() && sourceIntact() && self.permission == approvalPermission &&
                !self.composerState.isOwned && !self.takeoverFrozen &&
                KumoroTransferCommand.pageIdentity(freshField) == page &&
                KumoroTransferCommand.pageIdentity(freshButton) == page &&
                ScreenControls.rawValue(freshField.element) == value &&
                proof.markSubmitDispatched(current: identity)
        }, didDispatch: {
            self.receiptCheck = PendingTransfer(target: target, original: anchor, value: value, started: self.clock())
            self.trace?.local += 1
            self.stepCount += 1
            KumoroInputTiming.current?.post()
            self.capture.invalidate()
        }) {
        case .done: break
        case .skipped(let why), .stopped(let why): fail(why); trace?.failed += 1; return "Blocked"
        }
        // No further dispatch while confirmation is pending. Allow delayed page updates.
        let deadline = clock() + 4
        for delay in [25, 50, 100] + Array(repeating: 200, count: 20) {
            guard current(rev, gen), keyboardTarget(scope) == target else { return "Cancelled" }
            if checkTransferResult() { return "Verified" }
            if clock() >= deadline { break }
            do { try await Task.sleep(for: .milliseconds(delay)) } catch { return "Cancelled" }
        }
        fail("The send action was attempted, but I couldn’t verify a receipt. Check result before retrying.")
        return "Blocked"
    }

    private func localNote(_ command: KumoroNoteCommand, scope: KumoroScope, rev: Int, gen: Int) async -> String? {
        guard startCapture, let target = keyboardTarget(scope), target.bundle == "com.apple.TextEdit",
              let document = KumoroNoteCommand.document(pid: target.pid),
              command.filename == nil || command.filename == document.lastPathComponent,
              let field = KumoroField.current(), field.window == target.window, field.role == "AXTextArea",
              let size = try? document.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 400_000,
              let disk = try? String(contentsOf: document, encoding: .utf8), disk == field.value else { return nil }
        let insertion = command.insertion(after: field.value)
        let expected = field.value + insertion
        let step = KumoroStep.type(nil, text: insertion, replace: false)
        let context = KumoroGate.Context(label: field.label, role: field.role, app: target.app)
        let verdict = KumoroGate.check(step, context, permission: permission)
        switch verdict {
        case .block(let why): fail(why); return "Blocked"
        case .pause(let why):
            guard await waitForFinal(rev, gen), await waitForApproval(.init(step: step, reason: why, label: "Append and save " + document.lastPathComponent)), current(rev, gen) else { return "Declined" }
        case .allow: break
        }
        guard await waitForFinal(rev, gen), current(rev, gen), keyboardTarget(scope) == target,
              KumoroNoteCommand.document(pid: target.pid) == document, field.unchanged(),
              (try? String(contentsOf: document, encoding: .utf8)) == disk,
              KumoroGate.check(step, context, permission: permission) == verdict else { return "Cancelled" }
        var rangeSettable = DarwinBoolean(false), textSettable = DarwinBoolean(false)
        guard AXUIElementIsAttributeSettable(field.element, kAXSelectedTextRangeAttribute as CFString, &rangeSettable) == .success,
              AXUIElementIsAttributeSettable(field.element, kAXSelectedTextAttribute as CFString, &textSettable) == .success,
              rangeSettable.boolValue, textSettable.boolValue else { return nil }
        phase = .working
        trace?.firstAction = clock()
        trace?.local += 1
        stepCount += 1
        KumoroInputTiming.current?.post()
        guard let edited = field.apply(.init(range: NSRange(location: field.value.utf16.count, length: 0), replacement: insertion)),
              edited.value == expected else { fail("The appended text could not be verified."); return "Blocked" }
        guard current(rev, gen), keyboardTarget(scope) == target, edited.unchanged(),
              KumoroNoteCommand.document(pid: target.pid) == document,
              KumoroGate.check(step, context, permission: permission) == verdict else { return "Cancelled" }
        do { try await ScreenDriver().key("cmd+s") }
        catch { fail("The save could not be sent."); return "Blocked" }
        capture.invalidate()
        for _ in 0..<20 {
            guard current(rev, gen), keyboardTarget(scope) == target else { return "Cancelled" }
            if (try? String(contentsOf: document, encoding: .utf8)) == expected {
                verifiedNow()
                showReply("Appended and saved " + document.lastPathComponent + ".")
                return "Verified"
            }
            try? await Task.sleep(for: .milliseconds(40))
        }
        fail("The saved file could not be verified.")
        return "Blocked"
    }

    private func localCalculator(_ command: KumoroCalculatorCommand, scope: KumoroScope, rev: Int, gen: Int) async -> String? {
        guard startCapture, let target = keyboardTarget(scope), target.bundle == "com.apple.calculator",
              let anchor = anchorNow(), anchor.pid == target.pid, anchor.window == target.window else { return nil }
        guard await waitForFinal(rev, gen), current(rev, gen), keyboardTarget(scope) == target else { return "Cancelled" }
        switch command.start(display: KumoroCalculatorBatch.display(pid: target.pid)) {
        case .unreadable: return nil
        case .alreadyShown:
            verifiedNow()
            showReply(command.expected)
            return "Verified"
        case .press: break
        }
        let look = KumoroLook(viewport: .init(frame: .zero, pictureSize: .zero), elements: [], jpeg: nil,
                               app: target.app, window: anchor.title, url: nil, keyboardTarget: target, anchor: anchor)
        phase = .working
        actingLocally = true
        defer { actingLocally = false }
        switch await gateAndPerform(.key(command.keys), look, rev: rev, gen: gen, strict: true) {
        case .ran:
            for _ in 0..<12 {
                guard current(rev, gen), keyboardTarget(scope) == target else { return "Cancelled" }
                if command.represented(in: KumoroCalculatorBatch.display(pid: target.pid)) {
                    verifiedNow()
                    showReply(command.expected)
                    return "Verified"
                }
                try? await Task.sleep(for: .milliseconds(25))
            }
            fail("Calculator did not confirm the expected result.")
            return "Blocked"
        case .declined: return "Declined"
        default: return "Blocked"
        }
    }

    func progressSummary() -> String {
        let summary = KumoroProgressSummary.format(goal: goal, phase: phase, log: log, pendingApproval: approval)
        guard !taskQueue.isEmpty || !checkpoint.verifiedStepIDs.isEmpty || checkpoint.pendingProofStepID != nil else { return summary }
        let pending = checkpoint.pendingProofStepID == nil ? "" : " One queued task remains unverified."
        return summary + " Queue: \(checkpoint.verifiedStepIDs.count) verified, \(taskQueue.count) waiting." + pending
    }

    private func localWebSearch(_ command: KumoroWebSearchCommand, scope: KumoroScope, rev: Int, gen: Int) async -> String? {
        guard startCapture else { return nil }
        guard await waitForFinal(rev, gen), current(rev, gen) else { return "Cancelled" }
        guard permission != .observeOnly, !ScreenPrivacy.paused else {
            fail("Opening web searches is off in watch-only mode or in a private app.")
            return "Blocked"
        }
        phase = .working
        trace?.local += 1
        trace?.firstAction = clock()
        stepCount += 1
        KumoroInputTiming.current?.post()
        note(.step, "Search: " + command.query)
        let config = NSWorkspace.OpenConfiguration()
        do {
            let appURL: URL? = if let bundleID = command.bundleIdentifier {
                NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
            } else if let genericHTTPS = URL(string: "https://example.com") {
                // Resolve the user's real default web browser so site-specific PWAs (e.g. YouTube.app)
                // don't hijack search URLs and drop the query path.
                NSWorkspace.shared.urlForApplication(toOpen: genericHTTPS)
            } else {
                nil
            }
            if let appURL {
                try await NSWorkspace.shared.open([command.url], withApplicationAt: appURL, configuration: config)
            } else {
                NSWorkspace.shared.open(command.url)
            }
        } catch {
            fail("Couldn’t open the browser: \(error.localizedDescription)")
            return "Blocked"
        }
        verifiedNow()
        showReply("Opened search for “\(command.query)”.")
        return "Verified"
    }

    private func localFileAudit(_ folder: URL, rev: Int, gen: Int) async -> String? {
        guard await waitForFinal(rev, gen), current(rev, gen) else { return "Cancelled" }
        phase = .working
        note(.step, "Audit (read-only): " + folder.lastPathComponent)
        do {
            let report = try await Task.detached(priority: .userInitiated) {
                try KumoroFileAudit.analyze(folder: folder)
            }.value
            guard current(rev, gen) else { return "Cancelled" }
            trace?.local += 1
            trace?.firstAction = clock()
            verifiedNow()
            showReply(report.summary)
            return "Verified"
        } catch {
            fail(error.localizedDescription)
            return "Blocked"
        }
    }

    private func localFinder(_ command: KumoroFinderCommand, scope: KumoroScope, rev: Int, gen: Int) async -> String? {
        guard startCapture else { return nil }
        let explicitTarget = command.baseFolder != nil
        if case .sort(let folder, let column) = command.operation {
            guard await waitForFinal(rev, gen), current(rev, gen) else { return "Cancelled" }
            guard permission != .observeOnly, !ScreenPrivacy.paused else {
                fail("Watch-only mode prevents changing Finder view settings.")
                return "Blocked"
            }
            phase = .working
            do {
                let message = try KumoroFinderCommand.performSort(folder: folder, by: column)
                trace?.local += 1
                trace?.firstAction = clock()
                stepCount += 1
                KumoroInputTiming.current?.post()
                verifiedNow()
                showReply(message)
                return "Verified"
            } catch {
                fail(error.localizedDescription)
                return "Blocked"
            }
        }
        var boundTarget: KumoroKeyboardTarget?
        var boundAnchor: KumoroAnchor?
        if !explicitTarget {
            guard let target = keyboardTarget(scope), target.bundle == "com.apple.finder",
                  let anchor = anchorNow(), anchor.pid == target.pid, anchor.window == target.window else { return nil }
            if let title = command.window, title != anchor.title { return nil }
            guard await waitForFinal(rev, gen), current(rev, gen), keyboardTarget(scope) == target,
                  anchor.drift(to: anchorNow(), strict: true) == nil else { return "Cancelled" }
            boundTarget = target
            boundAnchor = anchor
        } else {
            guard await waitForFinal(rev, gen), current(rev, gen) else { return "Cancelled" }
        }
        let verdict = KumoroGate.finderEdit(permission: permission)
        func stillBound() -> Bool {
            guard current(rev, gen), KumoroGate.finderEdit(permission: permission) == verdict else { return false }
            if let boundTarget, let boundAnchor {
                return keyboardTarget(scope) == boundTarget && boundAnchor.drift(to: anchorNow(), strict: true) == nil
            }
            return true
        }
        switch verdict {
        case .block(let why): fail(why); return "Blocked"
        case .pause(let why):
            guard await waitForApproval(.init(step: nil, reason: why, label: goal ?? "Finder")), current(rev, gen) else { return "Declined" }
        case .allow: break
        }
        guard stillBound() else { return "Cancelled" }
        guard let directory = command.baseFolder?.url ?? KumoroFinderCommand.directory() else { return nil }
        guard stillBound() else { return "Cancelled" }
        phase = .working
        do {
            let result = try command.perform(in: directory) {
                self.trace?.local += 1
                self.trace?.firstAction = self.clock()
                self.stepCount += 1
                KumoroInputTiming.current?.post()
            }
            capture.invalidate()
            verifiedNow()
            showReply(result)
            return "Verified"
        } catch {
            fail(error.localizedDescription)
            return "Blocked"
        }
    }

    /// Optional, default-off Raycast MCP & local workflow library route (Quicklinks + plain-text Snippets only).
    /// Enforces double policy checks, disambiguation, zero token/snippet logging, and leaves drafts unsent.
    private func localRaycast(_ text: String, scope: KumoroScope, rev: Int, gen: Int, started: TimeInterval) async -> String? {
        guard raycastSettings.enabled else { return nil }
        let approvedHosts = raycastSettings.approvedHosts
        let route: KumoroRaycastRouter.RouteResult

        if let pending = pendingRaycastChoice {
            guard await waitForFinal(rev, gen), current(rev, gen) else { return "Cancelled" }
            let resolved = KumoroRaycastRouter.resolveChoice(reply: text, pending: pending, approvedHosts: approvedHosts)
            if case .needsChoice(let q, let stillPending) = resolved {
                pendingRaycastChoice = stillPending
                showReply(q)
                trace?.ending = "asked"
                return "Asked"
            }
            pendingRaycastChoice = nil
            route = resolved
        } else {
            let intent = KumoroRaycastRouter.parseIntent(text)
            switch intent {
            case .none:
                return nil
            case .compoundBlocked(let why):
                guard await waitForFinal(rev, gen), current(rev, gen) else { return "Cancelled" }
                fail(why)
                return "Blocked"
            case .unsupportedExplicit(let why):
                guard await waitForFinal(rev, gen), current(rev, gen) else { return "Cancelled" }
                showReply(why)
                trace?.ending = "failed"
                return "Unavailable"
            case .quicklink(let query, let explicit):
                guard raycastSettings.quicklinksEnabled else {
                    guard explicit else { return nil }
                    guard await waitForFinal(rev, gen), current(rev, gen) else { return "Cancelled" }
                    showReply("Quicklinks are turned off in Settings → Integrations.")
                    trace?.ending = "failed"
                    return "Unavailable"
                }
                guard await waitForFinal(rev, gen), current(rev, gen) else { return "Cancelled" }
                var candidates = raycastSettings.library.quicklinks
                if raycastSettings.catalog.supports(.quicklinks),
                   case .success(let ep) = KumoroRaycastValidation.validateLoopbackEndpoint(raycastSettings.endpoint),
                   let token = raycastSettings.loadToken() {
                    if let remote = try? await raycastProvider.resolveQuicklinks(query: query, catalog: raycastSettings.catalog, endpoint: ep, token: token) {
                        guard current(rev, gen) else { return "Cancelled" }
                        candidates += remote
                    }
                }
                route = KumoroRaycastRouter.routeQuicklinks(query: query, candidates: candidates, approvedHosts: approvedHosts, originalGoal: text, explicit: explicit)
            case .snippet(let query, let explicit):
                guard raycastSettings.snippetsEnabled else {
                    guard explicit else { return nil }
                    guard await waitForFinal(rev, gen), current(rev, gen) else { return "Cancelled" }
                    showReply("Snippets are turned off in Settings → Integrations.")
                    trace?.ending = "failed"
                    return "Unavailable"
                }
                guard await waitForFinal(rev, gen), current(rev, gen) else { return "Cancelled" }
                // Bind destination before async lookup so focus changes stop insertion cleanly.
                let preTarget = inputState()
                var candidates = raycastSettings.library.snippets
                if raycastSettings.catalog.supports(.snippets),
                   case .success(let ep) = KumoroRaycastValidation.validateLoopbackEndpoint(raycastSettings.endpoint),
                   let token = raycastSettings.loadToken() {
                    if let remote = try? await raycastProvider.readSnippets(query: query, catalog: raycastSettings.catalog, endpoint: ep, token: token) {
                        guard current(rev, gen) else { return "Cancelled" }
                        candidates += remote
                    }
                }
                if case .insertSnippet(let title, let body, let src) = KumoroRaycastRouter.routeSnippets(query: query, candidates: candidates, originalGoal: text, explicit: explicit) {
                    return await executeRaycastSnippet(title: title, text: body, source: src, boundTarget: preTarget, scope: scope, rev: rev, gen: gen, started: started)
                }
                route = KumoroRaycastRouter.routeSnippets(query: query, candidates: candidates, originalGoal: text, explicit: explicit)
            }
        }

        switch route {
        case .unhandled:
            return nil
        case .needsChoice(let question, let pending):
            pendingRaycastChoice = pending
            showReply(question)
            trace?.ending = "asked"
            return "Asked"
        case .blocked(let why):
            fail(why)
            return "Blocked"
        case .unavailable(let why):
            showReply(why)
            trace?.ending = "failed"
            return "Unavailable"
        case .openQuicklink(let title, let url, _):
            guard permission != .observeOnly, !startCapture || !ScreenPrivacy.paused else {
                fail("Opening Quicklinks is off in watch-only mode or in a private app.")
                return "Blocked"
            }
            guard case .success(let safeURL) = KumoroRaycastValidation.validateQuicklinkURL(url.absoluteString, approvedHosts: approvedHosts) else {
                fail("Quicklink URL failed validation.")
                return "Blocked"
            }
            if permission == .askEveryTime {
                let prompt = KumoroApproval(step: .openURL(safeURL.absoluteString), reason: "Open Quicklink “\(title)”?", label: safeURL.host ?? safeURL.absoluteString)
                guard await waitForApproval(prompt), current(rev, gen) else { return "Declined" }
            }
            guard current(rev, gen), permission != .observeOnly, !startCapture || !ScreenPrivacy.paused else { return "Blocked" }
            phase = .working
            trace?.local += 1
            trace?.firstAction = clock()
            let opened = await raycastOpenURL(safeURL)
            guard current(rev, gen) else { return "Cancelled" }
            guard opened else {
                fail("Couldn’t open \(title).")
                return "Failed"
            }
            verifiedNow()
            showReply("\(title) is open.")
            note(.result, "Opened Quicklink · \(Int((clock() - started) * 1000)) ms")
            return "Verified"
        case .insertSnippet(let title, let body, let src):
            return await executeRaycastSnippet(title: title, text: body, source: src, boundTarget: inputState(), scope: scope, rev: rev, gen: gen, started: started)
        }
    }

    private func executeRaycastSnippet(
        title: String,
        text: String,
        source: KumoroRaycastSource,
        boundTarget: KumoroInputState,
        scope: KumoroScope,
        rev: Int,
        gen: Int,
        started: TimeInterval
    ) async -> String {
        guard permission != .observeOnly, !startCapture || !ScreenPrivacy.paused else {
            fail("Inserting snippets is off in watch-only mode or in a private app.")
            return "Blocked"
        }
        guard !boundTarget.blocked, boundTarget.pid != nil, boundTarget.focus != 0,
              ["AXTextArea", "AXTextField", "AXComboBox"].contains(boundTarget.focusRole),
              !KumoroInputGuard.isFindField(role: boundTarget.focusRole, label: boundTarget.focusLabel) else {
            fail("Focus an editable draft field before inserting a snippet.")
            return "Blocked"
        }
        if case .window(let wid, _, _) = scope, boundTarget.window != wid {
            fail("The focused field is outside the shared window.")
            return "Blocked"
        }
        let prompt = KumoroApproval(
            step: nil,
            reason: "Insert snippet “\(title)” into \(boundTarget.app) without sending?",
            label: boundTarget.focusLabel.isEmpty ? boundTarget.app : boundTarget.focusLabel
        )
        guard await waitForApproval(prompt), current(rev, gen) else { return "Declined" }
        // Policy twice: re-verify target hasn't drifted while awaiting lookup or approval.
        guard current(rev, gen), permission != .observeOnly, !startCapture || !ScreenPrivacy.paused,
              boundTarget == inputState() else {
            fail("The destination changed before inserting “\(title)”. Nothing was typed.")
            return "Blocked"
        }
        guard case .success(let cleanText) = KumoroRaycastValidation.validateSnippetText(text) else {
            fail("Snippet “\(title)” failed safety validation.")
            return "Blocked"
        }
        phase = .working
        trace?.local += 1
        trace?.firstAction = clock()
        let look = KumoroLook(
            viewport: KumoroViewport(frame: .init(x: 0, y: 0, width: 1, height: 1), pictureSize: .init(width: 1, height: 1)),
            elements: [], jpeg: nil, app: boundTarget.app, window: "", url: nil
        )
        do {
            _ = try await actor.run(.type(nil, text: cleanText, replace: false), look: look, speed: Double(mouseSpeed))
            guard current(rev, gen) else { return "Cancelled" }
            verifiedNow()
            showReply("Inserted your \(title).")
            // Never record raw snippet contents in logs or recents.
            note(.result, "Inserted \(source == .raycastMCP ? "Raycast" : "local") snippet · \(Int((clock() - started) * 1000)) ms")
            return "Verified"
        } catch {
            if current(rev, gen) { fail("Couldn’t verify insertion of \(title).") }
            return "Failed"
        }
    }

    func saveFieldRoutine() {
        guard let label = routineOffer, !offerLayout.isEmpty else { return }
        if case .success = routines.save(name: label, steps: ["Set \(label) to {{value}} without submitting"],
                                          parameters: ["value"], layoutSignature: offerLayout) {
            routineOffer = nil
        }
    }

    func removeRoutine(_ id: UUID) { routines.delete(id: id) }

    func runRoutine(_ routine: KumoroRepeatableRoutine, value: String) {
        guard isActive, phase == .ready || phase == .listening, work == nil, !isComposerOwned,
              !ScreenPrivacy.paused, receiptCheck == nil, permission != .observeOnly, mode.acts,
              routines.routines.contains(routine), case .success(let lines) = routine.preview(with: ["value": value]),
              let text = lines.first, let edit = KumoroFieldCommand.parse(text), edit.label == routine.name,
              edit.value == value else { lastError = "Review the routine and enter a non-sensitive value."; return }
        pendingRoutine = ReviewedEdit(command: edit, expectedLayout: routine.layoutSignature, target: nil, receiptID: nil)
        begin(text)
    }

    var batchEditsEnabled = UserDefaults.standard.bool(forKey: "kumoro.batchEdits") {
        didSet { if persistsMode { UserDefaults.standard.set(batchEditsEnabled, forKey: "kumoro.batchEdits") } }
    }
    private(set) var batchProgress: (filled: Int, total: Int, submitted: Bool)?

    private func editFields(_ edits: [KumoroFieldCommand], scope: KumoroScope, rev: Int, gen: Int) async -> String {
        guard await waitForFinal(rev, gen), current(rev, gen), let target = keyboardTarget(scope),
              let original = anchorNow(), original.window == target.window else { return "Cancelled" }
        let all = await KumoroFieldCommand.resolveAll(labels: edits.map(\.label),
            roles: KumoroAccess.fieldRoles.union(["AXSecureTextField"]), pid: target.pid)
        func bound() -> Bool {
            current(rev, gen) && keyboardTarget(scope) == target &&
                original.drift(to: anchorNow(), strict: true) == nil && !ScreenPrivacy.paused
        }
        guard bound() else { return "Cancelled" }
        var handles: [AXHandle] = []
        for edit in edits {
            guard case .unique(let handle) = all[edit.label.lowercased()], handle.role != "AXSecureTextField",
                  KumoroAccess.fieldRoles.contains(handle.role) else {
                showReply("Which editable field should I use for \(edit.label)?")
                trace?.ending = "asked"
                return "Asked"
            }
            handles.append(handle)
        }
        let page = KumoroTransferCommand.pageIdentity(handles[0])
        guard handles.allSatisfy({ $0.web == handles[0].web && (!$0.web ||
            (page != nil && KumoroTransferCommand.pageIdentity($0) == page)) }) else { return "Blocked" }
        guard handles.allSatisfy({ KumoroAccess.check($0) == nil }) else { return "Blocked" }
        let initial = handles.map { ScreenControls.rawValue($0.element) }
        for (i, edit) in edits.enumerated() {
            guard bound(), initial[i] != nil, KumoroAccess.check(handles[i]) == nil,
                  ScreenControls.rawValue(handles[i].element) == initial[i],
                  let result = await localField(edit, scope: scope, rev: rev, gen: gen, preflight: handles[i]),
                  result == "Verified", bound() else {
                guard current(rev, gen) else { return "Cancelled" }
                trace?.verified = false
                trace?.verifiedAt = nil
                batchProgress = (i, edits.count, false)
                fail("Verified \(i) of \(edits.count) edits. Check the form before continuing. No submit was requested.")
                return "Blocked"
            }
        }
        guard bound(), zip(handles, edits).allSatisfy({ handle, edit in
            KumoroAccess.check(handle) == nil && ScreenControls.rawValue(handle.element) == edit.value && (!handle.web || KumoroTransferCommand.pageIdentity(handle) == page)
        }) else {
            trace?.verified = false
            trace?.verifiedAt = nil
            fail("The form changed during verification. Check the fields manually.")
            return "Blocked"
        }
        verifiedNow()
        showReply("Verified \(edits.count) fields. Nothing submitted.")
        return "Verified"
    }

    private func localField(_ command: KumoroFieldCommand, scope: KumoroScope, rev: Int, gen: Int, reviewed: ReviewedEdit? = nil, preflight: AXHandle? = nil) async -> String? {
        guard startCapture, KumoroAccess.enabled, let target = keyboardTarget(scope) else { return nil }
        guard await waitForFinal(rev, gen), current(rev, gen), keyboardTarget(scope) == target else { return "Cancelled" }
        var resolution: KumoroFieldCommand.Resolution
        if let preflight { resolution = .unique(preflight) }
        else { resolution = await KumoroFieldCommand.resolve(command, pid: target.pid) }
        if case .unavailable = resolution, ScreenControls.isChromiumBundle(target.bundle) {
            // If the newly enabled browser tree becomes ready early, avoid the full settle delay.
            let delays = compactContext ? [35, 115] : [150]
            for delay in delays {
                do { try await Task.sleep(for: .milliseconds(delay)) } catch { return "Cancelled" }
                guard current(rev, gen), keyboardTarget(scope) == target else { return "Cancelled" }
                trace?.retries += 1
                resolution = await KumoroFieldCommand.resolve(command, pid: target.pid)
                if case .unavailable = resolution { continue }
                break
            }
        }
        guard current(rev, gen), keyboardTarget(scope) == target else { return "Cancelled" }
        let handle: AXHandle
        switch resolution {
        case .ambiguous:
            showReply("Which \(command.label) field should I edit?")
            trace?.ending = "asked"
            return "Asked"
        case .unavailable: return nil
        case .unique(let found): handle = found
        }
        if trace?.captureAxAt == nil { trace?.captureAxAt = clock() }
        let layout = "\(target.bundle)|\(target.window)|\(handle.role)|\(handle.frame)|\(command.label)"
        let page = KumoroTransferCommand.pageIdentity(handle)
        let original = anchorNow()
        guard !handle.web || page != nil else { return nil }
        if let requested = reviewed?.target, requested != target { return "Blocked" }
        if let expected = reviewed?.expectedLayout, expected != layout {
            fail("The form layout changed. Select the field again."); return "Blocked"
        }
        let step = KumoroStep.type(nil, text: command.value, replace: true)
        let context = KumoroGate.Context(label: command.label, role: handle.role, app: target.app)
        let verdict = KumoroGate.check(step, context, permission: permission)
        switch verdict {
        case .block(let why): fail(why); return "Blocked"
        case .pause(let why):
            guard await waitForApproval(.init(step: step, reason: why, label: command.label)), current(rev, gen) else { return "Declined" }
            guard case .unique(let fresh) = await KumoroFieldCommand.resolve(command, pid: target.pid), fresh == handle else {
                fail("The field changed during approval."); return "Blocked"
            }
        case .allow:
            if reviewed != nil {
                guard await waitForApproval(.init(step: step, reason: "Set \(command.label) in \(target.app) without submitting?",
                                                  label: command.label)), current(rev, gen) else { return "Declined" }
            }

        }
        var dispatched = false
        func stillBound() -> Bool {
            current(rev, gen) && keyboardTarget(scope) == target && !ScreenPrivacy.paused &&
                !composerState.isOwned && !takeoverFrozen &&
                original?.window == target.window && KumoroAnchor.sameEdit(original, now: anchorNow(), dispatched: dispatched) &&
                (!handle.web || KumoroTransferCommand.pageIdentity(handle) == page) &&
                KumoroGate.check(step, context, permission: permission) == verdict
        }
        if reviewed != nil {
            guard case .unique(let fresh) = await KumoroFieldCommand.resolve(command, pid: target.pid),
                  fresh == handle else { return "Blocked" }
        }
        guard stillBound() else { return "Cancelled" }
        phase = .working
        let applying = clock()
        if trace?.targetReadyAt == nil { trace?.targetReadyAt = applying }
        switch await KumoroAccess.replaceField(command.value, in: handle, stillBound: stillBound, didDispatch: {
            dispatched = true
            self.trace?.local += 1
            if self.trace?.firstAction == nil { self.trace?.firstAction = self.clock() }
            self.stepCount += 1
            KumoroInputTiming.current?.post()
            self.capture.invalidate()
        }) {
        case .done:
            guard current(rev, gen) else { return "Cancelled" }
            let applied = clock()
            trace?.recordSpan(start: applying, end: applied)
            trace?.applyAt = applied
            if preflight != nil { return "Verified" }
            verifiedNow()
            routines.recordVerifiedRun(key: layout)
            if routines.shouldOfferSave(key: layout), !routines.routines.contains(where: { $0.layoutSignature == layout }),
               !KumoroGate.secretWords.contains(where: { command.label.lowercased().contains($0) }) {
                routineOffer = command.label
                offerLayout = layout
            }
            showReply("\(command.label) is set.")
            return "Verified"
        case .skipped: return nil
        case .stopped(let why):
            if current(rev, gen) { trace?.failed += 1; fail(why) }
            return "Blocked"
        }
    }

    private func localSpotlight(_ command: KumoroSpotlightQuery, scope: KumoroScope, rev: Int, gen: Int) async -> String? {
        guard startCapture, Self.isDisplay(scope) else { return nil }
        guard await waitForFinal(rev, gen), current(rev, gen) else { return "Cancelled" }
        guard permission != .observeOnly, !ScreenPrivacy.paused, AXIsProcessTrusted() else {
            fail("I need permission and Accessibility access to open Spotlight.")
            return "Blocked"
        }
        let openStep = KumoroStep.key("cmd+space")
        let typeStep = KumoroStep.type(nil, text: command.query, replace: false)
        let ctx = KumoroGate.Context(label: "Spotlight", app: "Spotlight")
        guard KumoroGate.check(openStep, ctx, permission: permission) == .allow,
              KumoroGate.check(typeStep, ctx, permission: permission) == .allow else {
            return nil
        }
        phase = .working
        trace?.local += 1
        trace?.firstAction = clock()
        stepCount += 1
        KumoroInputTiming.current?.post()
        note(.step, "Spotlight: " + command.query)
        await KumoroExecutor.leaveKumoro()
        let driver = ScreenDriver()
        do {
            guard current(rev, gen), permission != .observeOnly, !ScreenPrivacy.paused else { return "Cancelled" }
            try await driver.key("cmd+space")
            var owner: KumoroInputState?
            for _ in 0..<20 {
                guard current(rev, gen), permission == .pauseOnRisk, !ScreenPrivacy.paused else { return "Cancelled" }
                let state = inputState()
                if let pid = state.pid, !state.blocked, state.focus != 0,
                   ["AXSearchField", "AXTextField", "AXComboBox"].contains(state.focusRole),
                   NSRunningApplication(processIdentifier: pid)?.bundleIdentifier?.lowercased() == "com.apple.spotlight" {
                    owner = state
                    break
                }
                try await Task.sleep(for: .milliseconds(30))
            }
            guard let owner, let pid = owner.pid, !KumoroProof.secureFocus(pid: pid) else {
                fail("Spotlight did not take keyboard focus. No query was typed."); return "Blocked"
            }
            func ownsSearch() -> Bool {
                current(rev, gen) && permission == .pauseOnRisk && !ScreenPrivacy.paused &&
                    !composerState.isOwned && !takeoverFrozen && inputState() == owner
            }
            let eventSource = CGEventSource(stateID: .hidSystemState)
            for character in command.query {
                guard ownsSearch() else { return "Cancelled" }
                await KumoroExecutor.send(character, src: eventSource, delivery: .system)
            }
            capture.invalidate()
            for _ in 0..<10 {
                guard ownsSearch() else { return "Cancelled" }
                if KumoroProof.focusedText(pid: pid) == command.query { break }
                try await Task.sleep(for: .milliseconds(30))
            }
            guard ownsSearch(), KumoroProof.focusedText(pid: pid) == command.query else {
                fail("Check the Spotlight query. I couldn’t verify it."); return "Blocked"
            }
            verifiedNow()
            showReply("Searching Spotlight for “\(command.query)”.")
            return "Searched Spotlight"
        } catch {
            if current(rev, gen) { trace?.failed += 1; fail(error.localizedDescription) }
            return "Blocked"
        }
    }

    private func tryLocal(_ text: String, scope: KumoroScope, rev: Int, gen: Int, started: TimeInterval) async -> String? {
        // The generic macOS screenshot shortcut saves an unrelated full display and loses the image handle.
        if KumoroScreenshot.requestsCapture(text) || KumoroDesktop.mentionsDisplay(text) { return nil }
        if let toggle = KumoroToggleCommand.parse(text), let result = await localToggle(toggle, scope: scope, rev: rev, gen: gen) {
            return result
        }
        if let filter = KumoroFilterCommand.parse(text), let result = await localFilter(filter, scope: scope, rev: rev, gen: gen) {
            return result
        }
        switch KumoroTransferCommand.parseWithReason(text) {
        case .success(let transfer):
            if let result = await localTransfer(transfer, scope: scope, rev: rev, gen: gen) {
                return result
            }
        case .failure(let reason):
            if reason != .notTransferPhrase { trace?.routingRejection = reason.rawValue }
            if startCapture, Self.isDisplay(scope), text.localizedCaseInsensitiveContains("from TextEdit"),
               let source = keyboardTarget(scope), source.bundle == "com.apple.TextEdit",
               let doc = KumoroNoteCommand.document(pid: source.pid) {
                let context = KumoroTransferContext(openTextEditFiles: [doc.lastPathComponent])
                switch KumoroTransferCommand.resolveParaphrase(text, context: context) {
                case .resolved(let command):
                    if command.button == nil && text.lowercased().hasPrefix("send ") {
                        showReply("Should I just fill the field, or also press a specific button?")
                        trace?.ending = "asked"
                        return "Asked"
                    }
                    if let result = await localTransfer(command, scope: scope, rev: rev, gen: gen) { return result }
                case .ask(let question, _):
                    showReply(question)
                    trace?.ending = "asked"
                    return "Asked"
                case .declined(.secretFieldOrValue):
                    fail("Enter sensitive information yourself."); return "Blocked"
                case .declined: break
                }
            }
        }
        if let note = KumoroNoteCommand.parse(text), let result = await localNote(note, scope: scope, rev: rev, gen: gen) {
            return result
        }
        if KumoroProgressSummary.isRequest(text) {
            showReply(progressSummary())
            return "Verified"
        }
        if let question = KumoroClarification.question(for: text) {
            showReply(question)
            trace?.ending = "asked"
            return "Asked"
        }
        if KumoroBrowserTabs.isRequest(text) {
            let tabs = KumoroBrowserTabs.readChromeTabs()
            if !tabs.isEmpty {
                phase = .working
                trace?.local += 1
                trace?.firstAction = clock()
                verifiedNow()
                showReply(KumoroBrowserTabs.formatSummary(tabs))
                return "Verified"
            }
        }
        if KumoroFileAudit.isFolderAuditRequest(text),
           let auditFolder = KumoroFileAudit.parseFolderRequest(text) ?? KumoroFinderCommand.directory(),
           let result = await localFileAudit(auditFolder, rev: rev, gen: gen) {
            return result
        }
        // Siri-style everyday commands: answered or prepared on this Mac, no model call.
        if let command = KumoroAssistantCommand.parse(text) {
            guard await waitForFinal(rev, gen), current(rev, gen) else { return "Cancelled" }
            if command.changesComputer, permission == .observeOnly || ScreenPrivacy.paused {
                fail("That changes your Mac, and Kumoro is in watch-only mode or paused for privacy.")
                return "Blocked"
            }
            phase = .working
            trace?.local += 1
            trace?.firstAction = clock()
            let answer = await assistantRunner(command)
            guard current(rev, gen) else { return "Cancelled" }
            verifiedNow()
            showReply(answer)
            return "Verified"
        }
        // Timers: set or cancel locally, no model or permission needed.
        if KumoroTimerCenter.isCancelRequest(text) {
            guard await waitForFinal(rev, gen), current(rev, gen) else { return "Cancelled" }
            let n = KumoroTimerCenter.shared.cancelAll()
            verifiedNow()
            showReply(n == 0 ? "No timers are running." : "Cancelled \(n) timer\(n == 1 ? "" : "s").")
            return "Verified"
        }
        if let timer = AppState.parseTimer(text) {
            guard await waitForFinal(rev, gen), current(rev, gen) else { return "Cancelled" }
            phase = .working
            trace?.local += 1
            trace?.firstAction = clock()
            let item = KumoroTimerCenter.shared.add(seconds: timer.seconds, message: timer.message)
            verifiedNow()
            let at = item.fireAt.formatted(date: .omitted, time: .shortened)
            showReply("Timer set for \(AppState.spokenDuration(timer.seconds)) (rings at \(at)). Keep Kumoro running; say “cancel timer” to stop it.")
            return "Verified"
        }
        if let search = KumoroWebSearchCommand.parse(text), let result = await localWebSearch(search, scope: scope, rev: rev, gen: gen) {
            return result
        }
        if let calculation = KumoroCalculatorCommand.parse(text), let result = await localCalculator(calculation, scope: scope, rev: rev, gen: gen) {
            return result
        }
        if let finder = KumoroFinderCommand.parse(text), let result = await localFinder(finder, scope: scope, rev: rev, gen: gen) {
            return result
        }
        if batchEditsEnabled, startCapture, KumoroAccess.enabled, let edits = KumoroFieldBatch.assignments(text) {
            return await editFields(edits, scope: scope, rev: rev, gen: gen)
        }
        if let field = KumoroFieldCommand.parse(text), let result = await localField(field, scope: scope, rev: rev, gen: gen) {
            return result
        }
        if let spotlight = KumoroSpotlightQuery.parse(text), let result = await localSpotlight(spotlight, scope: scope, rev: rev, gen: gen) {
            return result
        }
        if let request = KumoroScrollRequest.parse(text) {
            return await scrollLocally(request, scope: scope, rev: rev, gen: gen)
        }
        if text.lowercased().hasPrefix("run "), let workflow = KumoroWorkflow.match(text, saved: savedFunctions()) {
            guard await waitForFinal(rev, gen) else { return "Cancelled" }
            guard workflow != .unavailable else { fail(workflow.prompt); return "Unavailable" }
            guard permission != .observeOnly, !startCapture || !ScreenPrivacy.paused else {
                fail("Workflows are off in watch-only mode or in a private app.")
                return "Blocked"
            }
            let prompt = KumoroApproval(step: nil, reason: workflow.prompt, label: workflow.preview)
            guard await waitForApproval(prompt), current(rev, gen) else { return "Declined" }
            guard permission != .observeOnly, !startCapture || !ScreenPrivacy.paused else { return "Blocked" }
            phase = .working
            stepCount += 1
            note(.step, "Local workflow")
            do {
                let output = try await workflow.run()
                guard current(rev, gen) else { return "Cancelled" }
                replyAsCaptions = false
                reply = output
                addBubble(output)
                note(.result, "Workflow finished · \(Int((clock() - started) * 1000)) ms including approval")
                return "Workflow finished"
            } catch {
                if current(rev, gen) { fail(error.localizedDescription) }
                return "Failed"
            }
        }
        if let command = KumoroCommand.match(text) {
            guard await waitForFinal(rev, gen) else { return "Cancelled" }
            guard !command.needsFolder else {
                fail("Choose a project folder to run \(command.rawValue).")
                return "Needs a project"
            }
            guard permission != .observeOnly, !startCapture || !ScreenPrivacy.paused else {
                fail("Local commands are unavailable while watching only or in a private app.")
                return "Blocked"
            }
            if permission == .askEveryTime {
                let request = KumoroApproval(step: nil, reason: "Run this local query?", label: command.rawValue)
                guard await waitForApproval(request), current(rev, gen) else { return "Declined" }
            }
            guard permission != .observeOnly, !startCapture || !ScreenPrivacy.paused else { return "Blocked" }
            phase = .working
            stepCount += 1
            note(.step, "Local · " + command.rawValue)
            do {
                let output = try await command.run(in: nil)
                guard current(rev, gen) else { return "Cancelled" }
                showReply(output)
                note(.result, "Local · \(Int((clock() - started) * 1000)) ms")
                return "Local query"
            } catch {
                if current(rev, gen) { fail(error.localizedDescription) }
                return "Failed"
            }
        }

        if raycastSettings.enabled, let result = await localRaycast(text, scope: scope, rev: rev, gen: gen, started: started) {
            return result
        }

        let application = startCapture && (followWindow || Self.isDisplay(scope)) && text.count <= 80
            ? KumoroShortcuts.resolveApplication(text) : .unmatched
        if case .ambiguous(let choices) = application {
            guard await waitForFinal(rev, gen), current(rev, gen) else { return "Cancelled" }
            showReply("Which application? " + choices.map(\.path).joined(separator: " or "))
            trace?.ending = "asked"
            return "Asked"
        }
        if case .missingRunningApp = application {
            guard await waitForFinal(rev, gen), current(rev, gen) else { return "Cancelled" }
            fail("That application is not running.")
            return "Blocked"
        }
        if case .unique(let url, let switchOnly) = application {
            guard await waitForFinal(rev, gen) else { return "Cancelled" }
            let app = url.deletingPathExtension().lastPathComponent
            guard let id = Bundle(url: url)?.bundleIdentifier, id != Bundle.main.bundleIdentifier,
                  !ScreenPrivacy.paused, !ScreenPrivacy.blocked(id: id, name: app, extra: ScreenPrivacy.exclusions) else {
                fail("Kumoro can’t open this app.")
                return "Blocked"
            }
            let verdict = KumoroGate.check(.open(app), .init(app: app), permission: permission)
            switch verdict {
            case .block(let why): fail(why); return "Blocked"
            case .pause(let why):
                guard await waitForApproval(.init(step: .open(app), reason: why, label: "Open " + app)),
                      current(rev, gen) else { return "Declined" }
            case .allow: break
            }
            guard current(rev, gen), permission != .observeOnly, !ScreenPrivacy.paused,
                  KumoroGate.check(.open(app), .init(app: app), permission: permission) == verdict,
                  KumoroShortcuts.resolveApplication(text) == application,
                  !ScreenPrivacy.blocked(id: id, name: app, extra: ScreenPrivacy.exclusions) else { return "Blocked" }
            phase = .working
            stepCount += 1
            note(.step, "Open " + app)
            do {
                let config = NSWorkspace.OpenConfiguration()
                config.activates = true
                let opened: NSRunningApplication
                if switchOnly {
                    guard let running = NSWorkspace.shared.runningApplications.first(where: {
                        $0.bundleURL?.standardizedFileURL.resolvingSymlinksInPath() == url
                    }) else { fail("That application stopped running."); return "Blocked" }
                    opened = running
                    if !KumoroFront.isFront(running) {
                        trace?.local += 1
                        trace?.firstAction = clock()
                        KumoroInputTiming.current?.post()
                    }
                } else {
                    trace?.local += 1
                    trace?.firstAction = clock()
                    KumoroInputTiming.current?.post()
                    opened = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
                }
                guard current(rev, gen) else { return "Cancelled" }
                // Opening isn't the same as being in front (another app can keep the focus): make sure, or say so.
                guard await KumoroFront.bring(opened, openIfNeeded: !switchOnly) else {
                    fail("\(app) opened but stayed behind \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "another app").")
                    return "Behind"
                }
                guard current(rev, gen) else { return "Cancelled" }
                if followWindow {
                    for _ in 0..<15 {
                        if let a = anchorNow(), a.pid == opened.processIdentifier, let id = a.window {
                            let next = KumoroScope.window(id, app: a.app, title: a.title)
                            self.scope = next
                            menuCache = nil
                            try? await capture.start(next)
                            break
                        }
                        try await Task.sleep(for: .milliseconds(60))
                    }
                    guard current(rev, gen), case .window(let id, _, _) = self.scope,
                          let now = anchorNow(), now.pid == opened.processIdentifier, now.window == id else {
                        if current(rev, gen) { fail("I couldn’t confirm the new window.") }
                        return "Blocked"
                    }
                }
                if switchOnly, keyboardTarget(self.scope ?? scope)?.pid != opened.processIdentifier {
                    fail("I couldn’t confirm the existing window.")
                    return "Blocked"
                }
                verifiedNow()
                note(.result, "\(app) · \(Int((clock() - started) * 1000)) ms")
                return "Opened " + app
            } catch {
                if current(rev, gen) { fail(error.localizedDescription) }
                return "Failed"
            }
        }
        guard text.count <= 110, let target = keyboardTarget(scope) else { return nil }
        let defaults = KumoroShortcuts.match(text, app: target.app, id: target.bundle)
        var keys = defaults
        if let name = KumoroMenu.name(for: text, target: target), KumoroMenu.direct.contains(name) {
            let live = await menu(for: target)
            guard current(rev, gen), keyboardTarget(scope) == target else { return "Cancelled" }
            if live.unavailable(name) {
                guard await waitForFinal(rev, gen), current(rev, gen) else { return "Cancelled" }
                fail("The menu in \(target.app) shows this command as disabled or ambiguous. No keys sent.")
                return "Shortcut unavailable"
            }
            if let actual = live.bindings[name] { keys = actual }
        }
        guard let keys else { return nil }
        guard await waitForFinal(rev, gen) else { return "Cancelled" }
        guard keyboardTarget(scope) == target else {
            fail("The active window changed. Ask again in the intended app.")
            return "Focus changed"
        }
        phase = .working
        let look = KumoroLook(viewport: .init(frame: .zero, pictureSize: .zero), elements: [], jpeg: nil,
                               app: target.app, window: "", url: nil, keyboardTarget: target)
        let command = KumoroMenu.name(for: text, target: target) ?? KumoroShortcuts.request(text, app: target.app)
        let expect = KumoroEvidence.expectation(for: command)
        let reuseProof = expect == KumoroProof.expectation(keys: keys)
        let before = startCapture && !reuseProof ? KumoroEvidence.read(pid: target.pid, app: target.app) : nil
        var fileCopy: Int?
        var destination: KumoroAnchor?
        if startCapture, target.bundle.lowercased() == "com.apple.finder", keys == "cmd+opt+v" {
            let board = NSPasteboard.general
            guard let anchor = anchorNow(), anchor.window == target.window, anchor.pid == target.pid,
                  board.pasteboardItems?.count == 1, board.availableType(from: [.fileURL]) != nil else {
                fail("Copy one file in Finder first, then say “move file here” in its destination folder.")
                return "Missing file"
            }
            destination = anchor
            fileCopy = board.changeCount
        }
        actingLocally = true
        defer { actingLocally = false }
        switch await gateAndPerform(.key(keys), look, rev: rev, gen: gen, beforeInput: { [self] in
            guard let fileCopy, let destination else { return true }
            return NSPasteboard.general.changeCount == fileCopy && destination.drift(to: anchorNow(), strict: true) == nil
        }) {
        case .stale: return "Cancelled"
        case .declined: return "Declined"
        case .stopped(let reason):
            if current(rev, gen) { fail(reason) }
            return "Stopped"
        case .ran(let evidence):
            guard current(rev, gen) else { return "Cancelled" }
            var proof = ""
            if reuseProof, let evidence, let range = evidence.range(of: " · confirmed:") {
                proof = String(evidence[range.lowerBound...])
                verifiedNow()
            } else if let before {
                // Visible evidence instead of a fixed pause. Formatting and view changes may not show here.
                if let after = await KumoroEvidence.wait(for: expect, pid: target.pid, app: target.app, before: before) {
                    proof = " · confirmed: " + KumoroEvidence.describe(expect, after: after)
                    verifiedNow()
                } else {
                    proof = " · sent, no change visible to Accessibility"
                }
                guard current(rev, gen) else { return "Cancelled" }
            }
            if proof.isEmpty, startCapture { proof = " · sent, no change confirmed" }
            let result = "\(target.app) · \(keys) · \(Int((clock() - started) * 1000)) ms" + proof
            note(.result, result)
            return "Pressed " + keys
        }
    }

    /// A switch requested by app, display, or window title uses the same gate as opening an app.
    private func focusWindow(_ target: KumoroDesktop.Window, rev: Int, gen: Int) async -> Bool {
        guard await waitForFinal(rev, gen), current(rev, gen), !ScreenPrivacy.paused else { return false }
        let step = KumoroStep.open(target.app)
        let context = KumoroGate.Context(app: target.app)
        let verdict = KumoroGate.check(step, context, permission: permission)
        switch verdict {
        case .block(let reason): fail(reason); return false
        case .pause(let reason):
            guard await waitForApproval(.init(step: step, reason: reason, label: "Focus " + target.app)) else { return false }
        case .allow: break
        }
        guard current(rev, gen), !ScreenPrivacy.paused,
              KumoroGate.check(step, context, permission: permission) == verdict else { return false }
        phase = .working
        guard await raiseWindow(target), current(rev, gen) else {
            if current(rev, gen) { fail("I couldn’t confirm the requested \(target.app) window.") }
            return false
        }
        if followWindow, case .window = scope {
            let next = KumoroScope.window(target.id, app: target.app, title: target.title)
            self.scope = next
            if startCapture {
                do { try await capture.start(next) } catch {
                    if current(rev, gen) { fail(error.localizedDescription) }
                    return false
                }
            }
        }
        guard current(rev, gen) else { return false }
        capture.invalidate()
        menuCache = nil
        note(.step, "Focused " + target.app)
        trace?.local += 1
        if startCapture { KumoroControlController.current?.follow(target.display) }
        return true
    }

    /// A new request is about the screen the pointer is on: bring its front window forward and watch that screen.
    /// Naming a screen ("on the left monitor") wins, and so does a session that shares only one window.
    private func goToPointerScreen(_ goal: String, rev: Int, gen: Int) async {
        guard permission != .observeOnly, let scope, case .display = scope, !KumoroDesktop.mentionsDisplay(goal),
              let desktop = desktopSnapshot?() ?? (startCapture ? KumoroDesktop.read() : nil),
              let target = desktop.window(under: pointerDisplay()),
              await waitForFinal(rev, gen), current(rev, gen), await raiseWindow(target), current(rev, gen) else { return }
        note(.step, "Focused " + target.app)
        capture.invalidate()
        menuCache = nil
        // A picture taken for this task belongs to the old screen, so keep that one while it's still waiting to be used.
        guard startCapture, screenshot == nil, scope != .display(target.display) else { return }
        self.scope = .display(target.display)
        try? await capture.start(.display(target.display))   // without the live view it looks before each step instead
    }

    private func run(goal: String, steer: String?, revision rev: Int, generation gen: Int, fresh: Bool, started: TimeInterval, reviewed: ReviewedEdit? = nil) async {
        if steer == nil, reviewed == nil { await goToPointerScreen(goal, rev: rev, gen: gen) }
        guard current(rev, gen), let scope else { return }
        var outcome = "Done"
        waitBaseline = nil
        var newTrace = KumoroMetrics.Trace(started: started, calls: callsThisSession)
        newTrace.runID = String(UUID().uuidString.prefix(12))
        newTrace.revision = rev
        newTrace.uiAckAt = clock()
        newTrace.providerCalls = 0
        trace = newTrace
        if steer == nil { capture.numbering = KumoroNumbering() }   // a correction is still the same task
        actor.cancelProofBatch()
        actor.didDispatch = { [weak self] in
            guard let self, self.startCapture, self.current(rev, gen) else { return }
            if self.trace?.firstDispatchAt == nil { self.trace?.firstDispatchAt = self.clock() }
            if self.speechTiming != nil, self.speechTiming?.dispatchMs == nil {
                let ms = self.speechMs
                self.speechTiming?.dispatched(ms)
            }
            self.capture.invalidate()
        }
        defer {
            // Nothing stays held once the task is over: done, asked, failed or stopped.
            if rev == revision, gen == generation { actor.releaseHeld() }
            if rev == revision, gen == generation, var t = trace {
                if speechRevision == rev {
                    let reason = lastError != nil || t.failed > 0 ? "failed" : outcome == "Declined" ? "declined" :
                        outcome == "Blocked" ? "blocked" : t.verified ? "verified" : t.ending == "asked" ? "asked" : "unverified"
                    finishSpeechTiming(reason)
                }
                trace = nil
                t.outcome = outcome
                t.providerCalls = max(0, callsThisSession - t.calls)
                if t.ending != "asked" && (lastError != nil || ["Cancelled", "Blocked", "Declined", "Stopped", "Call limit"].contains(outcome)) {
                    t.ending = "failed"
                }
                t.ended = clock()
                lastTrace = t
                if startCapture {
                    // Numbers and call reasons only: enough to see where a real task's time went.
                    let line = t.timeline()
                    let why = t.timing.compactMap(\.reason).joined(separator: ",")
                    Log.app.notice("kumoro timing: ack \(line.uiAckMs ?? -1) screen \(line.captureAxMs ?? -1) output \(line.firstProviderOutputMs ?? -1) dispatch \(line.firstDispatchMs ?? -1) verified \(t.verifiedAt.map { Int(($0 - t.started) * 1000) } ?? -1) end \(t.ended.map { Int(($0 - t.started) * 1000) } ?? -1) ms, model \(t.modelMs) look \(t.lookMs) steps \(t.stepMs) ms, calls [\(why, privacy: .public)]")
                }
                metrics.record(t, calls: callsThisSession, now: clock())
                if startCapture {
                    metrics.save()
                    // The only place a task's end is heard. A stopped or steered run never gets here, so it's once per task.
                    if !AppState.shared.isQuiet {
                        KumoroFinishCue.sound(for: t, failed: lastError != nil, speaking: isSpeaking, reply: reply)?.play()
                    }
                }
            }
            if rev == revision, gen == generation, phase != .off, phase != .paused {
                work = nil
                phase = voiceOn ? .listening : .ready
                if !heardDuringTask.isEmpty {
                    // Said over the task as it finished: judged on its own, as speech heard without the name.
                    let late = heardDuringTask.joined(separator: " ")
                    heardDuringTask = []
                    Task { @MainActor [weak self] in self?.submitHeard(late) }
                }
                if outcome != Self.notForMe {
                    recents.insert(KumoroRecent(goal: goal, outcome: outcome), at: 0)
                    remember(goal, outcome: outcome)
                    lastFinished = (goal, Date())
                    lastExchange = Date()
                }
                if recents.count > 30 { recents.removeLast() }
                self.goal = nil
                if lastTrace?.verified == true, lastTrace?.ending == "done",
                   lastTrace?.failed == 0, lastError == nil, !Task.isCancelled {
                    if let id = activeQueuedID {
                        checkpoint.markVerified(.init(id: id.uuidString, label: "Queued task"))
                        activeQueuedID = nil
                    }
                    runNextQueuedTaskIfAllowed()
                    askForFeedbackSometimes()
                }
            }
        }
        if let reviewed {
            trace?.route = "reviewed-edit"
            trace?.routedAt = clock()
            guard taskMode.acts, !ScreenPrivacy.paused else { outcome = "Blocked"; return }
            outcome = await localField(reviewed.command, scope: scope, rev: rev, gen: gen, reviewed: reviewed) ?? "Blocked"
            guard current(rev, gen) else { return }
            if outcome == "Verified" {
                trace?.ending = "done"
                if let id = reviewed.receiptID { _ = receiptDraft?.fillField(id: id) }
            }
            else if outcome == "Blocked", current(rev, gen), lastError == nil { fail("Couldn’t verify the saved field.") }
            return
        }
        if fresh, steer == nil, numbersEnabled, let command = KumoroLabelCommand.parse(goal) {
            guard await waitForFinal(rev, gen) else { return }
            outcome = await targetNumber(command, scope: scope, rev: rev, gen: gen)
            return
        }
        if fresh, steer == nil, controlsEnabled, taskMode.acts, startCapture,
           let result = await documentCommand(goal, scope: scope, rev: rev, gen: gen) {
            outcome = result
            return
        }
        if fresh, steer == nil, controlsEnabled, taskMode.acts, let action = KumoroNative.parse(goal) {
            guard await waitForFinal(rev, gen) else { return }
            outcome = await native(action, scope: scope, rev: rev, gen: gen)
            return
        }
        if fresh, steer == nil, preferShortcuts, let answer = await shortcutAnswer(goal, scope: scope, rev: rev, gen: gen) {
            outcome = answer
            trace?.ending = "done"
            return
        }
        guard current(rev, gen) else { return }
        // Fully bound local actions precede the shared model loop; other goals retain the complete request.
        if fresh, steer == nil { attempts = KumoroAttempts(); lastRules = nil; ruleAttempts = [] }
        let localStart = clock()
        if fresh, steer == nil, taskMode.acts, preferShortcuts,
           let result = await tryLocal(goal, scope: scope, rev: rev, gen: gen, started: started) {
            guard current(rev, gen) else { return }
            trace?.route = "local"
            trace?.routedAt = localStart
            outcome = result
            if trace?.ending != "asked" { trace?.ending = "done" }
            return
        }
        trace?.route = "model"
        trace?.routedAt = clock()
        guard current(rev, gen) else { return }
        // Draw mode, and a lesson corrected midway, come straight here: a correction may name a pen or paper.
        if taskMode == .draw || (taskMode == .teach && teachStyle == .lesson) { settleLook(paper: paperChoice, ink: inkChoice) }
        if let made = await makeWithArtist(goal: goal, scope: scope, rev: rev, gen: gen) {
            outcome = made
            return
        }
        guard current(rev, gen) else { return }
        guard let planner = currentPlanner() else {
            fail(modelProblem)
            outcome = "Blocked"
            return
        }
        if fresh {
            await planner.begin(goal: goal)
            if current(rev, gen) { planner.prewarm() }
        }
        guard current(rev, gen) else { return }
        var results: [String] = []
        var steerNote = steer
        /// The user changed or added to the request, so its original words no longer describe all of it.
        var corrected = steer != nil
        var invalidReplies = 0
        // Set when the model is struggling (a rejected reply): its next look includes the screenshot.
        var pictureNext = false
        /// A bare "continue" means "let me look again": allowed (with a screenshot next time), but not forever.
        var looksAgain = 0
        var manualRetries = 0
        var repeatedQuestion = false
        var askedToAct = false
        let guidanceRequested = permission == .observeOnly || goal.range(
            of: #"(?i)\b(how (do|can|should|would) I|how to|(where|what) (do|should|can) I|walk me through|teach me|guide me|show me how)\b"#, options: .regularExpression) != nil
        let correction = steer.map { KumoroScreenshot.continuedRequest($0, pending: nil, previousSource: lastScreenshotSource) }
        let request = correction != steer ? correction ?? goal :
            KumoroScreenshot.continuedRequest(goal, pending: pendingScreenshot, previousSource: lastScreenshotSource)
        let route = KumoroScreenshot.route(request)
        let reuse = screenshot != nil && KumoroScreenshot.matches(request, #"\bcopy (?:that|the last|the previous) screen[ -]?shot\b"#)
        var needsCapture = taskMode.acts && !guidanceRequested && !reuse && KumoroScreenshot.requestsCapture(request)
        let wantsCopy = KumoroScreenshot.matches(request, #"\bcopy\b"#) && !KumoroScreenshot.matches(request, #"\b(?:don't|don’t|do not|never|without) copy"#)
        let wantsPaste = KumoroScreenshot.requestsPaste(request) || KumoroScreenshot.requestsPaste(goal)
        let referencesImage = KumoroScreenshot.matches(request, #"\b(?:screen[ -]?shot|it|this|that|image|picture)\b"#)
        let imageTask = needsCapture || (taskMode.acts && !guidanceRequested && screenshot != nil && referencesImage && (wantsPaste || wantsCopy))
        let desktopTask = taskMode.acts && !guidanceRequested && (Self.isDisplay(scope) || followWindow) &&
            (imageTask || KumoroDesktop.mentionsDisplay(request) ||
             KumoroScreenshot.matches(request, #"\b(?:bring|focus|activate|switch to|go to|jump to|show me the window)\b"#))
        var sourceChecked = imageTask && !needsCapture
        var destinationChecked = false
        var targetWindow: KumoroDesktop.Window?
        var imageRetry = false
        var copied = false
        var pasted = false
        if wantsCopy && imageTask { imageClipboardVersion = NSPasteboard.general.changeCount }
        if pendingScreenshot != nil || imageTask || desktopTask {
            guard await waitForFinal(rev, gen), current(rev, gen) else { return }
            pendingScreenshot = nil
            if needsCapture { closeReceipt(); screenshot = nil; lastScreenshotSource = nil }
        }
        var verified = false
        var reviews = 0
        var pendingReply: String?
        // Muscle memory: learn the steps of a fresh goal; replay ones learned before.
        var learning: [KumoroRoutine.Move]? = fresh && steer == nil && muscleMemory && taskMode.acts && !imageTask && !desktopTask ? [] : nil
        var startApp: String?
        let known = learning != nil ? KumoroMuscle.find(goal, muscleStore) : nil
        var replayed = false
        var replayResult: Replay?
        if let known {
            guard await waitForFinal(rev, gen) else { return }
            actingLocally = true
            let r = await replay(known, scope: scope, goal: goal, rev: rev, gen: gen, learning: &learning, startApp: &startApp)
            actingLocally = false
            replayResult = r
            guard current(rev, gen) else { return }
            if r.declined { outcome = "Declined"; return }
            replayed = r.ran > 0
            if replayed { trace?.replayed = true }
            if r.confirmed {
                // Every step ran and the routine's own completion check passed: no model call needed.
                var updated = known
                updated.uses += 1
                updated.lastUsed = Date()
                updated.localPasses = (known.localPasses ?? 0) + 1
                KumoroMuscle.save(updated, muscleStore)
                muscleVersion += 1
                verifiedNow()
                trace?.ending = "done"
                let done = "Done from memory (\(r.ran) step\(r.ran == 1 ? "" : "s"), checked locally)"
                say = done
                note(.result, done + " · \(Int((clock() - started) * 1000)) ms")
                outcome = done
                return
            }
            if let n = r.note { results = [n] }
        }
        var tour = taskMode == .teach && teachStyle == .tour
        var choosing = outputOpen
        outputOpen = false
        var historySent = false
        var previousLook: KumoroLook?
        var pendingCheck: (KumoroCompletion, KumoroLook, [KumoroStep])?
        var pendingProof: KumoroHostProof?
        var actionsAtLastCall = 0
        var control = taskMode.acts && !tour
        var proofLog: [String] = []
        var renew = !fresh
        // Reuse the warm Claude worker within one goal to unlock prompt caching and retain short-term app context.
        // Rotate only on new goals (line 2512) or after 15 turns so context stays bounded.
        var turnsInWorker = 0
        var workingMemory = KumoroWorkingMemory()
        // A stitched view of recent frames goes with the turn when motion is the question:
        // identifying a game's mechanic, or after a game round or move the model must diagnose.
        var wantsMotion = false
        var unmatchedGame: KumoroStep?
        var stalled = 0
        clearUserHold()
        rounds: for _ in 0..<Self.roundCeiling {
            guard current(rev, gen) else { return }
            // The user had the mouse or keyboard: wait until they're done, then look afresh.
            if userHold.needsCheck {
                guard await waitForUser(rev, gen) else { return }
                userHold.looked()
            }
            var desktop: KumoroDesktop?
            if desktopTask, control {
                desktop = desktopSnapshot?() ?? (startCapture ? KumoroDesktop.read() : nil)
                let destination = imageTask && !needsCapture && wantsPaste && !pasted
                if let index = desktop, destination ? !destinationChecked : !sourceChecked {
                    if destination { destinationChecked = true } else { sourceChecked = true }
                    let subject = destination ? route.destination ?? "" : imageTask ? route.source : request
                    let matches = index.candidates(subject)
                    if matches.count == 1, let target = matches.first {
                        targetWindow = target
                        if target.id != index.focused || (followWindow && self.scope != .window(target.id, app: target.app, title: target.title)) {
                            guard await focusWindow(target, rev: rev, gen: gen) else { outcome = "Stopped"; return }
                            desktop = desktopSnapshot?() ?? (startCapture ? KumoroDesktop.read() : nil)
                            previousLook = nil
                            pictureNext = true
                        }
                        if !imageTask, KumoroScreenshot.matches(request, #"^\s*(?:please )?(?:jump|switch|go) to (?:the )?(?:other|second|first|left|right|main|primary|external) (?:screen|display|monitor)[.!? ]*$"#) {
                            outcome = "Focused " + target.app + "."
                            showReply(outcome)
                            verifiedNow()
                            return
                        }
                    } else {
                        targetWindow = nil
                        if KumoroDesktop.mentionsDisplay(subject), matches.isEmpty {
                            fail("I couldn’t identify a visible window on that display.")
                            return
                        }
                    }
                }
            }
            guard let scope = self.scope, current(rev, gen) else { return }
            phase = .thinking
            let t0 = clock()
            waitBaseline = nil
            var look: KumoroLook
            let pictures = sendPictures && planner.acceptsPictures
            capture.controlGoal = control ? goal : nil
            // A screenshot whenever text alone isn't working: a rejected reply, an action with no visible effect,
            // or a game (its canvas has no controls to list).
            let struggling = imageTask || pictureNext || KumoroScreenUpdate.needsVisualCheck(results)
            capture.forcePicture = struggling
            capture.firstLook = control && trace?.timing.isEmpty != false
            pictureNext = false
            let shortcutTarget = preferShortcuts && taskMode.acts ? keyboardTarget(scope) : nil
            async let availableMenu = menu(for: shortcutTarget)
            let gameWindow = taskMode.acts ? keyboardTarget(scope) : nil
            let gameFocus = gameWindow.flatMap { KumoroGameFocus.current($0) }
            do {
                look = try await withLookTimeout(lookTimeout) { [looker] in try await looker(scope, pictures) }
                if pictures, capture.forcePicture, look.jpeg == nil {
                    // Right after an app switch, the newly activated window may not be focused yet. Retry once cleanly.
                    try? await Task.sleep(for: .milliseconds(150))
                    guard current(rev, gen) else { return }
                    look = try await withLookTimeout(lookTimeout) { [looker] in try await looker(scope, pictures) }
                }
            } catch {
                outcome = "Couldn't see the screen"
                fail(error.localizedDescription)
                return
            }
            if !needsCapture { look.cleanFrame = nil }
            // Kumoro's own drawing isn't in the capture: paint it in so the model sees what it drew.
            if pictures, !ink.sketch.isEmpty, let jpeg = look.jpeg,
               let drawn = KumoroInkBuilder.composite(jpeg: jpeg, shapes: ink.sketch, viewport: look.viewport, style: inkNow,
                                                       sheet: ink.paper, paper: sheetPaper, onLight: ink.sketchOnLight) {
                look.jpeg = drawn
            }
            guard current(rev, gen) else { return }
            // The model now sees the result of any sensitive step it took, so it may request the next one.
            consequentialAttempted = false
            recordScreen()
            backdrop = (look.viewport.frame, look.layoutLight)
            if startApp == nil { startApp = look.app }
            if let (check, before, steps) = pendingCheck {
                pendingCheck = nil
                if check.satisfied(before: before, after: look) || (startCapture && check.saved(goal: goal, steps: steps, look: before)) {
                    trace?.lookMs += Int((clock() - t0) * 1000)
                    verifiedNow()
                    trace?.ending = "done"
                    outcome = "Done."
                    note(.result, outcome)
                    showReply(outcome)
                    if let moves = learning, let startApp {
                        remember(goal, app: startApp, moves: moves, known: known, replayed: replayed, final: look,
                                 repaired: replayResult?.problem != nil)
                    }
                    return
                }
                pendingReply = nil
                pendingProof = nil
                results.append("Expected result was not confirmed. Inspect this fresh screen. Never repeat a possibly completed submission.")
            }
            if let proof = pendingProof {
                pendingProof = nil
                if steerNote == nil, heardDuringTask.isEmpty, proof.satisfied(by: look) {
                    // Every control reads as asked and nothing else changed: a second look would tell the model nothing.
                    trace?.lookMs += Int((clock() - t0) * 1000)
                    trace?.proofs["finished from proof", default: 0] += 1
                    verifiedNow()
                    trace?.ending = "done"
                    if startCapture { Log.app.notice("kumoro finish: \(proof.items.count) controls read back, no model check needed") }
                    outcome = pendingReply ?? "Done."
                    note(.reply, outcome)
                    showReply(outcome)
                    if let moves = learning, let startApp {
                        remember(goal, app: startApp, moves: moves, known: known, replayed: replayed, final: look,
                                 repaired: replayResult?.problem != nil)
                    }
                    return
                }
            }
            guard withinCallBudget() else { outcome = "Call limit"; return }
            // Keep the warm Claude worker alive within a single goal for prompt caching & cross-app continuity.
            // Rotate only when a new goal starts (begin(goal:) above) or after 15 turns in one worker.
            let remembers = planner is ClaudeHeadlessPlanner || planner is KumoroAPIPlanner
            let reuseWorker = control && remembers && turnsInWorker > 0 && turnsInWorker < 10
            if control && renew && !reuseWorker && (remembers || planner is CodexHeadlessPlanner) {
                await planner.begin(goal: goal)
                guard current(rev, gen) else { return }
                planner.prewarm()
                turnsInWorker = 0
            }
            renew = true
            workingMemory.observe(look)
            let recent = !control || goal.range(of: #"(?i)\b(appeared|disappeared|flashed|just happened|previously)\b"#, options: .regularExpression) != nil
                ? await memory.recent(now: clock()) : []
            var notes = (boardTarget(goal) != nil ? [KumoroBoard.note] : []) + (tour ? [KumoroMode.tourNote] : [])
            if let previous = previousTaskNote { notes.append(previous); previousTaskNote = nil }
            if let heard = overheardNote { notes.append(heard); overheardNote = nil }
            if let desktop {
                notes.append(desktop.context(for: request))
                if let targetWindow, targetWindow.id == look.anchor?.window {
                    notes.append("Kumoro already focused the requested \(targetWindow.app) window. Use this reading. No user window switching is needed.")
                }
            }
            if control && imageTask {
                if needsCapture && (!pictures || look.jpeg == nil || look.cleanFrame == nil) {
                    fail("I need a visible shared window and a picture-enabled planner to capture that region.")
                    return
                }
                if request != goal { notes.append("Original screenshot request: " + request) }
                if route.destination == "Notes" && !needsCapture && !pasted {
                    notes.append("Destination is Apple Notes. Focus the requested note body. Never submit, publish, or share.")
                }
                notes.append(KumoroScreenshot.instructions(capture: needsCapture, available: screenshot != nil,
                                                           paste: wantsPaste && !pasted, copy: wantsCopy && !copied))
                if pasted { notes.append("Paste already attempted. Check the draft for a new thumbnail. Report if uncertain. Never retry or send.") }
            }
            if choosing {
                notes.append(Self.outputNote(teachOnly: taskMode == .teach, lines: engine.usesActionLines,
                                             styles: KumoroLessonStyle.choices(last: lastLook?.style, settled: paper != nil && drawingStyle != nil, lines: engine.usesActionLines)))
            }
            if let ruleNote = ruleAttemptNote {
                notes.append(ruleNote)
                // Opt-in local debugging only: what the model is told about its earlier rule runs.
                if UserDefaults.standard.bool(forKey: "kumoro.debug.replies") {
                    Log.app.notice("kumoro debug attempts: \(ruleNote.replacingOccurrences(of: "\n", with: " | "), privacy: .public)")
                }
            }
            if taskMode.acts {
                if !reuseWorker { notes.append(Self.reflexNote) }
                // Learned on this Mac, never built in: what worked on this same page before.
                if let gameWindow, let gameFocus,
                   let profile = gameProfiles.find(KumoroGameProfile.key(app: gameWindow.app, focus: gameFocus)) {
                    notes.append("LEARNED HERE: an earlier task on this same page finished with the reflex \(profile.kind)"
                        + (profile.controls.map { " (controls \($0))" } ?? "") + ". If the request and the screen fit it again, start it in your first reply.")
                }
            }
            if let seen = workingMemory.note(excluding: look.app) { notes.append(seen) }
            if !historySent, let history = conversationNote() { notes.insert(history, at: 0) }
            historySent = true
            if let target = shortcutTarget, target.app == look.app {
                let live = await availableMenu
                guard current(rev, gen) else { return }
                if keyboardTarget(scope) == target {
                    notes.append(KumoroShortcuts.hint(app: look.app, id: target.bundle))
                    if let hint = live.hint { notes.append(hint) }
                }
            }
            if let change = KumoroScreenUpdate.changeNote(from: previousLook, to: look) { notes.append(change) }
            let focused = startCapture && look.app == NSWorkspace.shared.frontmostApplication?.localizedName ? Self.focusedElement() : nil
            let screenText = KumoroScreenUpdate.describe(look, goal: goal, previous: previousLook,
                                                          focused: focused, byteBudget: compactContext && control ? 6000 : nil)
            if !heardDuringTask.isEmpty {
                // The user's own voice, not screen evidence: it goes where corrections go (USER JUST SAID).
                let heard = Self.heardDuringTaskNote(heardDuringTask)
                steerNote = steerNote.map { $0 + "\n" + heard } ?? heard
                heardDuringTask = []
            }
            if control {
                // Recovery instructions and checks apply only to the next reading.
                proofLog.removeAll { $0.hasPrefix("CHECK:") || $0.hasPrefix("Your last reply") || $0.hasPrefix("Expected result") }
                proofLog = Array((proofLog + results.map { String($0.prefix(240)) }).suffix(12))
            }
            guard current(rev, gen) else { return }   // a replaced run must not move the numbering
            capture.numbering.commit(look)
            previousLook = look
            previousLook?.jpeg = nil
            previousLook?.cleanFrame = nil
            var turn = KumoroTurn(goal: goal, revision: rev, screenText: screenText, picture: pictures ? look.jpeg : nil,
                                   pictureSize: pictures && look.jpeg != nil ? look.viewport.pictureSize : nil,
                                   recent: recent, results: control ? proofLog : results, steer: steerNote,
                                   mode: tour ? .auto : taskMode,   // a tour has its own instructions, not the tutorial's
                                   notes: notes)
            if !sendPictures, planner.acceptsPictures, photo == nil {
                turn.notes.append(KumoroTurn.unseenNote)
            }
            if let jpeg = photo {
                // Asked for and in plain view, so it goes even with screenshots off.
                photo = nil
                turn.picture = jpeg
                turn.pictureSize = nil          // nothing in it can be clicked
                turn.notes.append(KumoroTurn.liveNote)
            }
            if wantsMotion, pictures, startCapture {
                turn.motion = KumoroStitch.recent(capture.ring, now: clock(), reference: lastActionAt)
                wantsMotion = false
            }
            let actions = trace.map { $0.local + $0.model } ?? 0
            let callReason = KumoroCallReason.classify(first: trace?.timing.isEmpty != false, steered: steerNote != nil,
                                                        acted: actions > actionsAtLastCall, results: results)
            actionsAtLastCall = actions
            corrected = corrected || steerNote != nil
            steerNote = nil
            let t1 = clock()
            callsThisSession += 1
            usage.calls += 1
            let live = engine.usesActionLines && control
            if live {
                // One loop: full tool & reflex docs go in the cached first turn of a warm worker; later turns send a 1-line marker.
                turn.notes.append(reuseWorker ? KumoroLines.sameFormat : (KumoroLines.instructions + "\n" + KumoroLines.holdGuidance))
            }
            turnsInWorker += 1
            if control { actor.beginProofBatch(look: look) }
            defer { if current(rev, gen) { actor.cancelProofBatch() } }
            var destination: KumoroLook?
            var committed: [KumoroStep] = []
            var acted = false
            var interrupted = false
            var actionIntervals: [(TimeInterval, TimeInterval)] = []
            var final: KumoroLines.Update?
            results = []
            do {
                for try await update in KumoroLines.updates(planner, turn: turn, clock: clock) {
                    guard current(rev, gen) else { return }
                    if update.finished != nil { final = update }
                    if update.finished == nil && !engine.actsWhileStreaming && live { continue }
                    if interrupted { continue } // Drain the worker before the next turn.
                    guard live, KumoroLines.compact(update.text) else {
                        if let s = KumoroParser.partialSay(update.text), !s.isEmpty,
                           !control || guidanceRequested || !KumoroDecision.requestsManualAction(s) { say = s }
                        continue
                    }
                    if !finalized && final != nil {
                        guard await waitForFinal(rev, gen), current(rev, gen) else { return }
                    }
                    guard finalized, let prefix = try? KumoroLines.parse(update.text, ids: look.ids, final: final != nil, watching: actor.holdingKeys, pictureSize: turn.pictureSize, openEnded: engine == .claude || engine == .codex || engine == .api),
                          prefix.steps.starts(with: committed) else { continue }
                    for proposed in prefix.steps.dropFirst(committed.count) {
                        guard current(rev, gen) else { return }
                        if imageTask, !KumoroScreenshot.allows(proposed, goal: request, scope: scope, pasted: pasted) {
                            if imageRetry { fail("I couldn’t safely complete the screenshot request."); return }
                            imageRetry = true
                            results.append("Blocked unrelated input. Use the dedicated screenshot operations only. Never send.")
                            interrupted = true
                            break
                        }
                        await holdWhileTalkedOver(rev, gen)
                        guard current(rev, gen) else { return }
                        phase = .working
                        if case .wait = proposed { committed.append(proposed); continue }
                        var targetLook = destination ?? look
                        var step = proposed
                        if let destination {
                            switch proposed {
                            case .click(.element(let marker), _, _) where marker.hasPrefix("@"):
                                guard let control = destination.uniqueControl(String(marker.dropFirst())) else {
                                    results.append("No unique matching control in the destination. Read it again.")
                                    interrupted = true
                                    break
                                }
                                step = .click(.element(control.id), button: "left", count: 1)
                            case .key, .hold, .release, .type(nil, _, _): break
                            default:
                                results.append("Old ids cannot be used in a different app. Look again.")
                                interrupted = true
                            }
                            if interrupted { break }
                        }
                        if case .open(let name) = step,
                           !(imageTask ? Self.allowedSwitch(name, goal: request, scope: scope) : mayOpen(name, goal: goal, steer: steer, scope: scope)) {
                            Log.app.notice("kumoro open refused: the app isn't named, or only one window is shared")
                            if case .window = scope {
                                results.append("\(name) wasn't opened: only one window is shared. Tell the user to start again with This computer shared.")
                            } else {
                                results.append("\(name) wasn't opened: the user hasn't named it. Ask them to say \"open \(name)\". There is no setting for this.")
                            }
                            interrupted = true
                            break
                        }
                        if !acted, case .key = step, let target = shortcutTarget, target.app == look.app {
                            targetLook.keyboardTarget = target
                        }
                        let actionStart = clock()
                        switch await gateAndPerform(step, targetLook, rev: rev, gen: gen, strict: !acted) {
                        case .stale: return
                        case .declined:
                            outcome = "Declined"
                            planner.cancel()
                            return
                        case .stopped(let reason):
                            results.append(reason)
                            interrupted = true
                        case .ran(let result):
                            if final == nil { trace?.streamed += 1 }
                            committed.append(proposed)
                            acted = acted || step.changesComputer
                            if let result { results.append(result) }
                            if case .open(let name) = step {
                                learning = nil
                                guard let next = try? await withLookTimeout(lookTimeout, { [looker] in try await looker(scope, false) }),
                                      current(rev, gen), Self.matchesApp(name, next.app),
                                      !startCapture || (next.anchor != nil && next.anchor?.drift(to: anchorNow(), strict: true) == nil) else {
                                    results.append("Could not verify the destination app. No further input sent.")
                                    interrupted = true
                                    break
                                }
                                destination = next
                            } else {
                                learn(step, targetLook, goal, &learning)
                            }
                        }
                        actionIntervals.append((actionStart, clock()))
                        if interrupted { break }
                    }
                }
            } catch {
                guard current(rev, gen) else { return }
                outcome = "Model error"
                let prefix = committed.isEmpty ? "" : "Kumoro ran \(committed.count) steps before the connection failed. Check the screen before retrying. "
                logModelFailure(error)
                fail(prefix + error.localizedDescription)
                return
            }
            guard current(rev, gen) else { return }
            if let m = planner.resolvedModel { resolvedModel = m; learnClaudeVersion(m) }
            guard let final, let t2 = final.finished else { return }
            let raw = final.text
            trace?.recordSpan(start: t0, end: t1)
            if trace?.firstProviderOutputAt == nil, let f = final.first { trace?.firstProviderOutputAt = f }
            trace?.modelEndAt = t2
            trace?.recordSpan(start: t1, end: t2)
            let acceptedAt = trace?.started
            let currentRoute = trace?.route
            let currentRetries = trace?.retries
            let turnTiming = KumoroTurnTiming(start: t1, first: final.first, end: t2, usage: planner.tokenUsage,
                                               acceptedAt: acceptedAt, route: currentRoute,
                                               retries: currentRetries, bytes: turn.picture?.count ?? 0,
                                               providerCalls: 1, reason: callReason)
            trace?.timing.append(turnTiming)
            let overlap = actionIntervals.reduce(0.0) { $0 + max(0, min(t2, $1.1) - $1.0) }
            trace?.overlapMs += Int(overlap * 1000)
            let memStats = await memory.stats + " feed \(capture.reused) stills \(capture.snapshots) dropped \(capture.droppedFrames)"
            trace?.turn(lookMs: Int((t1 - t0) * 1000), modelMs: Int((t2 - t1) * 1000), elements: look.elements.count, picture: turn.picture?.count ?? 0)
            if startCapture { Log.app.notice("kumoro turn: \(callReason.rawValue, privacy: .public) look+memory \(Int((t1 - t0) * 1000))ms model \(Int((t2 - t1) * 1000))ms elements \(look.elements.count) picture \(turn.picture?.count ?? 0)B memory \(memStats, privacy: .public)") }
            guard current(rev, gen) else { return }
            var decision: KumoroDecision
            do {
                if interrupted {
                    pendingReply = nil
                    verified = false
                    continue rounds
                }
                if committed.isEmpty, KumoroLines.isIgnore(raw) {
                    decision = KumoroDecision(steps: [], next: .done)
                    decision.ignored = true
                } else if live, committed.isEmpty, !KumoroLines.compact(raw), KumoroLines.withoutPreamble(raw) == nil,
                   let text = KumoroParser.prose(raw) {
                    // Plain words and no actions: a question waits for the user, a statement is the final summary.
                    // Never executed.
                    decision = KumoroDecision(reply: text, steps: [], next: text.contains("?") ? .ask : .done)
                } else if live, let lines = KumoroLines.compact(raw) ? raw : KumoroLines.withoutPreamble(raw) {
                    decision = try KumoroLines.parse(lines, ids: look.ids, final: true, watching: actor.holdingKeys, pictureSize: turn.pictureSize,
                                                       openEnded: engine == .claude || engine == .codex || engine == .api)
                    if decision.reply == nil, decision.expected == nil { decision.reply = KumoroLines.answer(before: lines, in: raw, decision) }
                    guard decision.steps.starts(with: committed) else { throw KumoroParseError.badField("changed action") }
                    if decision.steps.isEmpty, decision.next == .continue, !actor.holdingKeys {
                        looksAgain += 1
                        pictureNext = true
                        if looksAgain == 2 {
                            results.append("The screen hasn't changed. Try a different safe route or identify the specific blocker.")
                        } else if looksAgain > 2 {
                            outcome = "No progress"
                            fail("I couldn’t find a safe next step on this screen.")
                            return
                        }
                    } else if !decision.steps.isEmpty { looksAgain = 0 }
                } else {
                    guard committed.isEmpty else { throw KumoroParseError.badField("changed format") }
                    do {
                        decision = try KumoroParser.parse(raw, ids: look.ids, pictureSize: turn.pictureSize)
                    } catch KumoroParseError.notJSON where invalidReplies >= 1 {
                        // The model answered in prose again after a format reminder. Show its words and wait
                        // for the user instead of failing. Nothing from prose is ever executed.
                        guard let text = KumoroParser.prose(raw) else { throw KumoroParseError.notJSON }
                        decision = KumoroDecision(reply: text, steps: [], next: .ask)
                    }
                    if control { decision.steps.removeAll { if case .wait = $0 { true } else { false } } }
                }
                // A reflex hands control to its engine, so it has to come last ("click Start, then the reflex").
                if let i = decision.steps.firstIndex(where: { if case .play = $0 { true } else { false } }),
                   i != decision.steps.count - 1 {
                    throw KumoroParseError.badField("play")
                }
                invalidReplies = 0
                if overheardTask {
                    overheardTask = false
                    if decision.ignored {
                        // Not for Kumoro: end without a reply, a sound or a trace in recents.
                        outcome = Self.notForMe
                        trace?.ending = "ignored"
                        if let i = log.lastIndex(where: { $0.kind == .user }) { log.remove(at: i) }
                        lastIgnored = (goal, Date())
                        Log.app.notice("kumoro voice: heard speech that wasn't for Kumoro; ignored")
                        return
                    }
                    lastExchange = Date()
                }
                if screenKept { freshScreen() }
                if decision.ignored { decision.ignored = false; decision.next = .done }
                if decision.truncated {
                    results.append("Only the first \(KumoroParser.maxSteps) lines of your last reply ran; the rest were skipped. Check the screen, then send the remaining lines (at most \(KumoroParser.maxSteps) per reply).")
                }
            } catch {
                if !committed.isEmpty {
                    if UserDefaults.standard.bool(forKey: "kumoro.debug.replies") {
                        Log.app.notice("kumoro reply rejected after \(committed.count) steps (\(error.localizedDescription, privacy: .public)): \(raw.prefix(800), privacy: .public)")
                    }
                    // If complete steps already ran and only a trailing line or turn step limit failed
                    // (never a rewritten earlier step), look again once so the model finishes cleanly.
                    let recoverableField: String? = {
                        if case KumoroParseError.tooManySteps = error { return "too many steps" }
                        if case KumoroParseError.badField(let field) = error,
                           ["missing final line", "next", "expected result", "action line", "text", "at", "from", "to"].contains(field) {
                            return field
                        }
                        return nil
                    }()
                    if invalidReplies == 0, let field = recoverableField {
                        invalidReplies += 1
                        verified = false      // new steps ran, so an earlier "done" no longer holds
                        pendingReply = nil
                        if field == "too many steps" {
                            results.append("Your last reply exceeded the \(KumoroParser.maxSteps)-line limit per turn after running \(committed.count) step(s). Check what is already typed, add only the remaining lines, save with cmd+s, and end with continue or done.")
                        } else if ["at", "from", "to"].contains(field) {
                            results.append("A line of your last reply used an id or point that isn't on the screen now. Only the first \(committed.count) step(s) of that reply ran; nothing after them did. An id stays with a thing while it's on screen, so one missing from the list is gone. Carry on from the list below.")
                        } else {
                            results.append("Your last reply had an invalid line (\(field)) after running \(committed.count) step(s). Check the screen, prefix every typed line with `t ` (never bare prose), save if needed, and end with continue, done, or ask.")
                        }
                        pictureNext = true
                        continue rounds
                    }
                    outcome = "Interrupted reply"
                    fail("Kumoro ran \(committed.count) steps before the reply changed or ended unexpectedly. Check the screen before retrying.")
                    return
                }
                invalidReplies += 1
                pictureNext = true
                // Opt-in local debugging only (-kumoro.debug.replies YES): the rejected reply's text goes to the log.
                if UserDefaults.standard.bool(forKey: "kumoro.debug.replies") {
                    Log.app.notice("kumoro reply rejected (\(error.localizedDescription, privacy: .public)), live \(live), JSON ops listed \(KumoroPrompt.format(turn).components(separatedBy: "\"op\":").count - 1): \(raw.prefix(800), privacy: .public)")
                }
                // Each rejection says what was wrong; stop after two in a row.
                if invalidReplies >= 2 { outcome = "Bad reply"; logModelFailure(error); fail("The model's reply couldn't be used: \(error.localizedDescription)"); return }
                let formatTip: String
                if case KumoroParseError.badField("missing final line") = error {
                    formatTip = "ALWAYS end EVERY reply with continue, done followed by the answer, or ask followed by one essential question without brackets on its own last line."
                } else if case KumoroParseError.badField("next") = error {
                    formatTip = "End with ONE closing line (continue, done followed by the answer, or ask followed by one essential question without brackets) and never put action lines or JSON after it."
                } else if case KumoroParseError.badField(let f) = error, ["action line", "changed format"].contains(f) {
                    formatTip = "Never mix plain action lines with JSON. To run a click/key before a JSON reflex, put ALL steps inside ONE JSON object's \"steps\" array."
                } else {
                    formatTip = live
                        ? "Reply again with plain action lines (or one JSON object for operations without a line form), never both, using only listed ids."
                        : "Reply with ONE valid JSON object using only listed ids."
                }
                results = ["Your last reply was rejected: \(error.localizedDescription) " + formatTip]
                continue
            }
            decision.reply = decision.reply.map(KumoroDecision.plainReply)
            decision.say = decision.say.map(KumoroDecision.plainReply)
            if control, !guidanceRequested, decision.next == .ask, decision.steps.isEmpty,
               let question = decision.reply, let previous = conversation.last,
               previous.answered.hasSuffix("?"), previous.asked != goal,
               KumoroGate.normalized(previous.answered).hasSuffix(KumoroGate.normalized(question)) {
                if repeatedQuestion {
                    fail("I couldn’t resolve the remaining detail from your answer.")
                    return
                }
                repeatedQuestion = true
                results.append("You already asked that question. Use the latest user reply as the answer in context. Continue the unfinished task. If still ambiguous, ask only for the specific distinction that remains.")
                pictureNext = true
                continue rounds
            }
            if control, imageTask {
                guard decision.steps.allSatisfy({ KumoroScreenshot.allows($0, goal: request, scope: scope, pasted: pasted) }) else {
                    if imageRetry { fail("I couldn’t safely complete the screenshot request."); return }
                    imageRetry = true
                    results.append("Use only screenshot actions, navigation and focusing the requested draft. Never send.")
                    continue rounds
                }
                let missing = needsCapture || (wantsCopy && !copied) || (wantsPaste && !pasted)
                if missing, decision.steps.isEmpty, decision.next != .continue || decision.output != nil {
                    if !imageRetry {
                        imageRetry = true
                        results.append("Your last reply did not complete the screenshot request. Use the dedicated image steps yourself. Ask only if the source or destination is genuinely ambiguous.")
                        continue rounds
                    }
                    if decision.next == .done || decision.output != nil ||
                        KumoroScreenshot.matches(decision.reply ?? "", #"\b(file ?name|file path|where .*saved|which screenshot file|can.t take .*screenshot)\b"#) {
                        fail("I couldn’t verify the requested screenshot action.")
                        return
                    }
                    if decision.next == .ask && !decision.requestsManualAction {
                        pendingScreenshot = needsCapture ? request : "Paste the screenshot " + (route.destination == "Notes" ? "into Notes" : "")
                    }
                }
                if let step = decision.steps.first {
                    switch step {
                    case .screenshot(let rect):
                        if let targetWindow, look.anchor?.window != targetWindow.id || look.anchor?.pid != targetWindow.pid {
                            fail("The requested source window changed before capture.")
                            return
                        }
                        guard needsCapture else { fail("No new capture was requested."); return }
                        if rect == nil, KumoroScreenshot.matches(request, #"\b(part|region|section|error|log|portion|area|game only|just the game)\b"#) {
                            if imageRetry { fail("I couldn’t isolate the requested region."); return }
                            imageRetry = true
                            results.append("Use a screenshot rect around only the requested content. Do not capture the entire window.")
                            continue rounds
                        }
                    case .copyScreenshot:
                        guard wantsCopy, !copied, !needsCapture else { fail("No screenshot is ready to copy."); return }
                    case .pasteScreenshot:
                        if let targetWindow, look.anchor?.window != targetWindow.id || look.anchor?.pid != targetWindow.pid {
                            fail("The requested destination changed. Nothing was pasted.")
                            return
                        }
                        guard wantsPaste, !pasted, !needsCapture else { fail("No screenshot is ready to paste."); return }
                    default: break
                    }
                }
            } else if decision.steps.contains(where: { $0.isScreenshotAction }) {
                fail("A screenshot action requires a direct request.")
                return
            }
            if decision.output != nil, taskMode != .teach, !askedToAct, Self.plainlyAnAction(goal) {
                askedToAct = true
                choosing = false
                results.append("That request is something to do on the computer, not to teach or draw. Do it now, in the normal format.")
                continue rounds
            }
            if let output = decision.output {
                // Only the first reply chooses, and a request made in Teach stays a teaching request.
                guard choosing, !(output == .draw && taskMode == .teach) else {
                    results = ["That reply chose an output (m \(output.rawValue)), which only the first reply of a request may do. Continue the task."]
                    continue
                }
                choosing = false
                guard await waitForFinal(rev, gen) else { return }
                switch output {
                case .lesson: taskMode = .teach; teachStyle = .lesson
                case .tour: taskMode = .teach; teachStyle = .tour
                case .tutorial: taskMode = .teach; teachStyle = .tutorial
                case .draw: taskMode = .draw
                case .live: taskMode = .draw; sketchAlongChosen = true
                }
                settleLook(paper: decision.paper, ink: decision.ink)
                solidLesson = decision.solid
                Log.app.notice("kumoro output: \(output.rawValue, privacy: .public), paper \(self.paperChoice?.rawValue ?? "none", privacy: .public), ink \(self.inkNow.rawValue, privacy: .public); model named \(decision.paper?.rawValue ?? "no paper", privacy: .public), \(decision.ink?.rawValue ?? "no ink", privacy: .public)")
                if let made = await makeWithArtist(goal: goal, scope: scope, rev: rev, gen: gen) {
                    outcome = made
                    return
                }
                guard current(rev, gen) else { return }
                tour = taskMode == .teach && teachStyle == .tour
                control = taskMode.acts && !tour
                learning = nil
                results = []
                continue
            }
            // Opening the camera first ("draw a portrait of me") leaves the choice of what to make open.
            choosing = choosing && !decision.steps.isEmpty && decision.steps.allSatisfy { if case .camera(.live, _) = $0 { true } else { false } }
            let lostTask = KumoroScreenshot.matches(decision.reply ?? "", #"\bwhat (?:would you like|do you want) me to do next\b"#) ||
                imageTask && KumoroScreenshot.matches(decision.reply ?? "",
                #"\b(?:what (?:would you like|do you want) me to do(?: next)?|should I (?:take|capture|bring|open)|can (?:you|I) (?:allow|capture|take|bring)|allow .{1,32} access|I can try bringing)\b"#)
            if control, !guidanceRequested, decision.requestsManualAction || lostTask {
                // Streamed steps may already have run. Keep their proofs and only replan the remaining work.
                if imageTask { pendingScreenshot = needsCapture ? request : nil }
                if manualRetries >= 2 {
                    outcome = "Manual action requested"
                    fail("I couldn’t complete the next step hands-free.")
                    return
                }
                manualRetries += 1
                pictureNext = true
                results.append("Your last reply asked for manual steps. Inspect the current screen and perform remaining safe actions yourself. Do not repeat completed steps. If only the user can unblock you, name the specific missing input or permission.")
                decision.say = nil
                decision.reply = nil
                decision.next = .continue
                decision.steps.removeAll { if case .mark = $0 { true } else { false } }
            } else if decision.steps.contains(where: \.changesComputer) {
                manualRetries = 0
            }
            // Don't talk over the user or act on a tentative transcript.
            if !finalized {
                say = decision.say ?? say
                guard await waitForFinal(rev, gen) else { return }
            }
            if decision.steps.first?.isScreenshotAction == true {
                decision.next = .continue
                decision.reply = nil
            }
            // Acting and calling it done in one reply: look once more before claiming success (a click can land on
            // nothing). The reply is held until that check.
            let changesComputer = decision.steps.contains(where: \.changesComputer)
            if changesComputer, taskMode.acts {
                // An earlier verification cannot vouch for a new action.
                verified = false
                pendingReply = nil
            }
            // A suggested click is a learner step, even when a planner labels it done.
            if taskMode == .teach, !tour, decision.next == .done, decision.steps.contains(where: {
                switch $0 { case .click, .mark: true; default: false }
            }) {
                decision.next = .continue
                decision.reply = nil
            }
            let verify = taskMode.acts && !decision.steps.contains { if case .camera = $0 { true } else { false } } && decision.next == .done && !verified && changesComputer
            // Teaching goes one step at a time: the next part waits until the last one has been said.
            if tour { await waitForNarration(rev, gen) }
            if let s = decision.say {
                say = s
                note(.say, s)
                // Teaching is spoken and subtitled: each step's line is read out as it's drawn.
                if taskMode == .teach, decision.next != .done {
                    if speaksLesson { speakNow(s) }
                    showCaption(s, tag: "Step \(tutorialSteps + 1)")
                }
            }
            if let r = decision.reply, decision.next != .continue {
                if verify { pendingReply = r } else { showReply(r); note(.reply, r) }
            }
            phase = decision.steps.contains(where: \.changesComputer) ? .working : decision.steps.isEmpty ? phase : .pointing
            sketchReplaces = reviews > 0
            for step in decision.steps.dropFirst(committed.count) {
                guard current(rev, gen) else { return }
                var stepLook = look
                if !acted, case .key = step, let target = shortcutTarget, target.app == look.app {
                    stepLook.keyboardTarget = target
                }
                if step == unmatchedGame {
                    outcome = "No matching targets"
                    fail("Kumoro couldn't find what that reflex reacts to. Show it on screen or say which keys to use.")
                    return
                }
                if case .play = step, startCapture {
                    // No window recorded at the look (Kumoro was still in front): the front window now is the target.
                    let gameWindow = gameWindow ?? keyboardTarget(scope)
                    // Right after a click (Start, Play) the button can hold focus for a moment: let it settle.
                    var settled = gameWindow.flatMap { KumoroGameFocus.current($0) }
                    for _ in 0..<10 where settled == nil && gameWindow != nil {
                        try? await Task.sleep(for: .milliseconds(50))
                        settled = gameWindow.flatMap { KumoroGameFocus.current($0) }
                    }
                    // No readable focus at the look (a control held it): the settled focus in the same window is the baseline.
                    guard let gameWindow, keyboardTarget(scope) == gameWindow, let focus = settled,
                          let gameFocus = gameFocus ?? settled, gameFocus.matches(focus) else {
                        let why = gameWindow == nil ? "no window" : keyboardTarget(scope) != gameWindow ? "window changed"
                            : settled == nil ? "no focus now" : "page changed"
                        let role = AXUIElementCreateApplication(gameWindow?.pid ?? 0).focusedRole
                        Log.app.notice("kumoro game focus: \(why, privacy: .public), focused \(role, privacy: .public), modifiers \(NSEvent.modifierFlags.rawValue)")
                        outcome = "Focus changed"
                        fail(KumoroGameFocus.refocus)
                        return
                    }
                    stepLook.keyboardTarget = gameWindow
                }
                if case .pasteScreenshot = step, route.destination == "Notes" {
                    guard look.app == "Notes" else { fail("The Notes editor is not in focus. Nothing was pasted."); return }
                    stepLook.requestedNotesPaste = true
                }
                switch await gateAndPerform(step, stepLook, rev: rev, gen: gen, strict: !acted) {
                case .stale: return
                case .declined(let r):
                    results.append(r)
                    outcome = "Declined"
                    return finishTurn()
                case .stopped(let r) where r.hasPrefix(Self.stalePrefix):
                    results.append(r)
                    pendingReply = nil
                    continue rounds
                case .stopped(let r):
                    if step.isScreenshotAction {
                        if imageRetry || screenshot?.pasted == true || r.hasPrefix("FAILED") {
                            fail(r)
                            return
                        }
                        imageRetry = true
                    }
                    if case .play(let name, _) = step, current(rev, gen) {
                        if r == Self.noGameMatch, unmatchedGame == nil {
                            wantsMotion = true
                            unmatchedGame = step
                            results.append("No targets matched " + name + ". No keys sent. Inspect the new frame, choose another approach or ask about controls.")
                            continue rounds
                        }
                        outcome = "Stopped"
                        fail(r.hasPrefix("FAILED: ") ? String(r.dropFirst(8)) : r)
                        return
                    }
                    results.append(r)
                    if taskMode.acts {
                        // A line delivered with the final result must stop just like a streamed line.
                        pendingReply = nil
                        continue rounds
                    }
                case .ran(let r):
                    if step.isScreenshotAction {
                        imageRetry = false
                        switch step {
                        case .screenshot:
                            needsCapture = false
                            pendingScreenshot = nil
                            lastScreenshotSource = route.source
                            targetWindow = nil
                        case .copyScreenshot: copied = true
                        case .pasteScreenshot: pasted = true
                        default: break
                        }
                        if !wantsPaste && (!wantsCopy || copied) {
                            outcome = copied ? "Copied the screenshot." : "Captured the screenshot for this session."
                            verifiedNow()
                            trace?.ending = "done"
                            note(.reply, outcome)
                            showReply(outcome)
                            return
                        }
                    }
                    acted = acted || step.changesComputer
                    if let r { results.append(r) }
                    if case .play(let name, _) = step, name == "maneuver" || name == "replay" || name == "rules" || KumoroGamePlan.Kind(rawValue: name)?.scene == true {
                        if let r { note(.step, r) }
                        wantsMotion = true
                        continue rounds
                    }
                    if case .play = step, let r, !r.hasPrefix("FAILED:") {
                        guard current(rev, gen) else { return }
                        say = r
                        note(.step, r)
                        outcome = r
                        return
                    }
                    learn(step, look, goal, &learning)
                    continue
                }
                break
            }
            guard current(rev, gen) else { return }
            if control, let batch = await actor.finishProofBatch() {
                guard current(rev, gen) else { return }
                results.append(batch)
                trace?.proofs[batch.contains("· confirmed") ? "batch confirmed" : "batch unconfirmed", default: 0] += 1
            }
            // Drawing: look at it once it's down and correct it, like an artist stepping back (at most twice).
            let sketched = decision.steps.contains { if case .sketch = $0 { true } else { false } }
            if taskMode == .draw, sketched, reviews < Self.maxReviews, pictures,
               !results.contains(where: { $0.hasPrefix("FAILED") || $0.hasPrefix("BLOCKED") }) {
                reviews += 1
                results.append(Self.reviewNote)
                await waitForQuiet(min: 250, max: 1500)
                continue
            }
            if verify, !results.contains(where: { $0.hasPrefix("FAILED") || $0.hasPrefix("BLOCKED") }) {
                verified = true
                if control, let check = decision.expected {
                    pendingCheck = (check, destination ?? look, decision.steps)
                } else if control, hostProof, !corrected, destination == nil, !imageTask {
                    pendingProof = KumoroHostProof(goal: goal, steps: decision.steps, before: look)
                }
                results.append("CHECK: your steps ran. Look at the screen now. If the goal really happened, reply next done with no steps. If it didn't, say so and fix it.")
                if !endedWithFeedWait(decision) { await waitForQuiet(min: 120, max: 900, actedAt: Self.responseSeen(results) ? lastActionAt : nil) }
                continue
            }
            // What the camera saw is always looked at, even when the reply said it was finished.
            switch photo == nil ? decision.next : .continue {
            case .done:
                if taskMode == .teach, !tour { marks = []; clearCaption() }   // a tour leaves its annotations up
                if decision.reply == nil, let r = (decision.steps.isEmpty ? pendingReply : nil) ?? decision.say {
                    showReply(r)
                    if r == pendingReply { note(.reply, r) }
                }
                outcome = decision.reply ?? pendingReply ?? decision.say ?? "Done"
                trace?.ending = "done"
                if verified || replayed { verifiedNow() }
                if let moves = learning, verified || replayed, let startApp {
                    remember(goal, app: startApp, moves: moves, known: known, replayed: replayed, final: look,
                             repaired: replayResult?.problem != nil)
                }
                return
            case .ask:
                outcome = "Asked"
                trace?.ending = "asked"
                return
            case .continue:
                // Tutorials wait on the learner; only acting tasks can stall.
                stalled = taskMode != .teach && !Self.madeProgress(results) ? stalled + 1 : 0
                if stalled >= Self.stallRounds {
                    outcome = "Stalled"
                    fail("Nothing on screen changed for \(Self.stallRounds) turns, so Kumoro stopped. Tell it what to do next.")
                    return
                }
                if taskMode == .teach, !marks.isEmpty, !tour {
                    // A tutorial: the user does the step themselves; the next look comes once they have.
                    guard await waitForLearner(rev, gen) else {
                        if current(rev, gen) { outcome = "Tutorial ended"; clearCaption(); showReply("Tutorial ended. Ask me to walk through it again to restart.") }
                        return
                    }
                    results.append("Check the screen for the last step. If incomplete, guide the user through it again. Otherwise show the next step.")
                } else if !endedWithFeedWait(decision) {
                    if decision.steps.contains(where: Self.navigates) { await waitForQuiet(min: 250, max: 2500) }
                    else if decision.steps.contains(where: \.changesComputer) {
                        await waitForQuiet(min: 80, max: 700, actedAt: Self.responseSeen(results) ? lastActionAt : nil)
                    }
                    else { try? await Task.sleep(for: .milliseconds(50)) }
                }
            }
        }
        outcome = "Stopped after \(Self.roundCeiling) rounds"
        fail("Kumoro stopped after \(Self.roundCeiling) rounds without finishing. Tell it what to do next.")
    }

    nonisolated static func matchesApp(_ name: String, _ actual: String) -> Bool {
        let a = name.lowercased(), b = actual.lowercased()
        return a == b || (a == "chrome" && b == "google chrome")
    }

    nonisolated static func allowedSwitch(_ app: String, goal: String, scope: KumoroScope) -> Bool {
        guard case .display = scope, app.range(of: #"^[\p{L}0-9][\p{L}0-9 .-]{0,70}$"#, options: .regularExpression) != nil else { return false }
        var name = app.lowercased()
        // People say the product, not the maker: "Excel" for Microsoft Excel, "Chrome" for Google Chrome.
        for vendor in ["microsoft ", "google ", "apple ", "adobe "] where name.hasPrefix(vendor) && name.count > vendor.count + 2 {
            name = String(name.dropFirst(vendor.count))
        }
        if KumoroGate.mentions(goal, name) { return true }
        guard name.count >= 6 else { return false }
        let collapsedApp = name.filter { !$0.isWhitespace && $0 != "-" }
        let words = goal.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        return zip(words, words.dropFirst()).contains { ($0 + $1) == collapsedApp }
    }

    /// An app the user named now or earlier in this conversation, one they just said yes to, or one of `browsers`.
    func mayOpen(_ app: String, goal: String, steer: String? = nil, scope: KumoroScope, browsers: Set<String>? = nil) -> Bool {
        var said = [goal, steer].compactMap { $0 } + conversation.suffix(8).map(\.asked)
        if KumoroGate.isConfirmation(steer ?? goal), let last = conversation.last?.answered, last.hasSuffix("?") { said.append(last) }
        if (browsers ?? Self.browsers).contains(where: { Self.matchesApp(app, $0) }) { said.append(app) }
        return said.contains { Self.allowedSwitch(app, goal: $0, scope: scope) }
    }

    /// The default browser and any browser already open.
    static var browsers: Set<String> {
        let page = URL(string: "https://example.com")!, workspace = NSWorkspace.shared
        let running = Set(workspace.runningApplications.compactMap(\.bundleURL))
        let open = workspace.urlsForApplications(toOpen: page).filter(running.contains)
        return Set((open + [workspace.urlForApplication(toOpen: page)].compactMap { $0 }).map { $0.deletingPathExtension().lastPathComponent })
            .filter { !KumoroGate.terminals.contains($0.lowercased()) }
    }

    /// Once things have settled, and only if nothing new has started.
    private func askForFeedbackSometimes() {
        guard persistsMode, goal == nil, KumoroFeedback.shouldAsk() else { return }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard let self, goal == nil, phase == .ready, !isSpeaking else { return }
            KumoroToast.askForFeedback()
        }
    }

    private func finishTurn() {}

    static let maxReviews = 2

    /// Draws, streaming strokes onto the screen as they arrive, then looks and corrects (up to `maxReviews` times).
    private func artistDraw(goal: String, scope: KumoroScope, rev: Int, gen: Int, artist: KumoroPlanning) async -> String {
        let board = boardTarget(goal)
        var spoke = false
        var lastSay = ""
        var round = 0
        // A whiteboard drawing is drawn live over the spot it will take on the board (so you watch it happen), checked
        // and corrected there, then pasted once as editable shapes when it's right.
        var boardSVG: String?
        var boardFrame: CGRect?
        let boardBox = KumoroArtist.lessonViewBox
        // Drawn from life: one good look at who's sitting for it, then the camera closes and the drawing starts. Asked for and
        // in plain view, so the look goes with screenshots off too.
        var life: Data?
        if board == nil, artist.acceptsPictures, eyes.isLive {
            say = "Hold still"
            await eyes.countDown(3)
            guard current(rev, gen) else { return "Stopped" }
            life = eyes.strip()
            guard life != nil else {
                showReply("The camera closed before I could look at you. Ask me again when you’re ready.")
                return "No look at them"
            }
            UISound.land.play()
            eyes.close()
        }
        // A picture that was given a paper goes on a sheet of it; anything else is drawn straight over the screen.
        let onSheet = board == nil && paperChoice != nil
        if onSheet {
            let s = Self.lessonSheet(for: boardBox.size)
            boardFrame = s
            ink.sketch = []
            ink.sketchAt = Date()
            ink.paper = s
            followStage()
            eyes.stepAside(true)
        }
        while round <= Self.maxReviews {
            guard current(rev, gen) else { return "Stopped" }
            let pictures = sendPictures && artist.acceptsPictures
            if round > 0 && (!pictures || (!usingLocal && callCapReached)) { break }
            guard withinCallBudget() else { return "Call limit" }
            phase = .thinking
            let look: KumoroLook
            do { look = try await withLookTimeout(lookTimeout) { [looker] in try await looker(scope, pictures) } } catch {
                fail(error.localizedDescription)
                return "Couldn't see the screen"
            }
            guard current(rev, gen) else { return "Stopped" }
            if let board, boardFrame == nil {
                // Look at what's already on the board and keep clear of it.
                KumoroBoard.latestLook = look
                KumoroBoard.zoom = KumoroBoard.zoom(in: look, board: board)
                boardFrame = KumoroBoard.frame(for: boardBox, in: await boardReserve(board))
                guard current(rev, gen) else { return "Stopped" }
            }
            guard current(rev, gen) else { return "Stopped" }
            if round == 0 { ink.sketchOnLight = isLight(look.viewport.frame, look) }
            var picture = pictures && sendPictures ? look.jpeg : nil
            if pictures, sendPictures, let svg = boardSVG, let preview = KumoroBoard.preview(svg) { picture = preview.jpeg }
            if board == nil, !ink.sketch.isEmpty, let j = picture,
               let drawn = KumoroInkBuilder.composite(jpeg: j, shapes: ink.sketch, viewport: look.viewport, style: inkNow,
                                                       sheet: ink.paper, paper: sheetPaper, onLight: ink.sketchOnLight) {
                picture = drawn
            }
            let size = look.viewport.pictureSize
            if round > 0 && !sendPictures { break }
            let sitting = round == 0 ? life : nil
            if let sitting { picture = sitting }
            let prompt = (sitting == nil ? "" : KumoroArtist.fromLife + "\n\n") + (round == 0 ? (conversationNote().map { $0 + "\n\n" } ?? "") +
                                      (onSheet ? KumoroArtist.sheetPrompt(goal: goal, style: KumoroLessonStyle(paper: paperChoice, ink: inkNow))
                                               : KumoroArtist.firstPrompt(goal: goal, board: board != nil, size: size, elements: look.describe()))
                                    : KumoroArtist.reviewPrompt(board: board != nil))
            let turn = KumoroTurn(goal: goal, revision: rev, screenText: "", picture: board != nil && round == 0 ? nil : picture,
                                   pictureSize: size, recent: [], results: [], steer: nil, rawPrompt: prompt)
            callsThisSession += 1
            usage.calls += 1
            // Strokes go on the screen as they arrive (not on a whiteboard: that's pasted when the drawing is done).
            let stream = KumoroArtistStream()
            let replacing = round > 0
            let raw: String
            do {
                raw = try await artist.next(turn) { [weak self] text in
                    Task { @MainActor in
                        guard let self, self.current(rev, gen), stream.advance(text.count) else { return }
                        if let line = AppState.sayLine(text), line != lastSay, !line.lowercased().hasPrefix("done") {
                            lastSay = line; self.say = line
                            if !spoke, self.speakReplies { spoke = true; self.speakNow(line) }
                        }
                        if let svg = KumoroArtist.svg(in: text) {
                            self.phase = .pointing
                            self.streamSketch(svg, frame: boardFrame ?? look.viewport.frame,
                                              pictureSize: boardFrame == nil ? look.viewport.pictureSize : boardBox.size,
                                              replacing: replacing, stream: stream)
                        }
                    }
                }
            } catch {
                guard current(rev, gen) else { return "Stopped" }
                logModelFailure(error)
                fail(error.localizedDescription)
                return "Model error"
            }
            guard current(rev, gen) else { return "Stopped" }
            if let line = AppState.sayLine(raw + "\n"), !line.lowercased().hasPrefix("done") {
                lastSay = line; say = line
                if !spoke, speakReplies { spoke = true; speakNow(line) }
            }
            guard let svg = KumoroArtist.svg(in: raw), svg.contains("</svg>") else {
                if round > 0 { break }
                fail("The model didn’t return a complete drawing.")
                return "No drawing"
            }
            streamSketch(svg, frame: boardFrame ?? look.viewport.frame,
                         pictureSize: boardFrame == nil ? look.viewport.pictureSize : boardBox.size,
                         replacing: replacing, stream: stream, final: true)
            if board != nil {
                boardSVG = svg
                say = round == 0 ? "Checking the drawing" : "Checking the fix"
            }
            note(.step, round == 0 ? "Drew it" : "Corrected the drawing")
            Log.app.notice("kumoro artist: round \(round) shapes \(self.ink.sketch.count) board \(board != nil)")
            round += 1
            if !pictures || round > Self.maxReviews || (!usingLocal && callCapReached) { break }
            await waitForQuiet(min: 300, max: 1500)
        }
        if let board, let svg = boardSVG, current(rev, gen) {
            await waitForStrokes(rev, gen)
            guard current(rev, gen) else { return "Stopped" }
            phase = .working
            say = "Putting it on the board"
            let r = await boardPaster(svg, board, CGSize(width: 1000, height: 700))
            // The live strokes make way for the real, editable shapes now under them.
            try? await Task.sleep(for: .milliseconds(Int(350 * lessonPace)))
            ink.sketch = []
            if r.hasPrefix("FAILED") { fail("Couldn't put the drawing on the board."); return "Couldn't draw on the board" }
        }
        if !lastSay.isEmpty { reply = lastSay; note(.reply, lastSay) }
        return lastSay.isEmpty ? "Drew it" : lastSay
    }

    /// Chalk words over your apps have no paper patch behind them.
    private func overScreen(_ shapes: [DrawShape]) -> [DrawShape] {
        guard inkNow == .chalk, sheetPaper == nil else { return shapes }
        return shapes.map { var s = $0; s.bare = true; return s }
    }

    /// Adds the strokes that have arrived since the last update, each starting when it arrives (or when the one
    /// before it is finished), so the drawing builds up like a pen on paper. The first strokes of a correction
    /// replace the old drawing.
    private func streamSketch(_ svg: String, frame: CGRect, pictureSize: CGSize, replacing: Bool, stream: KumoroArtistStream,
                              final: Bool = false) {
        let shapes = overScreen(KumoroInkBuilder.sketch(svg, frame: frame, pictureSize: pictureSize, color: KumoroInkBuilder.accent, partial: !final))
        guard shapes.count > stream.drawn else { return }
        if stream.drawn == 0 {
            if replacing || ink.sketch.isEmpty || !stream.started { ink.sketch = []; ink.sketchAt = Date() }
            stream.started = true
        }
        let now = Date().timeIntervalSince(ink.sketchAt)
        var next = ink.sketch.last.map { ($0.at ?? 0) + DrawShape.strokeDuration($0.length) } ?? 0
        for var s in shapes[stream.drawn...] {
            s.at = max(now, next)
            next = s.at! + DrawShape.strokeDuration(s.length)
            ink.sketch.append(s)
        }
        stream.drawn = shapes.count
    }
    static let reviewNote = """
    CHECK YOUR DRAWING: it is in the screenshot now. Compare it with what was asked, like an artist stepping back: are parts \
    joined where they belong (head on the body, legs and tail attached), proportions and placement right, nothing \
    overlapping by mistake, faces and details recognisable, labels readable and not covering the drawing? If it's good, \
    reply {"next":"done"} with no steps. If not, send ONE corrected sketch of the WHOLE drawing (it replaces the old one) \
    with "next":"done" and say in a few words what you fixed.
    """
    /// The sketch being drawn is a correction of the last one (it replaces it on a whiteboard too).
    private var sketchReplaces = false

    /// Excalidraw open on screen while drawing: the sketch goes onto its board as real shapes (as in Kumoro), unless
    /// the request is about marking up what's on screen, or the permission doesn't let Kumoro act.
    /// Lessons and drawings have their own planner. Nil when this request isn't one (or no such planner is set up),
    /// so the ordinary loop handles it.
    private func makeWithArtist(goal: String, scope: KumoroScope, rev: Int, gen: Int) async -> String? {
        let role: KumoroPlannerRole = taskMode == .draw ? .drawing :
            (taskMode == .teach && teachStyle == .lesson ? .lesson : .control)
        guard role != .control, let artist = buildPlanner(role) else { return nil }
        guard await waitForFinal(rev, gen), withinCallBudget() else { return "Stopped" }
        await openBoardIfAsked(goal, rev, gen)
        guard current(rev, gen) else { return "Cancelled" }
        activeArtist = artist
        defer {
            artist.cancel()
            if activeArtist === artist { activeArtist = nil }
        }
        await artist.begin(goal: goal)
        guard current(rev, gen) else { return "Cancelled" }
        let outcome = role == .lesson
            ? await teachLesson(goal: goal, scope: scope, rev: rev, gen: gen, artist: artist)
            : sketchAlongChosen ? await drawAlong(goal: goal, scope: scope, rev: rev, gen: gen, artist: artist)
            : await artistDraw(goal: goal, scope: scope, rev: rev, gen: gen, artist: artist)
        if current(rev, gen), let name = artist.resolvedModel { resolvedModel = name }
        return outcome
    }

    /// Settles how this request looks: your words, then your Settings, then what the model named, then a topic rule.
    private func settleLook(paper named: KumoroPaper?, ink pen: DrawingStyle?) {
        let goal = goal ?? ""
        let surface: KumoroLessonStyle.Surface = taskMode == .teach && teachStyle != .lesson ? .screen
            : taskMode != .draw || sketchAlongChosen ? .sheet
            : AppState.drawsOverScreen(goal) || boardTarget(goal) != nil ? .screen : .picture
        // Drawn from life, it's a pencil study on paper unless something else was named.
        let life = surface == .picture && eyes.isLive
        let style = KumoroLessonStyle.choose(goal: goal, surface: surface, model: .init(paper: named ?? (life ? .sketchpad : nil), ink: pen ?? (life ? .pencil : nil)),
                                              saved: .init(paper: paper, ink: drawingStyle), teaching: taskMode == .teach, last: lastLook)
        paperChoice = style.paper
        inkChoice = style.ink
        lastLook = (goal, style)
    }

    /// The first turn of a request may choose what to make instead of acting.
    /// `lines`: the engine answers in action lines; the others get the same choice as JSON, the only form they're taught.
    static func outputNote(teachOnly: Bool, lines: Bool = true, styles: String = "") -> String {
        let kinds = (lines ? "m lesson" : "\"lesson\"") + " = drawn, spoken lesson; " + (lines ? "m tour" : "\"tour\"") + " = explain what is on the screen now; "
            + (lines ? "m tutorial" : "\"tutorial\"") + " = guide the user step by step in an app"
            + (teachOnly ? "" : "; " + (lines ? "m draw" : "\"draw\"") + " = one drawing, or marks on the screen; " + (lines ? "m live" : "\"live\"")
                + " = draw along while the user keeps talking (\"sketch while I talk\")")
        let form = lines ? "Then the whole reply is one line, one of:\n" : "Then the whole reply is {\"steps\":[],\"next\":\"done\",\"output\":KIND}, KIND one of:\n"
        let solid = ".\nFor a lesson that turns a moving 3D model, " + (lines ? "write m lesson 3d" : "add \"model\":\"3d\"")
            + ": when they say 3D, or when seeing it from all sides explains it best (an engine, an organ, a molecule, a building)."
        if teachOnly { return "CHOOSE HOW TO TEACH (never act). " + form + kinds + solid + styles }
        return """
        ACT OR TEACH? Nearly every request is an action: open Safari, search for 3D printers, play a heart surgery video, \
        fill in this form. A question with a short answer (what time is it in Tokyo, how tall is Everest) just gets that answer, \
        never a lesson. Playing, opening, finding or sending something is always an action, whatever it is about, and so is \
        anything that names an app or website to use. For those reply in the normal format above and ignore the \
        rest of this section.
        Only if the user asks YOU to explain, teach, draw or show how something is or works (explain transformers; how does an \
        engine work; draw a cat; show me the heart in 3D) do you make it yourself, without opening an app or searching. \

        """ + form + kinds + solid + styles + """

        To draw the user, or something in front of the Mac, first reply camera then continue: with its picture you choose again, then draw.
        Check the request's own verb first: open, find, search, play, send, go to, buy, fill in and the like are actions, even \
        about engines, hearts or lessons ("open the engine diagram", "find a 3D heart online"). Act on those.
        """
    }

    /// "Open the engine diagram", "find a 3D heart online": a thing to do, whatever the topic. A model that answers with
    /// a lesson was led on by the subject. Never decides what to do instead; the model is only asked again.
    nonisolated static func plainlyAnAction(_ goal: String) -> Bool {
        let g = goal.lowercased()
        return g.range(of: #"^\W*(?:(?:please|hey|ok|okay|kumoro|kumoro|can you|could you|would you|just|now)\W+)*(?:open|launch|find|search|look up|play|send|email|e-mail|message|text|go to|buy|order|download|upload|delete|rename|move|copy|paste|close|quit|type|click|fill|book|submit|save|turn (?:on|off))\b"#,
                       options: .regularExpression) != nil
            && g.range(of: #"\b(?:explain|teach|draw|sketch|illustrate|lesson (?:on|about)|walk me through|show me how)\b"#, options: .regularExpression) == nil
    }

    /// Speech while drawing along: more to draw, "done" to finish, "cancel" to drop it.
    private func hearWhileDrawing(_ text: String, _ along: KumoroSketchAlong, final: Bool) {
        let phrase = KumoroGate.normalized(text)
        if KumoroSketchAlong.cancelPhrases.contains(phrase) { stopTask("Stopped"); return }
        if KumoroSketchAlong.endPhrases.contains(phrase) { along.hear(final: ""); along.finish(); say = "Finishing the drawing"; return }
        if Self.fillers.contains(phrase) { along.hear(final: ""); return }
        note(.user, text)
        along.hear(final: text)
    }

    /// How long drawing along waits for more speech before it's done on its own.
    @ObservationIgnored var sketchAlongIdle: TimeInterval = 90

    /// "Draw a flowchart as I explain": a sheet (or the open board) stays up and every stretch of speech adds to one
    /// diagram (only the new shapes; a correction redraws it) until you say you're done or stop talking for a while.
    private func drawAlong(goal: String, scope: KumoroScope, rev: Int, gen: Int, artist: KumoroPlanning) async -> String {
        let board = boardTarget(goal)
        let vb = KumoroArtist.lessonViewBox
        var sheet: CGRect?
        if let board {
            if let look = try? await withLookTimeout(lookTimeout, { [looker] in try await looker(scope, true) }) {
                KumoroBoard.latestLook = look
                KumoroBoard.zoom = KumoroBoard.zoom(in: look, board: board)
            }
            guard current(rev, gen) else { return "Stopped" }
            await boardLessonStart(board, vb)
        } else {
            let s = Self.lessonSheet(for: vb.size)
            sheet = s
            ink.paper = s
            followStage()
            eyes.stepAside(true)
        }
        guard current(rev, gen) else { return "Stopped" }
        ink.sketch = []
        ink.sketchAt = Date()
        let along = KumoroSketchAlong(request: goal)
        sketchAlong = along
        defer { if sketchAlong === along { sketchAlong = nil } }
        showCaption("Drawing as you talk. Say “done” when you’re finished.", tag: "Live")
        var heardAt = clock()
        var additions = 0
        while current(rev, gen), !along.isDone {
            guard let words = along.take() else {
                if clock() - heardAt > sketchAlongIdle { break }
                phase = .listening
                try? await Task.sleep(for: .milliseconds(120))
                continue
            }
            heardAt = clock()
            guard withinCallBudget() else { return "Call limit" }
            phase = .thinking
            let prompt = KumoroSketchAlong.prompt(request: goal, said: along.said, new: words, current: along.svg, board: board != nil)
                + (board == nil ? "\n" + KumoroLessonStyle(paper: paperNow, ink: inkNow).artistNote : "")
            let turn = KumoroTurn(goal: goal, revision: rev, screenText: "", picture: nil, pictureSize: vb.size, recent: [],
                                   results: [], steer: nil, rawPrompt: prompt)
            callsThisSession += 1
            usage.calls += 1
            let raw: String
            do {
                raw = try await artist.next(turn) { [weak self] text in
                    Task { @MainActor in
                        guard let self, self.current(rev, gen), let line = AppState.sayLine(text) else { return }
                        self.say = line
                    }
                }
            } catch {
                guard current(rev, gen) else { return "Stopped" }
                logModelFailure(error)
                fail(error.localizedDescription)
                return "Model error"
            }
            guard current(rev, gen) else { return "Stopped" }
            if let line = AppState.sayLine(raw + "\n") { say = line }
            guard let svg = KumoroArtist.svg(in: raw), svg.contains("</svg>") else { continue }
            if KumoroSketchAlong.replaces(raw) {
                along.replace(svg)
                if board == nil {
                    ink.sketch = []
                    ink.sketchAt = Date()
                    _ = await lessonDraw(along.svg, board: nil, sheet: sheet, viewBox: vb, rev: rev, gen: gen)
                } else {
                    // An Excalidraw board keeps what's pasted: the correction goes beside it.
                    _ = await lessonDraw(svg, board: board, sheet: nil, viewBox: vb, rev: rev, gen: gen)
                }
                note(.step, "Redrew it")
            } else {
                along.add(svg)
                _ = await lessonDraw(svg, board: board, sheet: sheet, viewBox: vb, rev: rev, gen: gen)
                additions += 1
            }
            Log.app.notice("kumoro live drawing: \(additions) additions, \(along.said.count) pieces heard")
        }
        guard current(rev, gen) else { return "Stopped" }
        await waitForStrokes(rev, gen)
        clearCaption()
        let summary = additions == 0 ? "Nothing to draw yet." : "Drew it as you talked."
        if additions > 0 { trace?.ending = "done" }
        reply = summary
        note(.reply, summary)
        return summary
    }

    private func boardTarget(_ goal: String) -> ExternalBoard? {
        // Drawings and whiteboard lessons go on the board; a screen tour or tutorial marks up the screen itself.
        // A lesson opens Kumoro's own teaching sheet, even with a whiteboard on screen, unless you ask for the board.
        let lesson = taskMode == .teach && teachStyle == .lesson
        guard taskMode == .draw || (lesson && Self.asksForBoard(goal)), permission == .pauseOnRisk, scope != nil else { return nil }
        return KumoroBoard.target(goal: goal, board: boardLookup())
    }
    /// "…on Excalidraw", "…on the whiteboard": the request names the board.
    nonisolated static func asksForBoard(_ goal: String) -> Bool {
        let g = goal.lowercased()
        return ["excalidraw", "whiteboard", "white board", "on the board", "on my board", "on this board"].contains { g.contains($0) }
    }
    /// Picks the empty spot on a whiteboard for the next drawing (tests replace it).
    @ObservationIgnored var boardReserve: (ExternalBoard) async -> CGRect = { await KumoroBoard.reserveArea($0) }
    /// Opens a fresh Excalidraw board in the default browser (tests replace it; never runs outside the app).
    @ObservationIgnored var boardOpener: () -> Void = {
        guard Bundle.main.bundleIdentifier == "dev.kumoro.app", let url = URL(string: "https://excalidraw.com") else { return }
        NSWorkspace.shared.open(url)
    }

    /// "Open Excalidraw and draw a cat": when a drawing or lesson names Excalidraw and none is on screen, open one
    /// and wait for it, so the drawing goes on the board instead of over whatever is in front.
    private func openBoardIfAsked(_ goal: String, _ rev: Int, _ gen: Int) async {
        guard Self.asksForBoard(goal), permission == .pauseOnRisk, scope != nil,
              !AppState.drawsOverScreen(goal), boardLookup() == nil else { return }
        note(.step, "Opening Excalidraw")
        showCaption("Opening Excalidraw…", tag: nil)
        boardOpener()
        let deadline = Date().addingTimeInterval(12)
        while current(rev, gen), Date() < deadline {
            try? await Task.sleep(for: .milliseconds(250))
            if boardLookup() != nil {
                // Found the window; give the canvas a moment to finish loading before it's looked at.
                try? await Task.sleep(for: .milliseconds(1500 * lessonPace))
                break
            }
        }
        clearCaption()
        Log.app.notice("kumoro board: opened Excalidraw, found \(self.boardLookup() != nil)")
    }

    /// Until the strokes on the overlay have all been drawn (at most 8 seconds).
    private func waitForStrokes(_ rev: Int, _ gen: Int) async {
        guard let last = ink.sketch.map({ ($0.at ?? 0) + DrawShape.strokeDuration($0.length) }).max() else { return }
        let end = min(8, last) * lessonPace
        while current(rev, gen), Date().timeIntervalSince(ink.sketchAt) < end {
            try? await Task.sleep(for: .milliseconds(80))
        }
    }

    /// Puts a finished drawing on a whiteboard (tests replace it).
    @ObservationIgnored var boardPaster: (String, ExternalBoard, CGSize) async -> String = { svg, board, size in
        await KumoroBoard.paste(svg, onto: board, pictureSize: size)
    }
    /// Which whiteboard is on screen (tests replace it).
    var boardLookup: () -> ExternalBoard? = { ExternalBoard.onScreen() }

    /// Require both physical input and a screen response. Video, clocks and blinking
    /// carets alone must never consume a tutorial turn. "Next" requests a fresh check.
    private func waitForLearner(_ rev: Int, _ gen: Int) async -> Bool {
        guard startCapture || simulateLearner else { return false }
        let since = clock()
        phase = .pointing
        learnerInput = nil
        checkStep = false
        tutorialPaused = false
        waitingForLearner = true
        defer { if rev == revision, gen == generation { waitingForLearner = false } }
        while current(rev, gen), clock() - since < 600 {
            try? await Task.sleep(for: .milliseconds(100))
            guard current(rev, gen) else { return false }
            guard !tutorialPaused, partialTranscript.isEmpty else { continue }
            if handoff, let (step, original) = tutorialClick, let scope {
                handoff = false
                tutorialClick = nil
                waitingForLearner = false
                guard let layout = KumoroLabels(original),
                      let fresh = try? await looker(scope, false), current(rev, gen), layout.matches(fresh) else { return false }
                phase = .working
                let result = await gateAndPerform(step, fresh, rev: rev, gen: gen, strict: true, teachingHandoff: true)
                guard current(rev, gen), case .ran = result else { return false }
                return true
            }
            if checkStep { return true }
            guard let input = learnerInput, clock() - input >= 0.35,
                  let last = await memory.lastChangeAt, last >= input - 0.05,
                  learnerInput == input, !tutorialPaused, partialTranscript.isEmpty else { continue }
            await waitForQuiet(min: 100, max: 1200, quiet: 0.35)
            if learnerInput == input, !tutorialPaused, partialTranscript.isEmpty { return current(rev, gen) }
        }
        return false
    }

    private enum StepOutcome { case ran(String?), stopped(String), declined(String), stale }

    /// One step through the safety gate (pausing for the user's OK when it says so), then run.
    private func gateAndPerform(_ step: KumoroStep, _ look: KumoroLook, rev: Int, gen: Int, strict: Bool = false, layout: KumoroLabels? = nil, teachingHandoff: Bool = false,
                                beforeInput: (() -> Bool)? = nil) async -> StepOutcome {
        if !taskMode.acts, step.changesComputer, !teachingHandoff {
            // Teaching: a click becomes the next step drawn on screen, for the user to do. Anything else is refused.
            if taskMode == .teach, case .click(let at, _, _) = step {
                tutorialClick = (step, look)
                let r = await perform(.mark([KumoroMark(kind: .step, target: at, text: say.isEmpty ? nil : say)]), look: look)
                return .ran(r.map { $0 + " (teach mode: shown to the user instead of clicked)" })
            }
            return .stopped("BLOCKED: \(taskMode.title) mode never acts for the user. Show it with a mark\(taskMode == .draw ? " or sketch" : "") instead.")
        }
        guard current(rev, gen), !composerState.isOwned, !takeoverFrozen,
              !startCapture || (!ScreenPrivacy.paused && AXIsProcessTrusted()) else { return .stale }
        // The plan was made before the user touched the mouse or keyboard: drop it and look again.
        if userHold.needsCheck {
            guard await waitForUser(rev, gen) else { return .stale }
            userHold.looked()
            return .stopped(Self.stalePrefix + Self.userInputNote)
        }
        var look = look
        if step.isScreenshotAction {
            guard let scope, !startCapture || (look.anchor?.window != nil && look.anchor?.drift(to: anchorNow(), strict: true) == nil) else {
                return .stopped("FAILED: The screenshot window changed.")
            }
            if case .pasteScreenshot = step {
                let target = inputState()
                guard let screenshot, (screenshot.scope == scope || followWindow), !screenshot.pasted,
                      !ScreenPrivacy.blocked(id: nil, name: screenshot.source, extra: ScreenPrivacy.exclusions),
                      !target.blocked, target.pid != nil, target.pid == look.anchor?.pid, target.window == look.anchor?.window,
                      target.focus != 0, ["AXTextArea", "AXTextField", "AXComboBox"].contains(target.focusRole),
                      !KumoroInputGuard.isFindField(role: target.focusRole, label: target.focusLabel) else {
                    return .stopped("BLOCKED: Focus the intended editable draft in the shared destination first. Never paste twice.")
                }
                look.imagePaste = KumoroImagePaste(png: screenshot.png, target: target)
            }
        }
        var ctx = context(step, look)
        if look.requestedNotesPaste, let paste = look.imagePaste, paste.target.focusRole == "AXTextArea",
           let pid = paste.target.pid, NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "com.apple.Notes" {
            ctx.requestedNotesPaste = true
        }
        if let target = look.keyboardTarget, case .key(let keys) = step {
            ctx.label = [target.app, ctx.label, keys].filter { !$0.isEmpty }.joined(separator: " · ")
        }
        var verdict = KumoroGate.check(step, ctx, permission: permission)
        // R13: a planner-chosen site must come from the user's words (goal or typed correction), never page text.
        if case .allow = verdict, case .openURL(let u) = step,
           let why = KumoroGate.unrequestedDestination(u, goal: goal ?? "") {
            verdict = .pause(why)
        }
        if look.imagePaste != nil, case .pause = verdict {
            ctx.label = "Screenshot from " + (screenshot?.source ?? "this session")
        }
        if layout?.grid == true, case .allow = verdict {
            verdict = .pause("I can’t verify the control at this grid position.")
        }
        let risky: Bool
        if case .pause = KumoroGate.check(step, ctx, permission: .pauseOnRisk) { risky = true } else { risky = false }
        if risky && consequentialAttempted {
            fail("I already attempted a sensitive action. Check the result before requesting another.")
            return .declined("Do not repeat a sensitive action.")
        }
        switch verdict {
        case .block(let why):
            note(.warning, why)
            return .stopped("BLOCKED by the host: \(why)")
        case .pause(let flagged):
            var why = flagged
            var cleared = false
            // An everyday risky step the user plainly asked for: a quick check instead of stopping to ask.
            // Anything the user said over the task may be about this very step, so then they're asked.
            if risky, permission == .pauseOnRisk, autoReview, !heardThisTask, talkedOverAt == nil,
               let request = goal, request.count <= KumoroSafetyReview.longestRequest,
               KumoroSafetyReview.eligible(step, window: look.window),
               KumoroSafetyReview.eligible(reason: flagged, label: ctx.label, app: look.app,
                                            page: look.window + " " + (look.url ?? ""), nearby: nearby(step, look)) {
                let focus = startCapture ? inputState().focus : nil
                let review = await reviewSafety(step, look, ctx, flagged, request: request)
                guard current(rev, gen) else { return .stale }
                // The user clicked or typed during the check: the step may now act on something else. Look again.
                if userHold.needsCheck {
                    guard await waitForUser(rev, gen) else { return .stale }
                    userHold.looked()
                    return .stopped(Self.stalePrefix + Self.userInputNote)
                }
                switch review {
                case .allow where heardThisTask || talkedOverAt != nil:
                    why = "You said something while this was being checked."
                case .allow where startCapture && inputState().focus != focus:
                    return .stopped(Self.stalePrefix + "The focus moved during the safety check. No input sent. Look again before acting.")
                case .unclear: why = KumoroSafetyReview.unsure
                case .allow:
                    cleared = true
                    note(.step, "Safety check passed: " + describe(step, look))
                    phase = .working
                case .ask(let concern):
                    why = concern
                }
            }
            if !cleared {
                let detail = [look.app, ctx.label, risky ? goal : nil].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
                let ok = await waitForApproval(KumoroApproval(step: step, reason: why, label: detail))
                guard current(rev, gen) else { return .stale }
                phase = .working
                if !ok {
                    note(.warning, "Declined")
                    return .declined("The user declined: \(describe(step, look)). Don't retry it unless they ask.")
                }
            }
        case .allow:
            break
        }
        if case .pause = verdict {
            if startCapture { capture.invalidate() }
            if let layout = layout ?? (startCapture && step.sendsInput && !look.elements.isEmpty ? KumoroLabels(look) : nil) {
                guard let scope, let fresh = try? await looker(scope, false), current(rev, gen),
                      layout.stillTargets(step, in: fresh) else {
                    guard current(rev, gen) else { return .stale }
                    metrics.staleStops += 1
                    return .stopped(Self.stalePrefix + "The target changed during approval. No input sent. Look again before acting.")
                }
            }
            if startCapture && step.sendsInput && look.anchor == nil && look.keyboardTarget == nil { return .stale }
        }
        guard current(rev, gen), !composerState.isOwned, !takeoverFrozen, layout == nil || numbersEnabled,
              !startCapture || (!ScreenPrivacy.paused && AXIsProcessTrusted()),
              permission != .observeOnly || !step.changesComputer else { return .stale }
        if let target = look.keyboardTarget {
            guard keyboardTarget(target.scope) == target, permission != .observeOnly else {
                return .stopped("Focus or permission changed. Shortcut stopped.")
            }
        }
        // Final check: input planned from a reading only goes to the app and window that reading saw.
        let nowAnchor = anchorNow()
        if step.sendsInput, let anchor = look.anchor,
           let reason = anchor.drift(to: nowAnchor, strict: strict) {
            let allowFindBar: Bool = {
                guard let now = nowAnchor, KumoroInputGuard.usesFindBar(step), now.pid == anchor.pid, !strict || anchor.title == now.title || now.title.isEmpty else { return false }
                let s = inputState()
                return s.pid == anchor.pid && KumoroInputGuard.isFindField(role: s.focusRole, label: s.focusLabel)
            }()
            if !allowFindBar {
                note(.warning, reason)
                metrics.staleStops += 1
                return .stopped(Self.stalePrefix + reason + " No input sent. Look again before acting.")
            }
        }
        if let layout, startCapture, !layout.ownsTargets(of: step, in: look) { return .stale }
        guard beforeInput?() != false else { return .stopped("The target or clipboard changed. Input stopped.") }
        if let paste = look.imagePaste {
            guard paste.target == inputState() else { return .stopped("FAILED: The draft changed during approval.") }
            screenshot?.pasted = true
        }
        if risky { consequentialAttempted = true }
        let applying = clock()
        if step.sendsInput && trace?.targetReadyAt == nil { trace?.targetReadyAt = applying }
        let r = await perform(step, look: look)
        guard current(rev, gen) else { return .stale }
        if userHold.stale, step.changesComputer {
            // The user's input landed while this step was being sent: it may be only partly done.
            return .stopped(Self.stalePrefix + "You used the mouse or keyboard while this step was being sent, so it was cut short and may be only partly done. "
                            + Self.userInputNote)
        }
        let applied = clock()
        trace?.recordSpan(start: applying, end: applied)
        if step.changesComputer && trace?.applyAt == nil { trace?.applyAt = applied }
        if let r, r.hasPrefix("FAILED") { trace?.failed += 1; return .stopped(r) }
        return .ran(r)
    }

    static let stalePrefix = "STALE: "
    static let userInputNote = "The user used the mouse or keyboard while Kumoro was working, then stopped. No input was sent for the old plan. Look at the screen again before acting; keep what the user did."

    private func learn(_ step: KumoroStep, _ look: KumoroLook, _ goal: String, _ moves: inout [KumoroRoutine.Move]?) {
        guard moves != nil else { return }
        switch KumoroMuscle.move(for: step, look: look, goal: goal) {
        case .none: moves = nil                       // can't be replayed safely: don't learn this goal
        case .some(.none): break
        case .some(.some(var m)):
            if m.op == .key, let keys = m.keys, let scope, let target = look.keyboardTarget ?? keyboardTarget(scope),
               target.app == look.app {
                let menu = menuCache?.target == target ? menuCache?.menu ?? KumoroMenu() : KumoroMenu()
                m.command = KumoroMuscle.command(for: keys, bundle: target.bundle, menu: menu)
            }
            moves?.append(m)
            if (moves?.count ?? 0) > KumoroMuscle.maxMoves { moves = nil }
        }
    }

    private func remember(_ goal: String, app: String, moves: [KumoroRoutine.Move], known: KumoroRoutine?, replayed: Bool,
                          final: KumoroLook? = nil, repaired: Bool = false) {
        guard moves.contains(where: { $0.op != .wait }) else { return }
        var r = KumoroRoutine(goal: KumoroMuscle.normalize(goal), app: app, moves: moves)
        if let final {
            let role = startCapture ? Self.focusedElement()?.role : nil
            r.check = KumoroMuscle.check(goal: goal, app: final.app, window: final.window, focusRole: role)
        }
        if let known {
            r.learned = known.learned
            r.uses = known.uses + (replayed ? 1 : 0)
            r.lastUsed = replayed ? Date() : known.lastUsed
            r.localPasses = known.localPasses
            r.repairs = (known.repairs ?? 0) + (repaired ? 1 : 0)
        }
        KumoroMuscle.save(r, muscleStore)
        muscleVersion += 1
    }

    struct Replay {
        var ran = 0
        var declined = false
        var note: String?
        /// Why the replay stopped early, or why its completion check failed.
        var problem: String?
        /// Every step ran and the stored check passed locally.
        var confirmed = false
    }

    /// Replays a learned goal: one quick look per step (no picture, no model), each step through the gate.
    /// Shortcuts are resolved again from the live menu, so a remapped binding still works. Stops at the
    /// first step whose target isn't on screen; the model then carries on from the last confirmed step.
    private func replay(_ r: KumoroRoutine, scope: KumoroScope, goal: String, rev: Int, gen: Int,
                        learning: inout [KumoroRoutine.Move]?, startApp: inout String?) async -> Replay {
        var out = Replay()
        var confirmedSteps: [String] = []
        for (i, m) in r.moves.enumerated() {
            guard current(rev, gen) else { return out }
            phase = .working
            var look: KumoroLook
            do { look = try await withLookTimeout(lookTimeout) { [looker] in try await looker(scope, false) } } catch { out.problem = "couldn't read the screen"; break }
            if i == 0 {
                startApp = look.app
                // Learned in another app and it doesn't start by opening one: not the same situation, so plan normally.
                if look.app.lowercased() != r.app.lowercased(), m.op != .open, m.op != .openURL { return Replay() }
                say = "From memory"
                note(.say, "Repeating what worked last time")
            }
            var move = m
            if m.op == .key, let command = m.command {
                let target = keyboardTarget(scope)
                let menu = await menu(for: target, fresh: true)
                guard current(rev, gen) else { return out }
                guard let keys = KumoroMuscle.keys(for: m, bundle: target?.bundle ?? "", menu: menu) else {
                    out.problem = "the menu shows “\(command)” as disabled or ambiguous, so no keys were sent"
                    break
                }
                if keys != m.keys { note(.step, "“\(command)” is now \(KumoroShortcuts.display(keys))") }
                move.keys = keys
                if let target, target.app == look.app { look.keyboardTarget = target }
            }
            guard let step = KumoroMuscle.step(move, look: look) else {
                out.problem = "the next one (\(m.op.rawValue) “\((m.label ?? m.command ?? m.keys ?? m.app ?? "").prefix(40))”) isn't on screen"
                break
            }
            switch await gateAndPerform(step, look, rev: rev, gen: gen) {
            case .stale: return out
            case .declined: out.declined = true; return out
            case .stopped(let why): out.problem = why
            case .ran:
                out.ran += 1
                confirmedSteps.append(describe(step, look))
                learn(step, look, goal, &learning)
                if step.changesComputer { await waitForQuiet(min: 60, max: 600) }
                continue
            }
            break
        }
        guard out.ran > 0 else { return Replay(declined: out.declined) }
        let done = confirmedSteps.prefix(8).enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "; ")
        if let problem = out.problem {
            out.note = "MUSCLE MEMORY: Kumoro repeated \(out.ran) of \(r.moves.count) steps that worked for this goal before (\(done)); then \(problem). Carry on from the last confirmed step."
            return out
        }
        // Check the result locally when the routine stored a decisive check.
        if let check = r.check, check.decisive {
            await waitForQuiet(min: 80, max: 900)
            if let look = try? await withLookTimeout(lookTimeout, { [looker] in try await looker(scope, false) }) {
                let role = startCapture ? Self.focusedElement()?.role : nil
                if check.passes(app: look.app, window: look.window, focusRole: role) {
                    out.confirmed = true
                    return out
                }
                out.problem = "the result didn't match the last success (expected \(check.app)" + (check.title.map { ", window “\($0)”" } ?? "") + ")"
                out.note = "MUSCLE MEMORY: Kumoro repeated all \(out.ran) steps (\(done)), but \(out.problem!). Look at the screen and finish the goal."
                return out
            }
        }
        out.note = "MUSCLE MEMORY: you did this goal before, so Kumoro just repeated the \(out.ran) steps that worked. Look at the screen: if the goal is done, reply next done with no steps; otherwise carry on."
        return out
    }

    private func endedWithFeedWait(_ decision: KumoroDecision) -> Bool {
        if case .wait = decision.steps.last { return startCapture && capture.running && taskMode.acts }
        return false
    }

    private func waitForResponse(since baseline: TimeInterval, timeout: Double) async -> Bool {
        let deadline = clock() + timeout
        while !Task.isCancelled, clock() < deadline {
            if let change = await memory.lastChangeAt, change > baseline {
                if clock() - change >= 0.045 { capture.prepareText() }
                if KumoroResponse.settled(since: baseline, change: change, now: clock()) { return true }
            }
            try? await Task.sleep(for: .milliseconds(15))
        }
        return false
    }

    /// After acting: waits until the screen stops changing (no changed frame for `quiet` seconds), at least `min`
    /// and at most `max` milliseconds. Replaces fixed pauses, so a quick change costs ~0.2 s and a slow page
    /// still gets time to settle. `actedAt`: when the last action was sent, given only when its effect was already
    /// confirmed, so quiet time counts from the change itself instead of starting over.
    func waitForQuiet(min: Int, max: Int, quiet: Double = 0.18, actedAt: TimeInterval? = nil) async {
        let start = clock()
        let prepare = startCapture && capture.running && taskMode.acts && quiet == 0.18
        let headStart = prepare ? Swift.min(45, min) : 0
        try? await Task.sleep(for: .milliseconds(min - headStart))
        guard startCapture else { return }
        if prepare {
            capture.prepareText()
            try? await Task.sleep(for: .milliseconds(headStart))
        }
        while !Task.isCancelled, clock() - start < Double(max) / 1000 {
            let last = await memory.lastChangeAt ?? 0
            // Once the feed has seen the response, two quiet feed intervals
            // suffice for ordinary control. Keep deliberate lesson waits intact.
            if prepare && clock() - last >= 0.045 { capture.prepareText() }
            if Self.settled(now: clock(), start: start, last: last, actedAt: actedAt, prepare: prepare,
                            fast: mouseSpeed >= 4, quiet: quiet) { return }
            try? await Task.sleep(for: .milliseconds(15))
        }
    }

    nonisolated static func settled(now: TimeInterval, start: TimeInterval, last: TimeInterval, actedAt: TimeInterval?,
                                    prepare: Bool, fast: Bool, quiet: Double) -> Bool {
        if prepare, let actedAt, last > actedAt { return now - last >= 0.09 }
        return now - Swift.max(last, start) >= (prepare && (last > start || fast) ? 0.09 : quiet)
    }

    /// Every step's effect was read back from the control itself, not guessed from pixels.
    nonisolated static func responseSeen(_ results: [String]) -> Bool {
        let steps = results.filter { !$0.hasPrefix("CHECK:") }
        return !steps.isEmpty && steps.allSatisfy {
            ($0.contains("· confirmed:") && !$0.contains("the screen changed there")) || $0.contains("the field shows it")
        }
    }

    struct LookTimeout: LocalizedError {
        var errorDescription: String? { "Kumoro couldn't read the screen in time. Try again." }
    }

    /// The very first look can come while macOS is still preparing text recognition, so it gets longer.
    nonisolated static func lookLimit(_ limit: Double, ready: Bool) -> Double { ready || limit < 15 ? limit : 60 }

    /// A look that never returns must not leave Kumoro "Thinking" forever. (A task group would wait for the stuck
    /// child, so this races two unstructured tasks and takes whichever finishes first.)
    private func withLookTimeout(_ limit: Double, _ body: @escaping @MainActor () async throws -> KumoroLook) async throws -> KumoroLook {
        let seconds = Self.lookLimit(limit, ready: ScreenGuide.ready)
        final class Once: @unchecked Sendable {
            private let lock = NSLock()
            private var done = false
            func claim() -> Bool { lock.withLock { if done { return false }; done = true; return true } }
        }
        let once = Once()
        var work: Task<Void, Never>?
        var timer: Task<Void, Never>?
        defer { work?.cancel(); timer?.cancel() }
        return try await withCheckedThrowingContinuation { (c: CheckedContinuation<KumoroLook, Error>) in
            work = Task { @MainActor in
                do { let l = try await body(); if once.claim() { c.resume(returning: l) } }
                catch { if once.claim() { c.resume(throwing: error) } }
            }
            timer = Task {
                try? await Task.sleep(for: .seconds(seconds))
                if once.claim() { c.resume(throwing: LookTimeout()) }
            }
        }
    }

    private func context(_ step: KumoroStep, _ look: KumoroLook) -> KumoroGate.Context {
        var ctx = KumoroGate.Context(app: look.app, url: look.url)
        ctx.systemPrompt = KumoroGate.showsSystemPrompt(look.elements.map(\.text))
        let target: KumoroTarget? = switch step {
        case .click(let t, _, _): t
        case .type(let t, _, _): t
        case .scroll(let t, _, _): t
        case .drag(let t, _): t
        case .press(let t, _): t
        default: nil
        }
        var element: KumoroLook.Element?
        switch target {
        case .element(let id)?: element = look.element(id)
        case .point(let p)?: element = look.element(at: p)
        case nil:
            if case .type = step { element = Self.focusedElement() }
            if case .key = step, startCapture { element = Self.focusedElement() }
        }
        func label(_ e: KumoroLook.Element) -> String { e.text.replacingOccurrences(of: #"^\[[^\]]*\]\s*"#, with: "", options: .regularExpression) }
        if let e = element { ctx.label = label(e); ctx.role = e.role }
        if case .drag(_, let to) = step {
            switch to {
            case .element(let id): ctx.drop = look.element(id).map(label) ?? ""
            case .point(let p): ctx.drop = look.element(at: p).map(label) ?? ""
            }
        }
        return ctx
    }

    /// The focused control's label and role from Accessibility (for typing or keys without a target).
    static func focusedElement() -> KumoroLook.Element? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let ax = AXUIElementCreateApplication(app.processIdentifier)
        var f: CFTypeRef?
        guard AXUIElementCopyAttributeValue(ax, kAXFocusedUIElementAttribute as CFString, &f) == .success, let f else { return nil }
        let el = f as! AXUIElement
        let role = ScreenControls.str(el, kAXRoleAttribute) ?? ""
        let sub = ScreenControls.str(el, kAXSubroleAttribute) ?? ""
        let label = ScreenControls.label(el, role: role)
        let r = sub == "AXSecureTextField" || role == "AXSecureTextField" ? "secure text field" : role.replacingOccurrences(of: "AX", with: "").lowercased()
        return KumoroLook.Element(id: "focus", text: label, rect: .zero, role: r)
    }

    private func perform(_ step: KumoroStep, look: KumoroLook) async -> String? {
        if screenKept { freshScreen() }
        stepCount += 1
        if step.changesComputer { lastActionAt = clock(); waitBaseline = lastActionAt }
        if step.changesComputer, trace != nil {
            if trace?.firstAction == nil { trace?.firstAction = clock() }
            if actingLocally { trace?.local += 1 } else { trace?.model += 1 }
        }
        defer { if startCapture, case .play = step { capture.invalidate() } }
        switch step {
        case .screenshot(let rect):
            guard let scope, let image = KumoroScreenshot.capture(look, rect: rect, scope: scope) else {
                return "FAILED: Couldn’t capture that region."
            }
            savedScreenshot = nil
            screenshot = image
            note(.step, "Captured screenshot from " + image.source)
            return "Captured clean screenshot in session memory. No file path needed."
        case .copyScreenshot:
            guard let screenshot, screenshot.scope == scope,
                  !ScreenPrivacy.blocked(id: nil, name: screenshot.source, extra: ScreenPrivacy.exclusions) else { return "FAILED: Screenshot unavailable." }
            let board = NSPasteboard.general
            guard imageClipboardVersion == board.changeCount else {
                return "FAILED: The clipboard changed. Your newer copy was preserved."
            }
            board.clearContents()
            guard board.setData(screenshot.png, forType: .png), board.data(forType: .png) == screenshot.png else {
                return "FAILED: Clipboard unavailable."
            }
            note(.step, "Copied screenshot")
            return "Copied screenshot to clipboard."
        case .mark(let ms):
            phase = phase == .working ? .working : .pointing
            let new: [KumoroOverlayMark] = ms.compactMap { m in
                guard var o = overlayMark(m, look) else { return nil }
                if m.kind == .step { tutorialSteps += 1; o.number = tutorialSteps }
                return o
            }
            // A screen tour builds up its annotations, and so do the notes of one answer; everything else shows just
            // this step's.
            let labelled = taskMode.acts && new.contains { $0.kind == .circle && $0.text != nil }
            let written = !new.isEmpty && new.allSatisfy { $0.kind == .text || labelled && $0.kind == .circle }
            let adding = written && notesRevision == revision
            notesRevision = written ? revision : nil
            markSource = look.anchor
            if !adding { lightMarks = [] }
            // Anything pointed out looks like an answer does, unless you picked another pen. Teaching has its own look.
            let chalk = labelled || taskMode != .teach && inkNow == .chalk && sheetPaper == nil
            if chalk {
                for m in new {
                    if let r = m.rect, isLight(r.insetBy(dx: -60, dy: -50), look) { lightMarks.insert(m.id) }
                }
            }
            marksInChalk = chalk
            marks = adding || (taskMode == .teach && teachStyle == .tour) ? marks + new : new
            toneNotes(look)
            if written, taskMode.acts {
                // An answer beside something on screen goes by itself too. Lessons and tours keep theirs.
                // All of one answer's go together, counted from the last: a label is short, but the pill beside it takes longer to read.
                let seconds = bubbleSeconds(new.compactMap(\.text).joined(separator: " ")) * (labelled ? 3 : 1), answer = revision
                marksAway?.cancel()
                marksAway = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
                    guard let self, self.notesRevision == answer, !self.marks.isEmpty else { return }
                    self.marks = []
                }
            }
            return "Drew \(ms.count) mark\(ms.count == 1 ? "" : "s") on screen"
        case .sketch(let svg):
            if let board = boardTarget(goal ?? "") {
                return await KumoroBoard.paste(svg, onto: board, pictureSize: look.viewport.pictureSize, replacing: sketchReplaces)
            }
            ink.sketchOnLight = isLight(look.viewport.frame, look)
            let shapes = overScreen(KumoroInkBuilder.sketch(svg, frame: look.viewport.frame, pictureSize: look.viewport.pictureSize,
                                                             color: KumoroInkBuilder.accent))
            guard !shapes.isEmpty else { return "FAILED: the sketch had nothing drawable" }
            phase = phase == .working ? .working : .pointing
            ink.sketch = shapes
            ink.sketchAt = Date()
            return "Drew a sketch on screen (\(shapes.count) strokes)"
        case .cameraMark(let box, let label):
            guard eyes.isLive else { return "FAILED: the camera isn't open." }
            return eyes.point(at: box, KumoroLines.label(label).label) ? "Marked \(label) on the live view." : "FAILED: that box isn't inside the newest, large moment of the camera picture."
        case .cameraDraw(let box, let svg):
            guard eyes.isLive else { return "FAILED: the camera isn't open." }
            return eyes.draw(svg, at: box) ? "Drawn on the live view. It moves with them and stays on until camera clear." : "FAILED: that box isn't inside the newest, large moment of the camera picture, or the SVG had nothing to draw."
        case .camera(.clear, _):
            eyes.clearMarks(all: true)
            return "Everything drawn on the live view is gone."
        case .camera(.close, _):
            eyes.close()
            return "The camera is closed."
        case .camera(.watch, let text):
            let round = KumoroRound(text), line = round.line
            guard planner?.acceptsPictures != false else { return "FAILED: this model can't see pictures. Tell them to pick one that can in Settings." }
            if !eyes.isLive, let why = await eyes.open() { return "FAILED: \(why)" }
            say = line ?? "Watching"
            if let line {
                showCaption(line)
                if speakReplies, !quiet { speakNow(line) }
            }
            defer { clearCaption() }
            eyes.clearMarks(all: false)
            guard await eyes.watch() else { return eyes.isLive ? "Nobody moved for 25 seconds. Say so and stop, or ask what they'd like." : "They closed the camera. Finish without it." }
            // Their hand first, then ours beside it, so the picture was taken before either could change.
            photo = eyes.strip()
            guard let move = round.move else { return "They moved and are holding still. The camera picture is in this turn." }
            eyes.show(move: move)
            UISound.land.play()
            return "Your move, picked before you could see theirs and now on their screen: \(move). Theirs is in the camera picture in this turn."
        case .camera(.live, _):
            // Listening is on, so no name is needed: words that weren't for Kumoro were ignored before this.
            guard planner?.acceptsPictures != false else { return "FAILED: this model can't see pictures. Tell them to pick one that can in Settings." }
            say = "Opening the camera"
            if let why = await eyes.open() { return "FAILED: \(why)" }
            followStage()
            photo = eyes.strip()
            note(.step, "Opened the camera")
            return "The live camera is open, in the middle of their screen. Its picture comes with this turn and with every request until they say stop."
        case .clearMarks:
            marks = []
            return "Cleared marks"
        case .style(let bg, let text):
            if let bg, Self.validHex(bg) { overlayBackground = bg }
            if let text, Self.validHex(text) { overlayText = text }
            return "Overlay colors set"
        case .speed(let v):
            mouseSpeed = v
            return "Mouse speed set to \(v)"
        case .rule(let when, let then):
            addRule(KumoroRule(when: when.lowercased().contains("snap") ? "snap" : when, then: then))
            return "Rule saved"
        case .play(let game, let setup):
            note(.step, "Play " + game)
            if game == "replay" { return await replayRoute(setup, look: look) }
            playingRealtime = true
            defer { playingRealtime = false }
            if game == "maneuver" { return await runPlan(setup, look: look) ?? Self.noGameMatch }
            return await playRealtime(game, setup: setup, look: look) ?? Self.noGameMatch
        default:
            note(.step, describe(step, look))
            doing = Self.pillLabel(describe(step, look))
            defer { doing = "" }
            do {
                let started = clock()
                let result: String
                if case .wait(let seconds) = step, startCapture, capture.running, taskMode.acts {
                    let baseline = waitBaseline ?? started
                    waitBaseline = nil
                    let settled = await waitForResponse(since: baseline, timeout: seconds)
                    result = settled ? "Screen changed and settled" : "Wait limit reached without a settled change"
                } else {
                    // Its own task, so the user's input can cut this step short without ending the whole task.
                    let speed = mouseSpeed
                    let action = Task { @MainActor [actor] in try await actor.run(step, look: look, speed: speed) }
                    currentAction = action
                    defer { if currentAction == action { currentAction = nil } }
                    result = try await withTaskCancellationHandler { try await action.value } onCancel: { action.cancel() }
                }
                if step.changesComputer, !result.hasPrefix("FAILED") { activity.append(describe(step, look)) }
                // Only the kind of proof: titles and field text stay out of the log.
                let proof = result.hasSuffix(" · batch pending") ? "batch pending" : result.contains("the screen changed there") ? "screen changed" : result.contains("· confirmed") ? "confirmed"
                    : result.contains("nothing changed on screen") ? "screen unchanged" : result.contains("field shows it") ? "text read back"
                    : result.contains("doesn’t show") ? "text not found" : result.contains("no change") || result.contains("didn’t report") ? "no change seen" : "no check"
                // A feed wait never calls the executor, so its last route belongs to a prior input.
                let way = step.kindName == "wait" ? "" : actor.lastWay
                let ms = Int((self.clock() - started) * 1000)
                if startCapture { Log.app.notice("kumoro input: \(step.kindName, privacy: .public) in \(ms) ms, \(proof, privacy: .public)\(way.isEmpty ? "" : ", via " + way, privacy: .public)") }
                guard !Task.isCancelled else { return nil }
                if ["screen changed", "confirmed", "text read back"].contains(proof), speechTiming?.effectMs == nil {
                    let ms = speechMs
                    speechTiming?.effectMs = ms
                }
                trace?.step(step.kindName, way: way, proof: proof, ms: ms)
                return result
            } catch {
                return "FAILED: \(error.localizedDescription)"
            }
        }
    }

    private func overlayMark(_ m: KumoroMark, _ look: KumoroLook) -> KumoroOverlayMark? {
        var rect: CGRect?
        switch m.target {
        case .element(let id)?:
            if let e = look.element(id) { rect = look.viewport.global(normalized: e.rect) }
        case .point(let p)?:
            let g = look.viewport.global(p)
            rect = CGRect(x: g.x - 22, y: g.y - 22, width: 44, height: 44)
        case nil:
            // Writing with no spot of its own goes at the top left of the app, clear of its toolbar.
            let app = look.viewport.frame
            rect = m.kind == .write ? CGRect(x: app.minX + app.width * 0.06, y: app.minY + app.height * 0.14, width: 1, height: 1) : nil
        }
        if m.target != nil && rect == nil { return nil }
        return KumoroOverlayMark(kind: m.kind, rect: rect, text: m.text)
    }

    nonisolated static func validHex(_ s: String) -> Bool { s.range(of: #"^#[0-9A-Fa-f]{6}$"#, options: .regularExpression) != nil }

    /// Context for a follow-up: only for a task that changed something and finished in the last 3 minutes.
    nonisolated static func previousTaskNote(goal: String, activity: [String], ago: TimeInterval) -> String? {
        guard !activity.isEmpty, ago >= 0, ago < 180 else { return nil }
        let did = activitySummary(activity, limit: 6).joined(separator: "; ")
        return "Previous task (finished \(Int(ago)) s ago): “\(goal.prefix(160))”. It changed: \(did). "
            + "If this request refers to it (that, it, again, undo), act on those changes; undo with the app's own Undo (cmd+z) where it applies."
    }

    /// The "What I did" list: repeats merged ("Click “Play” ×3"), at most `limit` lines.
    nonisolated static func activitySummary(_ steps: [String], limit: Int = 6) -> [String] {
        var merged: [(String, Int)] = []
        for s in steps {
            if let last = merged.last, last.0 == s { merged[merged.count - 1].1 += 1 } else { merged.append((s, 1)) }
        }
        let lines = merged.map { $0.1 > 1 ? "\($0.0) ×\($0.1)" : $0.0 }
        guard lines.count > limit else { return lines }
        let rest = lines.count - (limit - 1)
        return Array(lines.prefix(limit - 1)) + ["…and \(rest) more step\(rest == 1 ? "" : "s")"]
    }

    /// "Click “Dark mode”" → "Clicking Dark mode". What's being typed stays out of the label.
    nonisolated static func pillLabel(_ step: String) -> String {
        if step.hasPrefix("Type ") { return "Typing" }
        if step.hasPrefix("Open "), let host = URL(string: String(step.dropFirst(5)))?.host() {
            return "Opening " + (host.hasPrefix("www.") ? String(host.dropFirst(4)) : host)
        }
        let plain = step.filter { !"“”".contains($0) }
        for (verb, now) in [("Double-click ", "Clicking "), ("Click ", "Clicking "), ("Press ", "Pressing "), ("Scroll ", "Scrolling "),
                            ("Open ", "Opening "), ("Drag ", "Dragging "), ("Hold ", "Holding "), ("Release ", "Releasing ")] where plain.hasPrefix(verb) {
            return now + plain.dropFirst(verb.count)
        }
        return "Working"
    }

    private func describe(_ step: KumoroStep, _ look: KumoroLook) -> String {
        func name(_ t: KumoroTarget) -> String {
            switch t {
            case .element(let id): look.element(id).map { "“\($0.text.replacingOccurrences(of: #"^\[[^\]]*\]\s*"#, with: "", options: .regularExpression).prefix(40))”" } ?? id
            case .point(let p): look.element(at: p).map { "“\($0.text.replacingOccurrences(of: #"^\[[^\]]*\]\s*"#, with: "", options: .regularExpression).prefix(40))”" } ?? "a spot on screen"
            }
        }
        switch step {
        case .screenshot, .copyScreenshot, .pasteScreenshot: return step.kindName.capitalized
        case .click(let t, _, let c): return (c > 1 ? "Double-click " : "Click ") + name(t)
        case .type(let t, let text, _): return "Type “\(text.prefix(50))”" + (t.map { " into " + name($0) } ?? "")
        case .key(let k): return "Press \(k)"
        case .hold(let k, let s): return "Hold \(k)" + (s.map { " for \(String(format: "%.2g", $0)) s" } ?? "")
        case .release(let k): return "Release \(k)"
        case .scroll(_, let d, _): return "Scroll \(d)"
        case .drag(let a, let b): return "Drag \(name(a)) to \(name(b))"
        case .press(let t, let s): return "Hold \(name(t)) for \(String(format: "%.1f", s)) s"
        case .draw(let p): return "Draw (\(p.count) points)"
        case .open(let a): return "Open \(a)"
        case .openURL(let u): return "Open \(u)"
        case .wait(let s): return "Wait \(s) s"
        case .play(let g, _): return "Play \(g)"
        default: return "Update overlay"
        }
    }

    // MARK: feedback

    /// Shows the reply as a bubble under the orb. False while a lesson is up or the session is paused.
    @discardableResult
    private func addBubble(_ text: String) -> Bool {
        replyInBubble = !text.isEmpty && ink.paper == nil && lessonLive == nil && phase != .paused
        guard replyInBubble else { return false }
        let bubble = KumoroBubble(text: text, onLight: lightUnderOrb())
        bubbles = (bubbles + [bubble]).suffix(2)
        let seconds = bubbleSeconds(text)
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            if self?.keptBubble != bubble.id { self?.dismissBubble(bubble.id) }
        }
        return true
    }

    @ObservationIgnored lazy var bubbleSeconds: (String) -> TimeInterval = { [weak self] in
        KumoroBubble.lifetime($0, didSomething: self?.activity.isEmpty == false)
    }

    /// The first words after setup, beside the open bar.
    func welcome(hears: Bool) {
        let line = hears ? "I’m listening. **Just talk, or type here.**" : "**Type here** to ask for something."
        reply = line
        addBubble(line)
    }

    /// Things to try, shown once after setup when nothing was asked yet. They go with the first request.
    private(set) var starters: [String] = []
    func offerStarters() {
        guard isActive, conversation.isEmpty else { return }
        bubbles = []
        let browser = Self.browsers.contains("Google Chrome") ? "Chrome" : "Safari"
        starters = ["Open \(browser)", "What’s on my screen?", "Teach me how a car engine works"]
    }

    /// Opening the orb brings the last reply back, now that bubbles don't wait around.
    func showLastReply() {
        if bubbles.isEmpty, goal == nil, replyInBubble, let reply { addBubble(reply) }
    }

    /// Opened to be read in full: it stays until it's clicked away or answered over.
    @ObservationIgnored private var keptBubble: UUID?
    func keepBubble(_ id: UUID) { keptBubble = id }

    func dismissBubble(_ id: UUID) { bubbles.removeAll { $0.id == id } }

    /// Whether the area just under the orb is light, from the live view or else the last look.
    private func lightUnderOrb() -> Bool {
        guard startCapture, let orb = KumoroControlController.quartzFrame else { return false }
        return isLight(CGRect(x: orb.midX - 100, y: orb.maxY, width: 380, height: 90))
    }

    /// Whether what's on screen in `region` (global points) is light: from the look's own picture when it has one, else
    /// the live view, else the last look's brightness grid. Measured on this Mac, so it works with screenshots off too.
    private func isLight(_ region: CGRect, _ look: KumoroLook? = nil) -> Bool {
        let image = look.flatMap { look in
            look.cleanFrame ?? look.jpeg.flatMap { CGImageSourceCreateWithData($0 as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) } }
        }
        let pictured = look.flatMap { look in image.flatMap { KumoroNoteInk.luminance(of: $0, viewport: look.viewport, region: region) } }
        let live = pictured ?? capture.surface.flatMap {
            KumoroNoteInk.luminance(of: $0.image, viewport: KumoroViewport(frame: $0.frame, pictureSize: $0.frame.size), region: region)
        }
        let seen = live ?? backdrop.flatMap { KumoroNoteInk.luminance(cells: $0.cells, cols: 64, rows: 48, frame: $0.frame, region: region) }
        return KumoroNoteInk.tone(luminance: seen) == .darkInk
    }

    private func showReply(_ text: String) {
        reply = text
        if addBubble(text) {
            lastExchange = Date()
            replyAsCaptions = false
            if speakReplies && !quiet { speakNow(concise ? Self.firstSentence(text) : text) }
            return
        }
        // The answer is already on screen in notes: its closing line goes under it as a caption, not in a box.
        if !notes.isEmpty, text.count <= 200, !(speakReplies && !quiet) {
            lastExchange = Date()
            replyInBubble = true
            showCaption(text, tag: nil)
            let gen = captionGen
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(6))
                guard let self, self.captionGen == gen else { return }
                self.clearCaption()
            }
            return
        }
        lastExchange = Date()
        // The speaker button alone decides: on, Kumoro talks whether you typed or spoke, and the reply plays as
        // subtitles instead of a block of text.
        replyAsCaptions = speakReplies && !quiet
        if replyAsCaptions {
            let spoken = concise ? Self.firstSentence(text) : text
            speakNow(spoken)
            playCaptions(spoken)
        }
    }

    func speakNow(_ text: String) {
        guard !quiet, !ending, !Task.isCancelled else { return }
        interruptSpeech()
        let words = Double(text.split(separator: " ").count)
        narrationEnds = Date().addingTimeInterval(min(8, 0.8 + words * 0.3) * lessonPace)
        let id = UUID()
        if speechTiming?.replyMs == nil {
            let ms = speechMs
            speechTiming?.replyMs = ms
        }
        playbackID = id
        voice?.playbackStarted(text)
        speak(text) { [weak self] in
            guard let self, self.playbackID == id else { return }
            self.playbackID = nil
            self.voice?.playbackEnded()
        }
    }

    func interruptSpeech() {
        guard isSpeaking else { return }
        if replyAsCaptions { clearCaption() }   // stopping the voice stops its subtitles
        playbackID = nil
        voice?.playbackEnded()
        stopSpeaking()
    }

    private func logModelFailure(_ error: Error) {
        guard startCapture else { return }
        Log.app.error("kumoro model failed (\(self.engine.rawValue, privacy: .public)): \(Self.loggable(error), privacy: .public)")
    }

    /// Why a model request failed, without words the model wrote: those can repeat the request or the screen.
    nonisolated static func loggable(_ error: Error) -> String {
        switch error {
        case KumoroParseError.unknownKey: "The model used an unknown field."
        case KumoroParseError.unknownOp: "The model asked for an unsupported step."
        case KumoroAPIProblem.declined: "The model declined this request."
        default: String(error.localizedDescription.prefix(240))
        }
    }

    /// ChatGPT is out of usage and Claude is installed, so the error can offer it.
    var offersClaude: Bool {
        engine == .codex && lastError?.contains(CodexSession.limitReached) == true && ClaudeCodeRunner.cli != nil
    }

    func switchToClaude() {
        engine = .claude
        bubbles.removeAll()
        clearReply()
    }

    private func fail(_ message: String) {
        guard !Task.isCancelled else { return }
        lastError = message
        reply = message
        addBubble(message)
        if voiceOn && speakReplies && phase != .paused { speakNow(message) }
        note(.warning, message)
    }

    func note(_ kind: KumoroLogLine.Kind, _ text: String) {
        log.append(KumoroLogLine(kind: kind, text: text))
        if log.count > 400 { log.removeFirst(log.count - 400) }
        // What Kumoro said and did for this request, so the next one can follow on from it.
        if goal != nil, kind == .reply || kind == .step, !text.isEmpty {
            answerParts.append(text)
            if answerParts.count > 8 { answerParts.removeFirst() }
        }
    }

    // MARK: conversation

    /// This session's exchanges, oldest first: what you asked and what Kumoro answered or did. Kept in memory only,
    /// and cleared when the session ends, so a follow-up ("and times three?", "explain that part more") makes sense.
    private(set) var conversation: [(asked: String, answered: String)] = []
    @ObservationIgnored private var answerParts: [String] = []

    private func remember(_ asked: String, outcome: String) {
        let said = answerParts.joined(separator: " ")
        answerParts = []
        conversation.append((asked, said.isEmpty ? outcome : said))
        if conversation.count > 12 { conversation.removeFirst(conversation.count - 12) }
    }

    /// The conversation so far, for the model (nil at the start of a session).
    func conversationNote() -> String? {
        guard !conversation.isEmpty else { return nil }
        func clip(_ t: String, _ most: Int = 300) -> String { t.count > most ? String(t.prefix(most)) + "…" : t }
        let lines = conversation.suffix(8).map { "- The user asked: \(clip($0.asked))\n  Kumoro: \(clip($0.answered, 900))" }
        return "EARLIER IN THIS CONVERSATION (oldest first). Use it for follow-ups (\"it\", \"that\", \"more\", \"again\", " +
            "\"the second one\"); the request below is what to do now:\n" + lines.joined(separator: "\n")
    }

    func clearReply() { interruptSpeech(); reply = nil; replyAsCaptions = false; lastError = nil; clearCaption() }

    // MARK: subtitles

    func showCaption(_ text: String, tag: String? = nil) {
        captionGen += 1
        caption = text
        captionTag = tag
    }

    func clearCaption() {
        captionGen += 1
        caption = ""
        captionTag = nil
    }

    /// A spoken reply as subtitles: a sentence (or a short piece of a long one) at a time, in step with the voice.
    private func playCaptions(_ text: String) {
        let chunks = Self.captionChunks(text)
        guard let first = chunks.first else { clearCaption(); return }
        // Publish the first sentence with the reply, even if the main queue is busy.
        showCaption(first)
        let g = captionGen
        Task { @MainActor [weak self] in
            for (index, c) in chunks.enumerated() {
                guard let self, self.captionGen == g else { return }
                if index > 0 { self.caption = c }
                let words = Double(c.split(separator: " ").count)
                try? await Task.sleep(for: .seconds(max(1.4, words / 2.6) * self.lessonPace))
            }
            try? await Task.sleep(for: .seconds(2.5 * (self?.lessonPace ?? 1)))
            guard let self, self.captionGen == g else { return }
            self.clearCaption()
        }
    }

    /// Sentences, with long ones cut into pieces of at most 14 words.
    static func captionChunks(_ text: String) -> [String] {
        let sentences = text.replacingOccurrences(of: #"([.!?])\s+"#, with: "$1\n", options: .regularExpression)
            .components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return sentences.flatMap { s -> [String] in
            let words = s.split(separator: " ")
            guard words.count > 16 else { return [s] }
            return stride(from: 0, to: words.count, by: 14).map { words[$0..<min($0 + 14, words.count)].joined(separator: " ") }
        }
    }

    /// Until the line being said is finished (or read, with the speaker off).
    private var narrationEnds = Date.distantPast
    private func waitForNarration(_ rev: Int, _ gen: Int) async {
        let deadline = Date().addingTimeInterval(30)
        while current(rev, gen), Date() < deadline, Date() < narrationEnds || (speaksLesson && isSpeaking) {
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    /// The paper a lesson is drawn on: centred on the main display, below the orb.
    static func lessonSheet(for size: CGSize) -> CGRect {
        let screen = NSScreen.screens.first?.frame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let top: CGFloat = 252, bottom: CGFloat = 60, side: CGFloat = 60   // room for the buttons above and the Space hint below
        let h = min(screen.height - top - bottom, (screen.width - 2 * side) * size.height / size.width)
        let w = h * size.width / size.height
        return CGRect(x: (screen.width - w) / 2, y: top + (screen.height - top - bottom - h) / 2, width: w, height: h)
    }

    /// "Explain transformers": Kumoro's board lesson. The artist plans the lesson and writes it step by step; each step
    /// is drawn (on a sheet over the screen, or on Excalidraw) while its one line is said, then the next.
    @ObservationIgnored private var solidLesson = false   // the model chose 3D for this request
    private func teachLesson(goal: String, scope: KumoroScope, rev: Int, gen: Int, artist: KumoroPlanning, flat: Bool = false,
                             asked waiting: (questions: [String], paused: Bool) = ([], false)) async -> String {
        let board = boardTarget(goal)
        // A whiteboard can't hold a model you turn.
        let solid = !flat && board == nil && (solidLesson || KumoroModelPrompt.wanted(goal))
        if flat { solidLesson = false }
        phase = .thinking
        say = "Planning the lesson"
        let vb = KumoroArtist.lessonViewBox
        var sheet: CGRect?
        if let board {
            if let look = try? await withLookTimeout(lookTimeout, { [looker] in try await looker(scope, true) }) {
                KumoroBoard.latestLook = look
                KumoroBoard.zoom = KumoroBoard.zoom(in: look, board: board)
            }
            guard current(rev, gen) else { return "Stopped" }
            await boardLessonStart(board, vb)
            guard current(rev, gen) else { return "Stopped" }
            ink.sketch = []
            ink.sketchAt = Date()
        } else {
            let s = Self.lessonSheet(for: vb.size)
            sheet = s
            ink.sketch = []
            ink.sketchAt = Date()
            ink.paper = s
            followStage()
            eyes.stepAside(true)
        }
        guard current(rev, gen) else { return "Stopped" }
        guard withinCallBudget() else { return "Call limit" }
        let queue = KumoroLessonQueue(awaitsModel: solid)
        let turn = KumoroTurn(goal: goal, revision: rev, screenText: "", picture: nil, pictureSize: vb.size, recent: [],
                               results: [], steer: nil,
                               rawPrompt: (conversationNote().map { $0 + "\n\n" } ?? "")
                                   + (solid ? KumoroModelPrompt.lesson(goal: goal) : KumoroArtist.lessonPrompt(goal: goal, board: board != nil))
                                   + (board == nil && !solid ? "\n" + KumoroLessonStyle(paper: paperNow, ink: inkNow).artistNote : ""))
        callsThisSession += 1
        usage.calls += 1
        let live = KumoroLessonLive()
        live.questions = waiting.questions   // asked while a 3D version was being tried
        live.paused = waiting.paused
        lessonLive = live
        defer { if lessonLive === live { lessonLive = nil } }
        let presenter = Task { @MainActor [weak self] () -> Int in
            var shown = 0
            while let self, self.current(rev, gen) {
                await self.lessonGate(live, artist: artist, board: board, sheet: sheet, viewBox: vb, rev: rev, gen: gen)
                guard self.current(rev, gen) else { break }
                if shown < queue.steps.count {
                    let step = queue.steps[shown]
                    if let scene = queue.model, self.ink.model == nil, let sheet, shown == 0 {
                        self.ink.model = KumoroModelShow(scene, on: sheet, viewBox: vb)
                        Log.app.notice("kumoro 3D model: \(scene.parts.count) parts, \(scene.motion.count) moves, \(scene.notes.count) left out")
                    }
                    live.present(step)
                    await self.presentLessonStep(step, number: shown + 1, live: live, board: board, sheet: sheet, viewBox: vb, rev: rev, gen: gen)
                    shown += 1
                } else if queue.finished { break }
                else { try? await Task.sleep(for: .milliseconds(80)) }
            }
            return shown
        }
        do {
            let raw = try await artist.next(turn) { text in Task { @MainActor in queue.update(text) } }
            queue.update(raw)
        } catch {
            queue.finished = true
            live.writing = false
            presenter.cancel()
            guard current(rev, gen) else { return "Stopped" }
            fail(error.localizedDescription)
            return "Model error"
        }
        queue.finished = true
        live.writing = false
        // The model couldn't be used: teach the same thing drawn, rather than show half an engine.
        if solid, queue.model == nil || queue.steps.isEmpty {
            presenter.cancel()
            _ = await presenter.value
            guard current(rev, gen) else { return "Stopped" }
            Log.app.notice("kumoro 3D model: not used, \(queue.problem ?? (queue.model == nil ? "no MODEL line" : "no steps"), privacy: .public)")
            return await teachLesson(goal: goal, scope: scope, rev: rev, gen: gen, artist: artist, flat: true,
                                     asked: ((live.answering.map { [$0] } ?? []) + live.questions, live.paused))
        }
        let shown = await presenter.value
        guard current(rev, gen) else { return "Stopped" }
        guard shown > 0 else {
            fail("The lesson didn't come through. Try asking again.")
            return "No lesson"
        }
        say = ""
        let last = queue.steps.last?.line ?? ""
        note(.reply, "Lesson: \(shown) steps")
        Log.app.notice("kumoro lesson: \(shown) steps, board \(board != nil)")
        // The sheet stays open for questions a little while: ask, and it's answered on the same sheet.
        let open = Date().addingTimeInterval(lessonQuestionWindow * lessonPace)
        var asked = 0
        while current(rev, gen), Date() < open || live.paused || live.listening || !live.questions.isEmpty || live.replay != nil {
            if !live.questions.isEmpty || live.replay != nil {
                asked += live.questions.count
                live.paused = false
                await lessonGate(live, artist: artist, board: board, sheet: sheet, viewBox: vb, rev: rev, gen: gen)
                continue
            }
            if live.paused { await lessonGate(live, artist: artist, board: board, sheet: sheet, viewBox: vb, rev: rev, gen: gen) }
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard current(rev, gen) else { return "Stopped" }
        if asked > 0 { Log.app.notice("kumoro lesson: answered \(asked) questions") }
        // The takeaway stays up a moment, then the subtitle goes; the drawing stays until Esc or the next request.
        let g = captionGen
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(4 * (self?.lessonPace ?? 1)))
            if let self, self.captionGen == g { self.clearCaption() }
        }
        return last.isEmpty ? "Lesson done" : last
    }

    /// Before the next step: answer questions, say a step again, or hold while paused or while you're talking.
    private func lessonGate(_ live: KumoroLessonLive, artist: KumoroPlanning, board: ExternalBoard?, sheet: CGRect?,
                            viewBox vb: CGRect, rev: Int, gen: Int) async {
        while current(rev, gen) {
            if !live.questions.isEmpty {
                let q = live.questions.removeFirst()
                live.answering = q
                defer { live.answering = nil }
                await answerLessonQuestion(q, live: live, artist: artist, board: board, sheet: sheet, viewBox: vb, rev: rev, gen: gen)
                continue
            }
            if let i = live.replay {
                live.replay = nil
                guard live.shown.indices.contains(i) else { continue }
                let step = live.shown[i]
                // Said again while what it drew is pointed at.
                let parsed = SVGDrawing.parse(step.svg, defaultColor: KumoroInkBuilder.paperInk)
                let box = parsed.shapes.reduce(CGRect.null) { $0.union($1.path.boundingRect) }
                let started = Date()
                lessonSay(step.line, tag: "Step \(i + 1)", points: box.isNull ? step.points : [box], board: board, sheet: sheet, viewBox: vb)
                let turning = step.view.flatMap { ink.model?.show($0) } ?? 0
                await lessonHold(step.line, since: started, drawing: turning, live: live, rev: rev, gen: gen)
                continue
            }
            if live.paused || live.listening {
                if live.paused, !live.pauseShown {
                    live.pauseShown = true
                    interruptSpeech()
                    showCaption("Paused.", tag: "Paused")
                }
                try? await Task.sleep(for: .milliseconds(100))
                continue
            }
            break
        }
    }

    /// "Pause", "again", "go back", "slower"…
    private func steerLesson(_ command: KumoroLessonCommand, _ live: KumoroLessonLive) {
        live.heardAt = nil
        switch command {
        case .pause: live.paused = true
        case .resume, .again, .back:
            if !live.paused || command != .resume { live.navigate(command) }
            live.paused = false
            live.pauseShown = false
        case .step(let number):
            live.go(to: number - 1)
            live.paused = false
            live.pauseShown = false
        case .slower: lessonPace = min(4, max(lessonPace, 0.3) * 1.5); showCaption("Going slower", tag: "Pace")
        case .faster: lessonPace = max(0.3, lessonPace / 1.5); showCaption("Going faster", tag: "Pace")
        case .stop: stopTask("Lesson stopped")
        }
    }

    /// A question asked mid-lesson, answered on the same sheet: said, pointed at, and sketched beside it if that helps.
    private func answerLessonQuestion(_ question: String, live: KumoroLessonLive, artist: KumoroPlanning, board: ExternalBoard?,
                                      sheet: CGRect?, viewBox vb: CGRect, rev: Int, gen: Int) async {
        interruptSpeech()
        phase = .thinking
        say = "Thinking about your question"
        showCaption("Thinking about your question…", tag: "Answer")   // your words aren't echoed back
        // The artist answers one thing at a time: let it finish writing the lesson first.
        while live.writing, current(rev, gen) { try? await Task.sleep(for: .milliseconds(100)) }
        guard current(rev, gen), withinCallBudget() else { return }
        let turn = KumoroTurn(goal: question, revision: rev, screenText: "", picture: nil, pictureSize: vb.size, recent: [],
                               results: [], steer: nil, rawPrompt: KumoroArtist.questionPrompt(question, after: live.shown, board: board != nil) + (ink.model?.questionNote ?? ""))
        callsThisSession += 1
        usage.calls += 1
        let raw: String
        do { raw = try await artist.next(turn) { _ in } } catch {
            if current(rev, gen) { showCaption("I couldn’t answer that just now. Ask again?", tag: "Answer") }
            return
        }
        guard current(rev, gen) else { return }
        let answer = KumoroArtist.answer(in: raw)
        guard !answer.say.isEmpty || answer.svg != nil else { return }
        note(.reply, answer.say)
        let started = Date()
        lessonSay(answer.say, tag: "Answer", points: answer.points, board: board, sheet: sheet, viewBox: vb)
        var drawing: Double = 0
        if let shown = ink.model { if let cue = KumoroModelReply.cue(in: raw) { drawing = shown.show(cue) } }
        else if let svg = answer.svg { drawing = await lessonDraw(svg, board: board, sheet: sheet, viewBox: vb, rev: rev, gen: gen) }
        await lessonHold(answer.say, since: started, drawing: drawing, live: live, rev: rev, gen: gen)
    }

    private func presentLessonStep(_ step: KumoroLessonStep, number: Int, live: KumoroLessonLive, board: ExternalBoard?, sheet: CGRect?,
                                   viewBox vb: CGRect, rev: Int, gen: Int) async {
        let started = Date()
        note(.step, step.line)
        answerParts.append("\(number). \(step.line)")   // so "tell me more about step 2" still means something afterwards
        lessonSay(step.line, tag: "Step \(number)", points: step.points, board: board, sheet: sheet, viewBox: vb)
        let drawing = if let cue = step.view, let shown = ink.model { shown.show(cue) }
            else { await lessonDraw(step.svg, board: board, sheet: sheet, viewBox: vb, rev: rev, gen: gen) }
        await lessonHold(step.line, since: started, drawing: drawing, live: live, rev: rev, gen: gen)
    }

    /// Says a line of the lesson (voice and subtitle) and points at what it's about.
    private func lessonSay(_ line: String, tag: String, points: [CGRect], board: ExternalBoard?, sheet: CGRect?, viewBox vb: CGRect) {
        say = line
        pointAt(points, board: board, sheet: sheet, viewBox: vb)
        if speaksLesson, !line.isEmpty { speakNow(line) }
        showCaption(line, tag: tag)
    }

    /// Draws a lesson SVG: on the sheet, or live where it goes on the board and then pasted there.
    /// Returns how long the strokes take to draw (sheet), so the line isn't cut short.
    private func lessonDraw(_ svg: String, board: ExternalBoard?, sheet: CGRect?, viewBox vb: CGRect, rev: Int, gen: Int) async -> Double {
        if board != nil {
            phase = .pointing
            var preview: Set<UUID> = []
            if let area = KumoroBoard.lesson?.area {
                let frame = KumoroBoard.frame(for: vb, in: area)
                let now = Date().timeIntervalSince(ink.sketchAt)
                var next = max(now, ink.sketch.last.map { ($0.at ?? 0) + DrawShape.strokeDuration($0.length) } ?? 0)
                for var sh in KumoroInkBuilder.sketch(svg, frame: frame, pictureSize: vb.size, color: KumoroInkBuilder.paperInk) {
                    sh.at = next
                    next += DrawShape.strokeDuration(sh.length)
                    preview.insert(sh.id)
                    ink.sketch.append(sh)
                }
                await waitForStrokes(rev, gen)
            }
            phase = .working
            _ = await boardLessonStep(svg)
            phase = .pointing
            if !preview.isEmpty {
                try? await Task.sleep(for: .milliseconds(Int(300 * lessonPace)))
                ink.sketch.removeAll { preview.contains($0.id) }
            }
            return 0
        }
        guard let sheet else { return 0 }
        phase = .pointing
        let shapes = KumoroInkBuilder.spaced(
            KumoroInkBuilder.sketch(svg, frame: sheet, pictureSize: vb.size, color: KumoroInkBuilder.paperInk),
            among: ink.sketch)
        let now = Date().timeIntervalSince(ink.sketchAt)
        var next = max(now, ink.sketch.last.map { ($0.at ?? 0) + DrawShape.strokeDuration($0.length) } ?? 0)
        for var s in shapes {
            s.at = next
            next += DrawShape.strokeDuration(s.length)
            ink.sketch.append(s)
        }
        return next - now
    }

    /// Lets a line be heard (and its strokes drawn) before going on; anything you say or ask cuts it short.
    private func lessonHold(_ line: String, since started: Date, drawing: Double, live: KumoroLessonLive, rev: Int, gen: Int) async {
        let words = Double(line.split(separator: " ").count)
        let least = max(drawing, speaksLesson ? 0 : min(6, 1.2 + words * 0.3)) * lessonPace
        let deadline = started.addingTimeInterval(30)
        while current(rev, gen), !live.interrupted, !live.advance, Date() < deadline,
              Date().timeIntervalSince(started) < least || (speaksLesson && isSpeaking) {
            try? await Task.sleep(for: .milliseconds(100))
        }
        live.advance = false
        if current(rev, gen) { pointAt([], board: nil, sheet: nil, viewBox: .zero) }
    }

    /// The teacher's pointer: a hand-drawn ring around the parts being talked about (lesson viewBox units). Drawn in
    /// the marks layer, so the lesson's own drawing is untouched; an empty list takes it away.
    private(set) var pointing: [CGRect] = []
    private func pointAt(_ boxes: [CGRect], board: ExternalBoard?, sheet: CGRect?, viewBox vb: CGRect) {
        let frame: CGRect?
        if board != nil, let area = KumoroBoard.lesson?.area { frame = KumoroBoard.frame(for: vb, in: area) } else { frame = sheet }
        guard let frame, vb.width > 1, vb.height > 1, !boxes.isEmpty else {
            if !pointing.isEmpty { pointing = []; ink.marks = [] }
            return
        }
        let sx = frame.width / vb.width, sy = frame.height / vb.height
        pointing = boxes.map {
            CGRect(x: frame.minX + ($0.minX - vb.minX) * sx, y: frame.minY + ($0.minY - vb.minY) * sy, width: $0.width * sx, height: $0.height * sy)
                .insetBy(dx: -6, dy: -6)
        }
        ink.marks = KumoroInkBuilder.shapes(pointing.map { KumoroOverlayMark(kind: .circle, rect: $0, text: nil) }, accent: KumoroInkBuilder.accent)
        ink.marksAt = Date()
    }
    func clearMarks() { marks = []; marksInChalk = false; markSource = nil }

    private var markSource: KumoroAnchor?
    func eraseMark(_ id: UUID) { marks.removeAll { $0.id == id } }

    func moveMark(_ id: UUID, dx: CGFloat, dy: CGFloat) {
        guard phase != .paused, !ScreenPrivacy.paused, let index = marks.firstIndex(where: { $0.id == id }),
              let rect = marks[index].rect else { return }
        if let source = markSource, source.drift(to: anchorNow(), strict: true) != nil {
            clearMarks()
            showReply("The marked window changed. Previous annotations were cleared.")
            return
        }
        marks[index].rect = rect.offsetBy(dx: dx, dy: dy)
    }

    // MARK: takeover, Esc, metering

    // Moving the pointer alone should never interrupt a live task.
    static let takeoverMouseEvents: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .leftMouseDragged, .scrollWheel]

    /// Space and Esc.
    private func installKeys() {
        spaceKey = KumoroSpaceKey(takes: { [weak self] in self?.spaceInterrupts ?? false },
                                   pressed: { [weak self] in self?.spacePressed() }, released: { [weak self] in self?.spaceReleased() })
        let esc: (NSEvent) -> Void = { [weak self] e in
            guard e.keyCode == 53, !e.isARepeat, e.cgEvent?.getIntegerValueField(.eventSourceUserData) != ScreenDriver.eventTag else { return }
            MainActor.assumeIsolated { self?.escape() }
        }
        if let m = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: { esc($0) }) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { e in esc(e); return e }) { monitors.append(m) }
    }

    private func installMonitors() {
        removeMonitors()
        installKeys()
        if let m = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: { [weak self] e in
            guard e.keyCode != 53, e.cgEvent?.getIntegerValueField(.eventSourceUserData) != ScreenDriver.eventTag else { return }
            MainActor.assumeIsolated { self?.userInput("typed") }
        }) { monitors.append(m) }
        if let m = NSEvent.addGlobalMonitorForEvents(matching: Self.takeoverMouseEvents, handler: { [weak self] e in
            guard e.cgEvent?.getIntegerValueField(.eventSourceUserData) != ScreenDriver.eventTag else { return }
            let action = e.type == .scrollWheel ? "scrolled" : (e.type == .leftMouseDragged ? "dragged" : "clicked")
            let at = e.cgEvent?.location   // global points, top-left origin, like the notes
            MainActor.assumeIsolated {
                // The note goes, and the click still lands in the app underneath: that's the user's input too.
                if e.type == .leftMouseDown, let at { _ = self?.dismissNote(at: at) }
                self?.userInput(action)
            }
        }) { monitors.append(m) }
        if let exec = actor as? KumoroExecutor {
            exec.onActing = { [weak self] s in
                guard let self else { return }
                self.actingUntil = max(self.actingUntil, Date().addingTimeInterval(s))
            }
        }
    }

    private func removeMonitors() {
        for m in monitors { NSEvent.removeMonitor(m) }
        monitors = []
        spaceKey?.stop()
        spaceKey = nil
    }

    @ObservationIgnored private var spaceKey: KumoroSpaceKey?

    // MARK: real-time games

    /// The last rule set run in this task, to flag an unchanged retry.
    private var lastRules: KumoroGameRules.Setup?
    /// This task's rule runs: what was tried and what the screen said, so each try builds on the closest one.
    private var ruleAttempts: [(rules: String, result: String)] = []

    /// The rule-run log for the model's next turn (the last 6 runs).
    var ruleAttemptNote: String? {
        guard !ruleAttempts.isEmpty else { return nil }
        let start = max(0, ruleAttempts.count - 6)
        let lines = ruleAttempts[start...].enumerated().map { i, a in "\(start + i + 1). Rules: \(a.rules)\n   Result: \(a.result)" }
        return "RULE ATTEMPTS (this task):\n" + lines.joined(separator: "\n") +
            "\nPick the attempt closest to the goal, keep its rules, and change only what its result says went wrong " +
            "(a rule that helped must stay). Never go back to a set that already failed the same way."
    }

    /// A live-loop click lands only on the game's own app, never on a link (it would leave the page) or a password field.
    @MainActor static func clickProblem(at point: CGPoint, pid: pid_t) -> String? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.08)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &hit) == .success, let hit else {
            return "nothing readable there"
        }
        var owner: pid_t = 0
        AXUIElementGetPid(hit, &owner)
        guard owner == pid else { return "another app" }
        var element: AXUIElement? = hit
        for _ in 0..<4 {
            guard let e = element else { break }
            let role = ScreenControls.str(e, kAXRoleAttribute) ?? ""
            let sub = ScreenControls.str(e, kAXSubroleAttribute) ?? ""
            if role == "AXLink" { return "a link" }
            if sub == "AXSecureTextField" { return "a password field" }
            var parent: CFTypeRef?
            guard AXUIElementCopyAttributeValue(e, kAXParentAttribute as CFString, &parent) == .success, let parent,
                  CFGetTypeID(parent) == AXUIElementGetTypeID() else { break }
            element = (parent as! AXUIElement)
        }
        return nil
    }

    nonisolated static func isRules(_ step: KumoroStep) -> Bool {
        if case .play("rules", _) = step { true } else { false }
    }

    nonisolated static func isHold(_ step: KumoroStep) -> Bool {
        switch step { case .hold, .release: true; default: false }
    }

    /// The fast local reflexes, described as ordinary actions. The model decides when they fit.
    nonisolated static let reflexNote = """
    REFLEXES: besides single actions, you can start a local reflex. It runs at screen speed (milliseconds per move) \
    without a turn per move, then reports what it did and you look again. Use one whenever the task needs many fast, \
    repetitive moves that a turn per move would be too slow for. It must be the last step of a reply. In action lines, write a reflex \
    without settings as a line: "p passage" or "p cues". Put any click it needs and the reflex in the SAME reply; \
    don't stop after the click to look first. Always end with the closing line. Example:
    c e12
    p passage
    continue
    {"op":"play","game":"passage"} = read the block of text shown on screen and type it in order, re-reading as new \
    lines appear (typing practice, copying a paragraph shown as text). First make sure the text is visible and the \
    page is focused (a click on the text area if it says to click to focus; restart if a results screen shows). \
    Never type such text yourself one word at a time.
    {"op":"play","game":"cues"} = keep pressing whatever key or word a changing on-screen prompt asks for.
    {"op":"play","game":"rules",...} = conditions checked every frame → keys or clicks (steering, holding, reacting).
    {"op":"play","game":"signals",...} = press a key when a color appears in a zone (lanes, timing).
    {"op":"play","game":"maneuver",...} = a timed plan of held keys, watched for failure.
    Settings for rules and held keys are described below; passage and cues need none.
    When a reflex reports it finished and the screen shows the task complete (results, a finish message), reply done \
    with the outcome. Never start the same task again unless the user asked for another round.
    """

    private static let noGameMatch = "FAILED: No matching targets for that reflex. Look at the screen and use another approach."

    /// Tests can return nil to simulate no local match.
    @ObservationIgnored var realtimePlayer: ((String) async -> String?)?

    /// Nil means there was no suitable controller. Only that case can fall back to the planner.
    func playRealtime(_ game: String, setup: KumoroGamePlan = .init(), look: KumoroLook? = nil) async -> String? {
        let result = await playRealtimeOnce(game, setup: setup, look: look)
        // Why a local controller didn't run is otherwise invisible (it falls back to slow model turns).
        if result == nil || result?.hasPrefix("FAILED") == true {
            Log.app.notice("kumoro realtime: \(game, privacy: .public) not run: \(result.map { String($0.prefix(160)) } ?? "no controller", privacy: .public)")
        }
        return result
    }

    private func playRealtimeOnce(_ game: String, setup: KumoroGamePlan, look: KumoroLook?) async -> String? {
        guard permission != .observeOnly, !ScreenPrivacy.paused else { return "FAILED: Kumoro is set to watch only." }
        if let realtimePlayer { return await realtimePlayer(game) }
        guard startCapture, let scope, let requested = KumoroGamePlan.Kind(rawValue: game) else { return nil }
        showCaption("Looking…", tag: "Reflex")
        defer { if captionTag == "Reflex", !Task.isCancelled { clearCaption() } }
        let restorePanel = KumoroControlController.yieldToGame()
        defer { restorePanel() }
        await KumoroExecutor.leaveKumoro()
        // Let the nonactivating panel resign before pinning the round. Only
        // wait for Kumoro itself. Never reactivate over a user's app switch.
        for _ in 0..<10 {
            if NSWorkspace.shared.frontmostApplication?.processIdentifier != getpid(),
               keyboardTarget(scope) != nil { break }
            if Task.isCancelled { return "FAILED: Stopped." }
            try? await Task.sleep(for: .milliseconds(20))
        }
        guard !Task.isCancelled else { return "FAILED: Stopped." }
        guard let target = keyboardTarget(scope) else {
            if case .failure(let problem) = targetProblem(scope) { return "FAILED: " + problem.message + " " + KumoroGameFocus.refocus }
            return "FAILED: Kumoro couldn’t find the focused window. " + KumoroGameFocus.refocus
        }
        guard !KumoroGate.terminals.contains(target.app.lowercased()) else {
            return "FAILED: Kumoro doesn’t run reflexes in a terminal."
        }
        // A typing test reads keys through its own (hidden) text field: that field is the game.
        // Typing visible text into the focused field is that reflex's whole job.
        let typingTest = game == "passage"
        guard typingTest || ScreenControls.focusedIsEditable() != true else {
            return "FAILED: A text field in \(target.app) has focus. " + KumoroGameFocus.refocus
        }
        guard let focus = KumoroGameFocus.current(target, measure: true) else {
            return "FAILED: Accessibility couldn’t confirm the focused document in \(target.app) (or a link, button or modifier key has focus). " + KumoroGameFocus.refocus
        }
        if let look, look.app != target.app || look.keyboardTarget != target {
            // A click just before (into the text, on Start) can leave the same app's window reported under a new id.
            // The same app is still the planned target; another app never is.
            let before = look.keyboardTarget
            Log.app.notice("kumoro realtime: target moved since the look: app \(look.app == target.app), pid \(before?.pid == target.pid), window \(before?.window ?? 0) → \(target.window)")
            guard look.app == target.app, before == nil || before?.pid == target.pid else { return "FAILED: " + KumoroGameFocus.refocus }
        }
        let area = setup.area.flatMap { look?.viewport.global(normalized: $0) }
        let profileKey = KumoroGameProfile.key(app: target.app, focus: focus)
        // A generic request uses a learned profile for this same game, when one can start without model setup.
        let kind = requested == .auto ? (gameProfiles.find(profileKey)?.directKind ?? requested) : requested
        Log.app.notice("kumoro realtime: target selected, web frame \(!focus.webFrame.isEmpty), frame width \(Int(focus.webBounds?.width ?? 0)), page width \(Int(focus.pageBounds?.width ?? 0)), kind \(kind.rawValue, privacy: .public)")
        let found: KumoroGameFinder.Found
        let selected: KumoroGamePlan.Kind
        do {
            let approved = permission
            guard let match = try await KumoroGameFinder.find(target: target, kind: kind, area: area, focus: focus, allowed: { [weak self] in
                guard let self, self.permission == approved, !ScreenPrivacy.paused, self.keyboardTarget(scope) == target,
                      let now = KumoroGameFocus.current(target) else { return false }
                return focus.matches(now) && (typingTest || ScreenControls.focusedIsEditable() != true)
            }) else {
                if kind == .typingRunner {
                    return "FAILED: No jump prompt found in \(target.app). Click inside the visible level and ask again."
                }
                return nil
            }
            (found, selected) = match
        } catch is CancellationError {
            return "FAILED: " + KumoroGameFocus.refocus
        } catch { return "FAILED: Couldn't look at the window: \(error.localizedDescription)" }
        guard !Task.isCancelled, keyboardTarget(scope) == target, let after = KumoroGameFocus.current(target), focus.matches(after) else {
            return "FAILED: " + KumoroGameFocus.refocus
        }
        let skill: KumoroRealtimeSkill
        switch selected {
        case .typingRunner:
            let runner = KumoroTypingRunner()
            runner.fit(region: found.region)
            skill = runner
        case .navigate, .alignX, .alignY, .glide, .hurdle:
            guard let player = setup.player, let palette = setup.palette else { return nil }
            skill = KumoroGameScene(kind: selected, player: player, colors: palette, controls: setup.controls)
        case .maneuver: skill = KumoroGameManeuver(setup.moves, player: setup.avatar)
        case .rules:
            guard let rules = setup.rules else { return nil }
            let r = KumoroGameRules(rules, player: setup.avatar)
            if UserDefaults.standard.bool(forKey: "kumoro.debug.replies") {
                Log.app.notice("kumoro debug rules: avatar \(String(describing: setup.avatar), privacy: .public); \(r.describe, privacy: .public)")
            }
            skill = r
        case .signals: skill = KumoroGameSignals(setup.signals)
        case .cues, .words, .falling: skill = KumoroGameText(selected)
        case .passage: skill = KumoroTypingPassage()
        case .jump, .follow, .dodge:
            guard let player = setup.player else { return nil }
            skill = KumoroGameMotion(kind: selected, player: player, controls: setup.controls)
        case .auto, .replay: return nil
        }
        let engine = KumoroRealtimeEngine(skill: skill)
        // Follow the playfield if the page reflows or the window moves: same offset as its frame or window.
        let startFrame = focus.webBounds
        let startWindow = Self.windowRect(target.window)
        engine.regionTracker = { [region = found.region] in
            if let a = startFrame, let b = KumoroGameFocus.current(target, measure: true)?.webBounds,
               abs(a.width - b.width) < 2, abs(a.height - b.height) < 2 {
                return region.offsetBy(dx: b.minX - a.minX, dy: b.minY - a.minY)
            }
            if startFrame == nil, let a = startWindow, let b = Self.windowRect(target.window) {
                return region.offsetBy(dx: b.minX - a.minX, dy: b.minY - a.minY)
            }
            return nil
        }
        let initialPermission = permission
        engine.clickGuard = { point in Self.clickProblem(at: point, pid: target.pid) }
        engine.inputBlock = { [weak self] in
            guard let self, self.permission == initialPermission, !ScreenPrivacy.paused else {
                return "Kumoro stopped because privacy or control permissions changed."
            }
            let lock = KumoroInputLock(pid: target.pid, app: target.app, window: target.window)
            if let problem = KumoroInputGuard.problem(lock, self.inputState()) {
                return problem + " " + KumoroGameFocus.refocus
            }
            guard self.keyboardTarget(scope) == target else {
                return "The active app or window changed. " + KumoroGameFocus.refocus
            }
            // Keys go to the app in front: if that's Kumoro or anything else, they'd miss the game.
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == target.pid else {
                return "\(target.app) isn't in front. " + KumoroGameFocus.refocus
            }
            guard let current = KumoroGameFocus.current(target) else {
                return "Couldn’t verify keyboard focus. " + KumoroGameFocus.refocus
            }
            guard focus.matches(current) else {
                let reason = focus.webFrame != current.webFrame ? "The focused web frame changed." : "The document changed."
                return reason + " " + KumoroGameFocus.refocus
            }
            guard typingTest || ScreenControls.focusedIsEditable() != true else {
                return "A text field has focus. " + KumoroGameFocus.refocus
            }
            return nil
        }
        // An Accessibility click works on an app behind; keys don't. Bring the game's app forward first.
        if let app = NSRunningApplication(processIdentifier: target.pid), !KumoroFront.isFront(app) {
            guard await KumoroFront.bring(app) else { return "FAILED: Couldn't bring \(target.app) to the front for the reflex." }
            guard let now = KumoroGameFocus.current(target), focus.matches(now) else { return "FAILED: " + KumoroGameFocus.refocus }
        }
        phase = .working
        showCaption("Running · \(skill.name). Esc or Space to stop.", tag: "Reflex")
        let why = await withTaskCancellationHandler {
            await engine.run(display: found.display, region: found.region, filter: found.filter)
        } onCancel: {
            engine.stop("Stopped.")
        }
        let summary = skill.summary
        Log.app.notice("kumoro realtime: \(engine.statsLine, privacy: .public); playfield moves \(engine.moves); clicks \(engine.clicks) (refused \(engine.refusedClicks)); \(summary, privacy: .public); ended: \(why, privacy: .public)")
        for e in skill.events { Log.app.notice("kumoro realtime event: \(e, privacy: .public)") }
        switch engine.outcome {
        case .failure: return "FAILED: \(why) Sent \(engine.inputCount) keys."
        case .unmatched: return nil
        case .finished: break
        }
        if let runner = skill as? KumoroTypingRunner, runner.jumps == 0, !runner.completed {
            return "FAILED: " + why + " No jump keys were sent."
        }
        if engine.inputCount > 0 { gameProfiles.learn(profileKey, kind: selected, controls: selected.visual ? setup.controls : nil) }
        let refused = engine.refusedClicks > 0 ? " \(engine.refusedClicks) clicks refused (a link, another app or a password field)." : ""
        var extra = ""
        if let rules = skill as? KumoroGameRules {
            if !rules.finalText.isEmpty { extra += " Screen text at the end: \(rules.finalText)" }
            if lastRules == rules.setup {
                extra += " These were the SAME rules as the last run. If the goal wasn't met, add or change a rule for what the screen says went wrong (a limit → keep only while under it; something to click → a click rule)."
            }
            lastRules = rules.setup
            KumoroTranscript.note("Rules ran locally: \(rules.brief)\nResult: \(why)" + (rules.finalText.isEmpty ? "" : "\nScreen at the end: \(rules.finalText)"))
            // The screen's own verdict first (it says what went wrong), then the loop's numbers.
            ruleAttempts.append((rules: rules.brief,
                                 result: String(((rules.finalText.isEmpty ? "" : "Screen: " + rules.finalText + " | ") + why).prefix(420))))
        }
        return "\(why) \(summary).\(refused)\(extra)"
    }

    nonisolated static func windowRect(_ id: CGWindowID) -> CGRect? {
        guard let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]],
              let w = list.first else { return nil }
        return KumoroWindowPick.rect(w)
    }

    /// Tests: what "listen" does after Space (the app turns the microphone on).
    @ObservationIgnored var listenHook: (() -> Void)?

    /// Space cuts in while Kumoro is talking or working (or a lesson is paused, to carry on).
    var spaceInterrupts: Bool {
        guard isActive, phase != .paused else { return false }
        if taskMode == .teach && teachStyle == .tutorial && work != nil { return false }
        return isSpeaking || work != nil
    }

    func listenFromShortcut() {
        guard isActive, phase != .paused, !ending, !ScreenPrivacy.paused else { return }
        interruptSpeech()
        if voiceOn {
            voice?.listenNow()
            UISound.listenStart.play()
        } else {
            toggleMicrophone()
        }
    }

    /// Held longer than this, Space is "I'm asking", not a tap.
    static let spaceHold: TimeInterval = 0.35
    /// Space is down over a lesson: Kumoro is listening to a question.
    private(set) var spaceHeld = false
    @ObservationIgnored private var spaceDownAt: TimeInterval = 0
    @ObservationIgnored private var pausedBeforeSpace = false
    /// The microphone was off before Space, so it goes off again after the question.
    @ObservationIgnored private var spaceOpenedMic = false
    /// What was said with Space held can arrive a moment after it's let go.
    @ObservationIgnored private var askingWithSpace = false
    @ObservationIgnored private var askWait: Task<Void, Never>?
    /// Where the mouse was on the lesson's sheet (in its viewBox) when Space went down: "what is this?".
    @ObservationIgnored private var askedAbout: String?
    /// Draw a circle with the mouse while Space is down: true starts, false ends and says where (global points). The app
    /// supplies it; tests answer for it.
    @ObservationIgnored var spaceCircle: ((Bool) -> CGRect?)?

    /// Space: stop and listen. In a lesson, a tap pauses or carries on, and holding it asks a question.
    func spacePressed() {
        guard spaceInterrupts else { return }
        interruptSpeech()
        guard let live = lessonLive, work != nil else {
            if work != nil { stopTask("Stopped (Space)") }
            if let listenHook { listenHook() } else if !voiceOn { toggleMicrophone() } else { voice?.listenNow() }
            showCaption("Listening…", tag: nil)
            return
        }
        askWait?.cancel()
        spaceHeld = true
        askingWithSpace = true
        spaceDownAt = clock()
        pausedBeforeSpace = live.paused
        askedAbout = pointOnSheet().map { " (Their mouse is on x \(Int($0.x)) y \(Int($0.y)) of the viewBox: that's what \"this\" means.)" }
        _ = spaceCircle?(true)
        steerLesson(.pause, live)
        live.pauseShown = true
        spaceOpenedMic = !voiceOn && !connectingVoice
        if let listenHook { listenHook() } else if spaceOpenedMic { toggleMicrophone() } else { voice?.listenNow() }
    }

    func spaceReleased() {
        guard spaceHeld else { return }
        spaceHeld = false
        // A click counts as a circle round that spot.
        let circled = spaceCircle?(false).flatMap(circledNote)
        if let circled { askedAbout = circled }
        guard let live = lessonLive, work != nil else { finishAsking(); return }
        guard clock() - spaceDownAt >= Self.spaceHold || circled != nil else {
            finishAsking()
            if pausedBeforeSpace { steerLesson(.resume, live) } else { live.pauseShown = false }   // the gate says "Paused"
            return
        }
        showCaption("One moment…", tag: "Your question")
        askWait = Task { [weak self] in
            // The last words are still being written down. Nothing said after all: the lesson just goes on.
            for tick in 0..<80 {
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled, let self, self.askingWithSpace else { return }
                // Circled and said nothing: the circle is the question.
                if circled != nil, tick >= 15, self.partialTranscript.isEmpty { self.submit("What is this?"); return }
                if tick >= 30, self.partialTranscript.isEmpty { break }
            }
            guard !Task.isCancelled, let self, self.askingWithSpace else { return }
            self.finishAsking()
            if let live = self.lessonLive, live.paused { self.steerLesson(.resume, live) }
        }
    }

    /// What was circled, for the teacher: the box in the drawing, or the parts of the 3D model inside it.
    private func circledNote(_ area: CGRect) -> String? {
        guard let sheet = ink.paper, !area.intersection(sheet).isNull else { return nil }
        if let model = ink.model {
            let parts = KumoroModelCanvas.parts(in: area)
            return parts.isEmpty ? nil : " (They circled \(parts.joined(separator: ", ")) on the \(model.model.title.isEmpty ? "model" : model.model.title): that's what \"this\" means.)"
        }
        let r = area.intersection(sheet), vb = KumoroArtist.lessonViewBox, sx = vb.width / sheet.width, sy = vb.height / sheet.height
        return " (They circled the part of the drawing at x \(Int((vb.minX + (r.minX - sheet.minX) * sx).rounded())) y \(Int((vb.minY + (r.minY - sheet.minY) * sy).rounded())) width \(Int((r.width * sx).rounded())) height \(Int((r.height * sy).rounded())) of the viewBox: that's what \"this\" means. POINT there.)"
    }

    private func finishAsking() {
        if spaceHeld { _ = spaceCircle?(false) }
        askWait?.cancel()
        askWait = nil
        guard askingWithSpace else { return }
        askingWithSpace = false
        spaceHeld = false
        askedAbout = nil
        if spaceOpenedMic, listenHook == nil { setVoice(false) }
        spaceOpenedMic = false
    }

    private func pointOnSheet() -> CGPoint? {
        guard let sheet = ink.paper, ink.model == nil, let mouse = CGEvent(source: nil)?.location, sheet.contains(mouse) else { return nil }
        let vb = KumoroArtist.lessonViewBox
        return CGPoint(x: vb.minX + (mouse.x - sheet.minX) / sheet.width * vb.width, y: vb.minY + (mouse.y - sheet.minY) / sheet.height * vb.height)
    }

    /// A physical Escape dismisses the floating control and stops listening.
    /// Cancel work synchronously so a pending step cannot run before end() is scheduled.
    func escape() {
        guard isActive, !ending else { return }
        let now = clock(), twice = now - lastEscape < Self.doubleEscape
        lastEscape = twice ? -.infinity : now
        guard twice else { clearScreen(); return }
        let session = generation
        stopTask()
        Task { [weak self] in
            guard let self, self.generation == session else { return }
            await self.end(reason: nil)
        }
    }

    static let doubleEscape: TimeInterval = 0.6
    @ObservationIgnored private var lastEscape = -Double.infinity

    /// Everything Kumoro is doing stops and everything it put on screen goes: lesson, drawing, marks, replies, camera.
    /// It stays open, and still listening if it was.
    private func clearScreen() {
        if phase != .paused { leaveTeaching() }
        eyes.close()
        clearMarks()
        clearReply()
        bubbles = []
        starters = []
    }

    func userInput(_ how: String) {
        labels = nil
        if composerState.isOwned {
            userSwitchedAppDuringCorrection()
            return
        }
        if approval != nil { stopTask("You took over"); return }
        if waitingForLearner { learnerInput = clock(); return }
        guard work != nil, taskMode.acts, phase == .working || phase == .thinking else { return }

        if userHold.pauses, !playingRealtime {
            let first = !userHold.paused
            userHold.input(how == "typed" ? .keys : .pointer, at: clock())
            // Whatever is being sent stops now; the task itself only waits.
            currentAction?.cancel()
            actor.releaseHeld()
            if first {
                Log.app.notice("kumoro takeover: \(how, privacy: .public), paused")
                pausedInApp = frontApp()
                pausedForUser = true
                pendingTakeoverToken &+= 1
                takeoverNotice = "Paused while you \(how == "typed" ? "type" : "use the mouse"). Kumoro carries on when you stop."
            }
            return
        }

        Log.app.notice("kumoro takeover: \(how, privacy: .public)")
        // Physical input wins, even mid-gesture: no busy-time exception for real (untagged) events.
        takeoverFrozen = true
        queueAutoStartBlocked = true
        pendingTakeoverToken &+= 1
        let tok = pendingTakeoverToken
        takeoverNotice = "You \(how), so Kumoro stopped. Tell it what to do next."
        stopTask("You took over")
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard let self, self.pendingTakeoverToken == tok else { return }
            self.takeoverNotice = nil
        }
    }

    /// Waits while the user is using the mouse or keyboard. False: the task ended (stopped, replaced, or the
    /// user kept going or moved to another app, which means they took it over).
    private func waitForUser(_ rev: Int, _ gen: Int) async -> Bool {
        while userHold.holding(at: clock()) {
            if userHold.expired(at: clock()) {
                stopTask("You kept working, so Kumoro stopped")
                return false
            }
            try? await Task.sleep(for: .milliseconds(100))
            guard current(rev, gen), !Task.isCancelled else { return false }
        }
        guard userHold.paused else { return current(rev, gen) }
        let paused = clock() - (userHold.since ?? clock())
        if let before = pausedInApp, let now = frontApp(), before != now {
            Log.app.notice("kumoro takeover: switched apps while paused")
            stopTask("You switched apps, so Kumoro stopped")
            showTakeover("You switched apps, so Kumoro stopped. Tell it what to do next.")
            return false
        }
        userHold.resumed()
        pausedForUser = false
        pausedInApp = nil
        takeoverNotice = nil
        Log.app.notice("kumoro takeover: resumed after \(Int(paused * 1000)) ms")
        return current(rev, gen)
    }

    private func clearUserHold() {
        userHold.reset()
        pausedInApp = nil
        if pausedForUser {
            pausedForUser = false
            takeoverNotice = nil
        }
    }

    private func showTakeover(_ text: String) {
        pendingTakeoverToken &+= 1
        let tok = pendingTakeoverToken
        takeoverNotice = text
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard let self, self.pendingTakeoverToken == tok else { return }
            self.takeoverNotice = nil
        }
    }

    private func startMeter() {
        meterTask?.cancel()
        meterTask = Task { [weak self] in
            var tick = 0
            var lastFrames = 0
            var lastSample = ProcessInfo.processInfo.systemUptime
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self else { return }
                guard !Task.isCancelled else { return }
                if self.startCapture, !self.marks.isEmpty, let source = self.markSource,
                   source.drift(to: self.anchorNow(), strict: true) != nil {
                    self.clearMarks()
                }
                if let labels = self.labels, self.startCapture {
                    let now = self.anchorNow()
                    let frame = labels.anchor.window.flatMap(Self.windowRect)
                    if labels.anchor.window != now?.window || labels.anchor.drift(to: now, strict: true) != nil ||
                        frame.map({ !KumoroWindowPick.close($0, labels.viewport.frame) }) != false {
                        self.labels = nil
                    }
                }
                if self.startCapture, self.phase != .paused,
                   !AXIsProcessTrusted() || !CGPreflightScreenCaptureAccess() {
                    self.pause()
                    self.lastError = "Restore Accessibility and Screen Recording, then resume."
                }
                if self.startCapture, self.phase != .paused {
                    let now = self.clock(), frames = self.capture.frames
                    let rate = Int((Double(max(0, frames-lastFrames)) / max(0.1, now-lastSample)).rounded())
                    self.feedStatus = !self.capture.running ? "On demand" : rate == 0 ? "Live · waiting for changes" : "Live · \(rate) fps"
                    lastSample = now
                    lastFrames = frames
                }
                if self.usage.day != KumoroUsage.today { self.usage = KumoroUsage() }
                if self.voiceOn && self.phase != .paused { self.usage.listeningSeconds += 1 }
                if [.thinking, .working, .pointing, .awaitingApproval].contains(self.phase) { self.usage.actingSeconds += 1 }
                tick += 1
                if tick % 15 == 0 { self.saveUsage() }
                if ScreenPrivacy.paused, self.phase != .paused, self.phase != .off {
                    let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "-"
                    Log.app.notice("kumoro paused for private app (front \(front, privacy: .public))")
                    self.pause()
                    self.lastError = ScreenPrivacy.notice + " Resume when you've left it."
                }
            }
        }
    }

    private func saveUsage() {
        guard persistsMode else { return }
        UserDefaults.standard.set(try? JSONEncoder().encode(usage), forKey: "kumoro.usage")
    }

    func deleteRule(_ id: UUID) { rules.removeAll { $0.id == id } }
    func toggleRule(_ id: UUID) { if let i = rules.firstIndex(where: { $0.id == id }) { rules[i].enabled.toggle() } }
}

/// A mark the overlay draws, in global Quartz coordinates.
struct KumoroOverlayMark: Identifiable, Equatable {
    var id = UUID()
    var kind: KumoroMark.Kind
    var rect: CGRect?
    var text: String?
    /// Tutorial step number (step marks).
    var number: Int?
}

private extension AXUIElement {
    /// The focused element's role and enabled state, for a focus-check log line.
    var focusedRole: String {
        var el: CFTypeRef?
        guard AXUIElementCopyAttributeValue(self, kAXFocusedUIElementAttribute as CFString, &el) == .success, let el,
              CFGetTypeID(el) == AXUIElementGetTypeID() else { return "none" }
        let e = el as! AXUIElement
        var enabled: CFTypeRef?
        AXUIElementCopyAttributeValue(e, kAXEnabledAttribute as CFString, &enabled)
        return (ScreenControls.str(e, kAXRoleAttribute) ?? "?") + ((enabled as? Bool) == false ? " (disabled)" : "")
    }
}
