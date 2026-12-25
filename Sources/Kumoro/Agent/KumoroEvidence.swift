import AppKit
import ApplicationServices

/// Local proof that a command did something, read from Accessibility instead of a fixed sleep
/// or a model call: which window is in front, its title, how many windows the app shows and
/// what has keyboard focus. Nothing here is stored.
struct KumoroEvidence: Equatable {
    var window: CGWindowID?
    var title: String
    var windows: Int
    var focusRole: String
    var focusLabel: String
    /// Which control has focus (CFHash of its Accessibility element; 0 if none), so the same label on a different
    /// control still counts as a change.
    var focus: Int = 0

    enum Expect: Equatable {
        /// A text field takes focus (Find, the address bar, Go to Folder, a command palette).
        case textFocus
        /// A new window, tab, sheet or document appears.
        case newSurface
        /// Anything visible to Accessibility changes. Formatting and view changes may not show.
        case anyChange

        var timeout: Double {
            switch self {
            case .textFocus, .newSurface: 0.9
            case .anyChange: 0.35
            }
        }
    }

    static let textRoles: Set<String> = ["AXTextField", "AXSearchField", "AXComboBox", "AXTextArea"]

    /// What a command should visibly do, from its spoken or menu name.
    static func expectation(for command: String) -> Expect {
        let c = command.lowercased()
        let typing = ["find", "search", "address bar", "url bar", "location bar", "select url", "command palette",
                      "go to line", "go to symbol", "go to folder", "quick open", "open quickly"]
        if typing.contains(where: c.contains), !c.contains("next"), !c.contains("previous") { return .textFocus }
        let surfaces = ["new tab", "new window", "new document", "new note", "new message", "compose", "get info",
                        "show file info", "reopen", "settings", "preferences", "new terminal", "view options"]
        if surfaces.contains(where: c.contains) { return .newSurface }
        return .anyChange
    }

    static func satisfied(_ expect: Expect, before: Self, after: Self) -> Bool {
        switch expect {
        case .textFocus:
            return textRoles.contains(after.focusRole)
                && (after.focus != before.focus || after.focusRole != before.focusRole || after.focusLabel != before.focusLabel || after.window != before.window)
        case .newSurface:
            return after.window != before.window || after.windows > before.windows || after.title != before.title
        case .anyChange:
            return after != before
        }
    }

    /// What `expect` looks like when confirmed, for the activity log and the model.
    static func describe(_ expect: Expect, after: Self) -> String {
        switch expect {
        case .textFocus: "a text field has focus"
        case .newSurface: after.title.isEmpty ? "a new window or tab is in front" : "“\(after.title.prefix(50))” is in front"
        case .anyChange: "the window changed"
        }
    }

    @MainActor static func read(pid: pid_t, app: String) -> Self {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let ax = KumoroWindowPick.focusedFrame(pid)
        let window = (try? KumoroWindowPick.choose(list, pid: pid, focused: ax?.frame, app: app).get())?[kCGWindowNumber as String] as? CGWindowID
        var role = "", label = "", id = 0
        let axApp = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(axApp, 0.08)
        var f: CFTypeRef?
        if AXUIElementCopyAttributeValue(axApp, kAXFocusedUIElementAttribute as CFString, &f) == .success,
           let f, CFGetTypeID(f) == AXUIElementGetTypeID() {
            let el = f as! AXUIElement
            role = ScreenControls.str(el, kAXRoleAttribute) ?? ""
            label = ScreenControls.label(el, role: role)
            id = Int(bitPattern: UInt(CFHash(el)))
        }
        return Self(window: window, title: ax?.title ?? "", windows: KumoroWindowPick.candidates(list, pid: pid).count,
                    focusRole: role, focusLabel: label, focus: id)
    }

    /// Polls until `expect` shows or the time is up. Returns the state when confirmed, nil otherwise.
    @MainActor static func wait(for expect: Expect, pid: pid_t, app: String, before: Self, fast: Bool = false) async -> Self? {
        let end = ProcessInfo.processInfo.systemUptime + (fast && expect == .anyChange ? 0.09 : expect.timeout)
        repeat {
            try? await Task.sleep(for: .milliseconds(30))
            if Task.isCancelled { return nil }
            let now = read(pid: pid, app: app)
            if satisfied(expect, before: before, after: now) { return now }
        } while ProcessInfo.processInfo.systemUptime < end
        return nil
    }
}

/// How Kumoro's tasks went, kept across launches: what finished verified, how fast the first
/// input came, and how much ran locally instead of through a model.
struct KumoroMetrics: Codable, Equatable {
    var tasks = 0
    var verified = 0
    var localOnly = 0
    var replayed = 0
    var modelCalls = 0
    var localActions = 0
    var modelActions = 0
    var failedSteps = 0
    var staleStops = 0
    var firstActionSeconds = 0.0
    var firstActionCount = 0
    var totalSeconds = 0.0

    /// One task in progress.
    struct Trace {
        var started: TimeInterval
        var calls: Int
        var firstAction: TimeInterval?
        var local = 0
        var model = 0
        var failed = 0
        var verified = false
        var replayed = false
        // Detail: where each turn's time went and how each step was sent and checked.
        var timing: [KumoroTurnTiming] = []
        var ending = "failed"
        var turns = 0
        var lookMs = 0
        var modelMs = 0
        var pictureBytes = 0
        var elements = 0
        var stepMs = 0
        var waitMs = 0
        var streamed = 0
        var overlapMs = 0
        var ways: [String: Int] = [:]
        var proofs: [String: Int] = [:]
        var ended: TimeInterval?
        var outcome = ""
        // Anonymous monotonic timeline fields (no raw text, titles, screenshots, or clipboard).
        var runID: String? = nil
        var revision: Int? = nil
        var route: String? = nil
        var routingRejection: String? = nil
        var uiAckAt: TimeInterval? = nil
        var routedAt: TimeInterval? = nil
        var targetReadyAt: TimeInterval? = nil
        var firstDispatchAt: TimeInterval? = nil
        var captureAxAt: TimeInterval? = nil
        var firstProviderOutputAt: TimeInterval? = nil
        var modelEndAt: TimeInterval? = nil
        var applyAt: TimeInterval? = nil
        var verifiedAt: TimeInterval? = nil
        var retries = 0
        var providerCalls: Int? = nil
        var approvalMs = 0
        var spans: [KumoroTaskTimeline.Span] = []

        mutating func recordSpan(start: TimeInterval, end: TimeInterval) {
            let s = max(0, Int(((start - started) * 1000).rounded()))
            let e = max(s, Int(((end - started) * 1000).rounded()))
            spans.append(.init(startMs: s, endMs: e))
        }

        mutating func turn(lookMs l: Int, modelMs m: Int, elements e: Int, picture: Int) {
            turns += 1; lookMs += l; modelMs += m; elements += e; pictureBytes += picture
        }

        mutating func step(_ kind: String, way: String, proof: String, ms: Int) {
            stepMs += ms
            if kind == "wait" { waitMs += ms }
            ways[way.isEmpty ? kind : way, default: 0] += 1
            proofs[proof, default: 0] += 1
        }

        func timeline() -> KumoroTaskTimeline {
            KumoroTaskTimeline(
                runID: runID,
                revision: revision,
                route: route,
                routingRejection: routingRejection,
                uiAckMs: KumoroTaskTimeline.offsetMs(from: started, to: uiAckAt),
                routedMs: KumoroTaskTimeline.offsetMs(from: started, to: routedAt),
                targetReadyMs: KumoroTaskTimeline.offsetMs(from: started, to: targetReadyAt),
                firstDispatchMs: KumoroTaskTimeline.offsetMs(from: started, to: firstDispatchAt ?? firstAction),
                captureAxMs: KumoroTaskTimeline.offsetMs(from: started, to: captureAxAt),
                firstProviderOutputMs: KumoroTaskTimeline.offsetMs(from: started, to: firstProviderOutputAt),
                modelEndMs: KumoroTaskTimeline.offsetMs(from: started, to: modelEndAt),
                applyMs: KumoroTaskTimeline.offsetMs(from: started, to: applyAt),
                verificationMs: KumoroTaskTimeline.offsetMs(from: started, to: verifiedAt),
                terminalMs: KumoroTaskTimeline.offsetMs(from: started, to: ended),
                retries: retries,
                bytes: pictureBytes,
                providerCalls: providerCalls,
                localActions: local,
                waitMs: waitMs,
                approvalMs: approvalMs,
                activeWallMs: spans.isEmpty ? KumoroTaskTimeline.offsetMs(from: started, to: ended) : KumoroTaskTimeline.mergedWallMs(spans),
                spans: spans.isEmpty ? nil : spans
            )
        }
    }

    mutating func record(_ t: Trace, calls: Int, now: TimeInterval) {
        tasks += 1
        let used = max(0, calls - t.calls)
        modelCalls += used
        if t.verified { verified += 1 }
        if used == 0, t.local > 0 { localOnly += 1 }
        if t.replayed { replayed += 1 }
        localActions += t.local
        modelActions += t.model
        failedSteps += t.failed
        if let first = t.firstAction { firstActionSeconds += max(0, first - t.started); firstActionCount += 1 }
        totalSeconds += max(0, now - t.started)
    }

    var verifiedRate: Double { tasks == 0 ? 0 : Double(verified) / Double(tasks) }
    var meanFirstAction: Double { firstActionCount == 0 ? 0 : firstActionSeconds / Double(firstActionCount) }
    var meanTask: Double { tasks == 0 ? 0 : totalSeconds / Double(tasks) }

    static let key = "kumoro.metrics"
    static func load(_ d: UserDefaults = .standard) -> Self {
        (try? JSONDecoder().decode(Self.self, from: d.data(forKey: key) ?? Data())) ?? Self()
    }
    func save(_ d: UserDefaults = .standard) { d.set(try? JSONEncoder().encode(self), forKey: Self.key) }
}
