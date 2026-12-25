import AppKit
import Carbon.HIToolbox

/// Where steps go. Real: the mouse and keyboard. Tests: a recorder.
@MainActor
protocol KumoroActing: AnyObject {
    /// Runs one validated step. Returns a short result for the next turn ("Clicked “Compose”").
    func run(_ step: KumoroStep, look: KumoroLook, speed: Double) async throws -> String
    func releaseHeld()
    func beginProofBatch(look: KumoroLook)
    func finishProofBatch() async -> String?
    func cancelProofBatch()
    var didDispatch: (() -> Void)? { get set }
    /// How the last step was delivered: "accessibility", "pointer", "keys", or "" (for the logs).
    var lastWay: String { get }
    /// Whether the model is holding keys down right now ("h w").
    var holdingKeys: Bool { get }
}

extension KumoroActing {
    var lastWay: String { "" }
    var holdingKeys: Bool { false }
    func beginProofBatch(look: KumoroLook) {}
    func finishProofBatch() async -> String? { nil }
    func cancelProofBatch() {}
    var didDispatch: (() -> Void)? { get { nil } set {} }
}

enum KumoroActError: LocalizedError {
    case noTarget(String), privateTarget, interrupted, failed(String)
    var errorDescription: String? {
        switch self {
        case .noTarget(let id): "\(id) isn't on screen any more."
        case .privateTarget: "That spot is in a private app, so Kumoro didn't touch it."
        case .interrupted: "You took over."
        case .failed(let m): m
        }
    }
}

/// Real input, posted as tagged events (so takeover detection knows they're Kumoro's), gliding at the user's
/// chosen cursor speed. Nothing here decides *whether* to act; the session and gate already did.
@MainActor
final class KumoroExecutor: KumoroActing {
    private let keys = ScreenDriver()
    private var pressOwner = Pointer.Press()
    /// Keys the model holds down ("h w"), released by "u", the task ending, takeover, focus loss or a time limit.
    let heldKeys = KumoroHeldKeys()
    var holdingKeys: Bool { heldKeys.holding }
    private(set) var lastWay = ""
    var didDispatch: (() -> Void)?
    private var batch: KumoroCalculatorBatch?

    func beginProofBatch(look: KumoroLook) { batch = KumoroCalculatorBatch(look: look) }
    func cancelProofBatch() { batch = nil }
    func finishProofBatch() async -> String? {
        let current = batch
        batch = nil
        return await current?.finish()
    }

    private func pendingProof() -> String {
        batch?.dispatched()
        return " · batch pending"
    }

    /// Marks Kumoro's own input as busy so the takeover monitor ignores it.
    var onActing: (TimeInterval) -> Void = { _ in }

    // MARK: the user's mouse

    /// Where the user left the mouse, and where Kumoro last put it.
    private var mouseHome: CGPoint?
    private var mouseAt: CGPoint?

    private func near(_ a: CGPoint, _ b: CGPoint?) -> Bool { b.map { hypot(a.x - $0.x, a.y - $0.y) < 3 } ?? false }

    /// Some clicks need the real mouse. Kumoro's own cursor flies there; the mouse only hops over for the press. It stays
    /// put between steps, because menus close and scrolling goes elsewhere when it leaves.
    private func borrowMouse(to p: CGPoint, speed: Double) async -> Bool {
        await KumoroCursorFeedback.shared.arrive(at: p, speed: speed)
        guard !Task.isCancelled else { return false }
        let here = Pointer.location
        if mouseHome == nil || !near(here, mouseAt) { mouseHome = here }
        KumoroInputTiming.current?.beginGlide()
        mouseAt = p
        return Pointer.post(.mouseMoved, p)
    }

    /// The task is over: back to where the user left it, unless they have moved it since.
    private func returnMouse() {
        defer { mouseHome = nil; mouseAt = nil }
        guard let mouseHome, near(Pointer.location, mouseAt) else { return }
        Pointer.post(.mouseMoved, mouseHome)
    }

    /// Moves a click point by how far its control moved since the look. Small, real moves only: a vanished
    /// control (empty frame), a resized one, or a jump across the screen keeps the original point.
    nonisolated static func followShift(_ p: CGPoint, was: CGRect, now: CGRect) -> CGPoint {
        guard !was.isEmpty, !now.isEmpty, abs(now.width - was.width) < 2, abs(now.height - was.height) < 2 else { return p }
        let dx = now.midX - was.midX, dy = now.midY - was.midY
        guard hypot(dx, dy) >= 3, hypot(dx, dy) <= 600 else { return p }
        return CGPoint(x: p.x + dx, y: p.y + dy)
    }

    func point(_ t: KumoroTarget, _ look: KumoroLook) throws -> CGPoint {
        switch t {
        case .element(let id):
            guard let e = look.element(id) else { throw KumoroActError.noTarget(id) }
            return look.viewport.global(look.center(e))
        case .point(let p):
            return look.viewport.global(p)
        }
    }

    func run(_ step: KumoroStep, look: KumoroLook, speed: Double) async throws -> String {
        try Task.checkCancellation()
        // Keys let go on their own (focus left the window, time limit) are reported with the next step.
        let released = heldKeys.takeNotice().map { " · " + $0 } ?? ""
        return try await perform(step, look: look, speed: speed) + released
    }

    private func perform(_ step: KumoroStep, look: KumoroLook, speed: Double) async throws -> String {
        // Kumoro's own clicks must reach the app even under its floating control.
        KumoroControlController.passThrough(true)
        defer { KumoroControlController.passThrough(false) }
        lastWay = ""
        switch step {
        case .click(let t, let button, let count):
            if button != "right", count == 1, case .element(let id) = t, let e = look.element(id), var h = e.handle {
                onActing(2)
                if h.listedLabel?.isEmpty == false, look.elements.filter({ $0.text == e.text }).count == 1 { h = await KumoroAccess.settled(h) }
                let deferred = batch?.prepare(pid: h.pid) == true
                await KumoroCursorFeedback.shared.arrive(at: CGPoint(x: h.frame.midX, y: h.frame.midY), speed: speed, wait: 0.2)
                try Task.checkCancellation()
                let choice = KumoroChoice.find(h, listed: look.elements.compactMap(\.handle))
                if let choice, choice.alreadyChosen {
                    await choice.shut()
                    lastWay = "accessibility"
                    return "Clicked \(label(t, look))" + choice.proof
                }
                let outcome: KumoroAccess.Outcome
                if h.web, KumoroAccess.way(for: h) == .focus {
                    outcome = await KumoroAccess.focus(h, didDispatch: didDispatch)
                } else {
                    outcome = await KumoroAccess.press(h, expect: deferred || choice != nil ? nil : role(t, look), fast: speed >= 4,
                                                        didDispatch: didDispatch)
                }
                switch outcome {
                case .done(let proof):
                    lastWay = "accessibility"
                    KumoroCursorFeedback.shared.tap(at: CGPoint(x: h.frame.midX, y: h.frame.midY))
                    if let choice {
                        let chosen = await choice.settle()
                        try Task.checkCancellation()
                        guard chosen else {
                            await choice.shut()
                            throw KumoroActError.failed(choice.failure)
                        }
                        return "Clicked \(label(t, look))" + choice.proof
                    }
                    return "Clicked \(label(t, look))" + (deferred ? pendingProof() : proof)
                case .skipped: break
                case .stopped(let why): throw KumoroActError.failed(why)
                }
            }
            lastWay = "pointer"
            var p = try point(t, look)
            // Pages shift while they load: follow the control to where it is now, not where the last look saw it.
            if case .element(let id) = t, let h = look.element(id)?.handle {
                p = Self.followShift(p, was: h.frame, now: ScreenControls.axFrame(h.element))
            }
            guard ScreenPrivacy.allowsPress(at: p) else { throw KumoroActError.privateTarget }
            onActing(3)
            let (_, proof) = try await press(p, button: button == "right" ? .right : .left, count: count,
                                             expect: button == "right" || count > 1 ? .anyChange : role(t, look), speed: speed)
            return "Clicked \(label(t, look))" + (count > 1 ? " ×\(count)" : "") + proof
        case .type(let t, let text, let replace):
            var proof = ""
            var focusedByAccess = false
            if let t, case .element(let id) = t, let h = look.element(id)?.handle {
                guard h.role != "AXSecureTextField" else { throw KumoroActError.privateTarget }
                await KumoroCursorFeedback.shared.arrive(at: CGPoint(x: h.frame.midX, y: h.frame.midY), speed: speed, wait: 0.2)
                try Task.checkCancellation()
                // "Typing" into a dropdown names the option to pick.
                if h.role == "AXPopUpButton" {
                    onActing(4)
                    lastWay = "accessibility"
                    switch await KumoroChoice.choose(text, in: h, didDispatch: didDispatch) {
                    case .done(let result): return "Chose “\(text.prefix(60))” in \(label(t, look))" + result
                    case .skipped(let why), .stopped(let why): throw KumoroActError.failed(why)
                    }
                }
                if KumoroAccess.way(for: h) == .focus {
                    onActing(3)
                    switch await KumoroAccess.focus(h, didDispatch: didDispatch) {
                    case .done:
                        focusedByAccess = true
                        lastWay = "accessibility"
                        switch await KumoroAccess.setValue(text, in: h, replace: replace, didDispatch: didDispatch) {
                        case .done(let result): return "Typed \(text.count) characters into \(label(t, look))" + result
                        case .stopped(let why): throw KumoroActError.failed(why)
                        case .skipped: break // Use keys in the already-focused field.
                        }
                    case .skipped: break
                    case .stopped(let why): throw KumoroActError.failed(why)
                    }
                }
            }
            if let t, !focusedByAccess {
                lastWay = "pointer"
                let p = try point(t, look)
                guard ScreenPrivacy.allowsPress(at: p) else { throw KumoroActError.privateTarget }
                onActing(3)
                // Wait for the field to take focus instead of a fixed pause; a click that focuses nothing is still
                // followed by typing (some editors don't report focus), but the result says so.
                let (under, _) = try await press(p, button: .left, count: 1, expect: nil, speed: speed)
                if let under {
                    _ = await KumoroInputGuard.waitForKeyboard(under.pid)
                    let app = NSRunningApplication(processIdentifier: under.pid)?.localizedName ?? under.owner
                    let before = KumoroEvidence.read(pid: under.pid, app: app)
                    if !(await KumoroProof.fieldFocused(pid: under.pid, app: app, before: before)) {
                        proof = " · the field didn’t report focus"
                    }
                }
            } else if t == nil {
                lastWay = "keys"
                await Self.leaveKumoro()
                try Self.focusIsIn(look.app)
                if let front = NSWorkspace.shared.frontmostApplication { _ = await KumoroInputGuard.waitForKeyboard(front.processIdentifier) }
            }
            guard let lock = KumoroInputGuard.lockFront(focus: true), !KumoroProof.secureFocus(pid: lock.pid) else {
                throw KumoroActError.failed("No app can take the typing (Kumoro or a private app is in front).")
            }
            if let t, case .element(let id) = t, let h = look.element(id)?.handle {
                guard h.pid == lock.pid, !focusedByAccess || KumoroAccess.focused(h) else {
                    throw KumoroActError.failed("The target field lost focus before typing.")
                }
            }
            let check: @MainActor () -> String? = {
                let now = KumoroInputGuard.read()
                guard let problem = KumoroInputGuard.problem(lock, now) else { return nil }
                // Type-to-edit: typing that starts on a grid moves between it and its cell editors (Tab, Return).
                return KumoroInputGuard.entersEditor(lock, now) ? nil : problem
            }
            onActing(Double(text.count) * 0.01 + 2)
            try Task.checkCancellation()
            if replace {
                try await keys.key("cmd+a")
                try? await Task.sleep(for: .milliseconds(30))
            }
            try await Self.typeFast(text, keys: keys, check: check, pid: lock.pid, didDispatch: didDispatch)
            proof += await Self.typedProof(text, pid: lock.pid, replaced: replace)
            return "Typed \(text.count) characters" + (t.map { " into \(label($0, look))" } ?? "") + proof
        case .pasteScreenshot:
            guard let paste = look.imagePaste else { throw KumoroActError.failed("Missing screenshot.") }
            onActing(2)
            try Self.focusIsIn(look.app)
            try await paste.paste(using: keys)
            didDispatch?()
            return "Screenshot paste dispatched. Verify a new image or attachment in the draft. Do not paste again or send."
        case .key(let combo):
            lastWay = "keys"
            onActing(2)
            if let system = KumoroSystemKey(combo) { return try await system.perform() }
            await Self.leaveKumoro()
            guard let presses = KumoroKeys.parse(combo), presses.allSatisfy({
                guard let key = $0.split(separator: "+").last else { return false }
                return ScreenDriver.keyCode(String(key)) != nil
            }) else { throw KumoroActError.failed("Unknown key in the shortcut.") }
            try Self.focusIsIn(look.app)
            if let front = NSWorkspace.shared.frontmostApplication { _ = await KumoroInputGuard.waitForKeyboard(front.processIdentifier) }
            guard let lock = KumoroInputGuard.lockFront(focus: false) else { throw KumoroActError.privateTarget }
            let findBar = { let s = KumoroInputGuard.read(); return KumoroInputGuard.usesFindBar(step) && KumoroInputGuard.isFindField(role: s.focusRole, label: s.focusLabel) }
            if let planned = look.anchor?.window, let now = lock.window, planned != now, look.anchor?.pid == lock.pid, !findBar() {
                throw KumoroActError.failed("Another \(lock.app) window or dialog is in front now. Shortcut not sent.")
            }
            guard !KumoroProof.secureFocus(pid: lock.pid) else { throw KumoroActError.privateTarget }
            let copy = presses.last == "cmd+c"
            let deferred = !copy && batch?.prepare(pid: lock.pid) == true
            var pasteboardGeneration: Int?
            let before = deferred ? nil : KumoroEvidence.read(pid: lock.pid, app: lock.app)
            let pixels = deferred ? nil : KumoroProof.mark(pid: lock.pid)
            for (index, key) in presses.enumerated() {
                if index > 0 { try await Task.sleep(for: .milliseconds(35)) }
                try Task.checkCancellation()
                // Earlier presses may open a window (⌘T, then typing): only the app must stay the same.
                var appOnly = lock
                if index > 0 { appOnly.window = nil }
                if let problem = KumoroInputGuard.problem(appOnly, KumoroInputGuard.read()) {
                    Log.app.notice("kumoro input: keys stopped before \(index + 1) of \(presses.count): \(problem, privacy: .public)")
                    throw KumoroActError.failed(problem + (index == 0 ? " Shortcut not sent." : " Stopped after \(index) of \(presses.count) keys."))
                }
                if index == 0, let expected = look.keyboardTarget, KumoroKeyboardTarget.current(expected.scope) != expected {
                    throw KumoroActError.failed("The target window changed. Shortcut not sent.")
                }
                // A copy can succeed without changing a single pixel. Never read the clipboard contents.
                if copy, index == presses.count - 1 { pasteboardGeneration = NSPasteboard.general.changeCount }
                try await keys.key(key)
                didDispatch?()
            }
            if let pasteboardGeneration {
                for attempt in 0...4 {
                    try Task.checkCancellation()
                    if NSPasteboard.general.changeCount != pasteboardGeneration {
                        return "Pressed \(combo) · confirmed: clipboard changed"
                    }
                    if attempt < 4 { try await Task.sleep(for: .milliseconds(15)) }
                }
                return "Pressed \(combo) · no change seen on the clipboard"
            }
            guard let before else { return "Pressed \(combo)" + pendingProof() }
            let expect = presses.count == 1 ? KumoroProof.expectation(keys: presses[0]) : .anyChange
            // A key's effect can be a caret move too small to see: only a visible change counts, never its absence.
            return "Pressed \(combo)" + (await KumoroProof.confirm(expect, pid: lock.pid, app: lock.app, before: before,
                                                                    pixels: pixels, claimUnchanged: false, fast: speed >= 4))
        case .scroll(let t, let direction, let amount):
            var p = try t.map { try point($0, look) }
            // No place given: only where the pointer is if that's the app that was read, else the middle of its window.
            if p == nil, let anchor = look.anchor, let at = CGEvent(source: nil)?.location, KumoroWindowUnder.at(at)?.pid != anchor.pid {
                p = KumoroWindowPick.focusedFrame(anchor.pid).map { CGPoint(x: $0.frame.midX, y: $0.frame.midY) }
            }
            onActing(2)
            let pid = p.flatMap { KumoroWindowUnder.at($0)?.pid } ?? look.anchor?.pid
            let pixels = KumoroProof.mark(pid: pid)
            let px = max(1, min(12, amount)) * 60
            if let p {
                guard await borrowMouse(to: p, speed: speed) else { throw KumoroActError.privateTarget }
                try await Task.sleep(for: .milliseconds(12))   // the wheel goes to whatever is under the mouse
            }
            switch direction {
            case "up": await Pointer.scroll(dy: -px, at: p, speed: speed)
            case "left": await Pointer.scroll(dx: -px, dy: 0, at: p, speed: speed)
            case "right": await Pointer.scroll(dx: px, dy: 0, at: p, speed: speed)
            default: await Pointer.scroll(dy: px, at: p, speed: speed)
            }
            didDispatch?()
            return "Scrolled \(direction)" + (await KumoroProof.visualChange(pixels))
        case .press(let t, let seconds):
            let p = try point(t, look)
            guard ScreenPrivacy.allowsPress(at: p) else { throw KumoroActError.privateTarget }
            onActing(seconds + 1)
            await Self.bringOwnerForward(at: p)
            try Task.checkCancellation()
            let pixels = KumoroProof.mark(pid: KumoroWindowUnder.at(p)?.pid)
            guard await borrowMouse(to: p, speed: speed) else { throw KumoroActError.privateTarget }
            try await Task.sleep(for: .milliseconds(40))
            // One owner for the button, shared with Stop (releaseHeld): whoever gets there first posts the only up.
            let owner = pressOwner
            owner.begin(.leftMouseUp, .left, [])
            guard Pointer.post(.leftMouseDown, p, pressure: 1) else { owner.release(at: p); throw KumoroActError.privateTarget }
            let held: Bool
            do { try await Task.sleep(for: .milliseconds(Int(seconds * 1000))); held = true } catch { held = false }
            // Let go before checking the result, and right away when stopped: a stuck button drags everything after it.
            owner.release(at: p)
            guard held, !Task.isCancelled else { throw CancellationError() }
            didDispatch?()
            return "Held \(label(t, look)) for \(String(format: "%.1f", seconds)) s" + (await KumoroProof.visualChange(pixels))
        case .drag(let a, let b):
            let pa = try point(a, look), pb = try point(b, look)
            guard ScreenPrivacy.allowsPress(at: pa) else { throw KumoroActError.privateTarget }
            onActing(6)
            await Self.bringOwnerForward(at: pa)
            try Task.checkCancellation()
            let pixels = KumoroProof.mark(pid: KumoroWindowUnder.at(pa)?.pid)
            guard await borrowMouse(to: pa, speed: speed) else { throw KumoroActError.privateTarget }
            try await Task.sleep(for: .milliseconds(12))
            await Pointer.dragDrop(from: pa, to: pb, owner: pressOwner)
            mouseAt = pb
            try Task.checkCancellation()
            didDispatch?()
            return "Dragged \(label(a, look)) to \(label(b, look))" + (await KumoroProof.visualChange(pixels))
        case .draw(let pts):
            let g = pts.map { look.viewport.global($0) }
            guard let first = g.first, ScreenPrivacy.allowsPress(at: first) else { throw KumoroActError.privateTarget }
            onActing(Double(g.count) * 0.02 + 4)
            await Self.bringOwnerForward(at: first)
            try Task.checkCancellation()
            let pixels = KumoroProof.mark(pid: KumoroWindowUnder.at(first)?.pid)
            guard await borrowMouse(to: first, speed: speed) else { throw KumoroActError.privateTarget }
            try await Task.sleep(for: .milliseconds(12))
            await Pointer.stroke(Gestures.resample(g.count > 2 ? Gestures.smooth(g) : g, spacing: 3), speed: 900 * speed, owner: pressOwner)
            mouseAt = g.last
            try Task.checkCancellation()
            didDispatch?()
            return "Drew a stroke of \(g.count) points" + (await KumoroProof.visualChange(pixels))
        case .open(let name):
            guard !ScreenPrivacy.blocked(id: nil, name: name, extra: ScreenPrivacy.exclusions) else { throw KumoroActError.privateTarget }
            onActing(2)
            let result = try await keys.switchTo(name)
            didDispatch?()
            if NSWorkspace.shared.frontmostApplication?.localizedName?.localizedCaseInsensitiveContains(name) == true {
                return result + " · confirmed: app in front"
            }
            return result + " · no change confirmed yet"
        case .openURL(let u):
            guard let url = URL(string: u) else { throw KumoroActError.failed("Bad link.") }
            onActing(2)
            let front = NSWorkspace.shared.frontmostApplication
            let before = front.map { KumoroEvidence.read(pid: $0.processIdentifier, app: $0.localizedName ?? "") }
            NSWorkspace.shared.open(url)
            didDispatch?()
            let opened = await Self.waitForOpen(from: front, before: before)
            return "Opened \(url.host ?? u)" + (opened ? " · confirmed: new window or tab" : " · no change confirmed yet")
        case .wait(let s):
            try await Task.sleep(for: .milliseconds(Int(s * 1000)))
            return "Waited \(String(format: "%.1f", s)) s"
        case .hold(let combo, let seconds):
            return try await hold(combo, seconds: seconds, look: look)
        case .release(let combo):
            lastWay = "keys"
            guard heldKeys.holding else { return "Nothing was held" }
            let names = combo == "all" ? heldKeys.held.keys.sorted() : (KumoroHoldKeys.parse(combo) ?? [])
            let was = names.filter { heldKeys.held[$0] != nil }
            heldKeys.up(was)
            return was.isEmpty ? "\(combo) wasn't held" : "Released \(was.joined(separator: "+"))"
        case .screenshot, .copyScreenshot, .mark, .sketch, .camera, .cameraMark, .cameraDraw, .clearMarks, .style, .speed, .rule, .play:
            return ""   // handled by the session (visual, settings, or its real-time engine)
        }
    }

    /// Most Mac apps (Safari included) treat a click on an inactive window as "focus only", so the press would be
    /// lost. Bring the app that owns the topmost ordinary window under `p` forward first. Kumoro's own panels,
    /// menus and system layers are skipped; private apps are never activated.
    static func bringOwnerForward(at p: CGPoint) async {
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                       kCGNullWindowID) as? [[String: Any]] else { return }
        let me = ProcessInfo.processInfo.processIdentifier
        for w in windows {
            guard let pid = w[kCGWindowOwnerPID as String] as? pid_t, pid != me,
                  let b = w[kCGWindowBounds as String] as? NSDictionary,
                  let r = CGRect(dictionaryRepresentation: b), r.contains(p) else { continue }
            guard w[kCGWindowLayer as String] as? Int == 0,
                  let app = NSRunningApplication(processIdentifier: pid),
                  !app.isActive, !ScreenPrivacy.blocked(app) else { return }
            await activate(app)
            return
        }
    }

    /// Keys typed without a target go to the frontmost app; never let that be Kumoro's own window.
    static func leaveKumoro() async {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier,
              let app = ScreenContextService.shared.lastExternalApp else { return }
        await activate(app)
    }

    private static func activate(_ app: NSRunningApplication) async {
        guard await KumoroFront.bring(app, timeout: .milliseconds(500)) else { return }
        _ = await KumoroInputGuard.waitForKeyboard(app.processIdentifier, limit: 0.3)
        // Ready once its focused window can be read (key window settled), not after a fixed pause.
        let end = ProcessInfo.processInfo.systemUptime + 0.3
        while KumoroWindowPick.focusedFrame(app.processIdentifier) == nil, ProcessInfo.processInfo.systemUptime < end {
            do { try await Task.sleep(for: .milliseconds(20)) } catch { return }   // stopped: don't keep polling
        }
    }

    /// Brings the owner forward, moves there, checks nothing new slid under the pointer on the way, clicks, and
    /// waits for `expect` if given. Returns the window clicked and the proof text for the result.
    private func press(_ p: CGPoint, button: CGMouseButton, count: Int, expect: KumoroEvidence.Expect?,
                       speed: Double) async throws -> (KumoroWindowUnder?, String) {
        await Self.bringOwnerForward(at: p)
        let planned = KumoroWindowUnder.at(p)
        guard await borrowMouse(to: p, speed: speed) else { throw KumoroActError.privateTarget }
        // Let hover changes settle before checking the window, without a second move after the check.
        try await Task.sleep(for: .milliseconds(speed >= 4 ? 12 : 40))
        let now = KumoroWindowUnder.at(p)
        if let problem = KumoroWindowUnder.problem(before: planned, now: now) {
            Log.app.notice("kumoro input: click not sent: \(problem, privacy: .public)")
            throw KumoroActError.failed(problem + " Click not sent. Look again first.")
        }
        // A macOS prompt can appear while the model was thinking. Those are never Kumoro's to answer.
        if let pid = now?.pid, KumoroGate.isSystemPrompt(bundle: NSRunningApplication(processIdentifier: pid)?.bundleIdentifier, owner: now?.owner) {
            throw KumoroActError.failed("A macOS prompt is covering that spot. Click not sent. Look again first.")
        }
        if let owner = now, ScreenPrivacy.blocked(id: nil, name: owner.owner, extra: ScreenPrivacy.exclusions) {
            throw KumoroActError.privateTarget
        }
        let pid = now?.pid
        let app = pid.flatMap { NSRunningApplication(processIdentifier: $0)?.localizedName } ?? ""
        let deferred = expect != nil && pid.map { batch?.prepare(pid: $0) == true } == true
        let checkNow = expect != nil && !deferred
        let before = checkNow ? pid.map { KumoroEvidence.read(pid: $0, app: app) } : nil
        let pixels = checkNow ? KumoroProof.mark(pid: pid) : nil
        await Pointer.click(p, button: button, count: count, glide: false, positioned: true, owner: pressOwner)
        try Task.checkCancellation()
        didDispatch?()
        if deferred { return (now, pendingProof()) }
        guard let expect else { return (now, "") }
        guard let pid, let before else { return (now, await KumoroProof.visualChange(pixels)) }
        return (now, await KumoroProof.confirm(expect, pid: pid, app: app, before: before, pixels: pixels, fast: speed >= 4))
    }

    private func role(_ t: KumoroTarget, _ look: KumoroLook) -> KumoroEvidence.Expect {
        let e: KumoroLook.Element?
        switch t {
        case .element(let id): e = look.element(id)
        case .point(let p): e = look.element(at: p)
        }
        return KumoroProof.expectation(clicking: e?.role ?? "")
    }

    /// Reads the focused field back after typing.
    static func typedProof(_ text: String, pid: pid_t, replaced: Bool) async -> String {
        guard !text.isEmpty else { return "" }
        // Fields that echo through the main thread (web pages) can trail the last key by a frame or two.
        for attempt in 0..<4 {
            guard let value = KumoroProof.focusedText(pid: pid) else { return "" }
            if KumoroProof.shows(text, in: value, replaced: replaced) { return " · the field shows it" }
            if attempt < 3 { do { try await Task.sleep(for: .milliseconds(40)) } catch { return "" } }
        }
        return " · the focused field doesn’t show this text (check before going on)"
    }

    /// After opening a link: until another app or a new window or tab is in front, at most 1.5 s.
    static func waitForOpen(from front: NSRunningApplication?, before: KumoroEvidence?) async -> Bool {
        let end = ProcessInfo.processInfo.systemUptime + 1.5
        repeat {
            do { try await Task.sleep(for: .milliseconds(40)) } catch { return false }
            guard let now = NSWorkspace.shared.frontmostApplication else { continue }
            if now.processIdentifier != front?.processIdentifier { return true }
            if let before, KumoroEvidence.satisfied(.newSurface, before: before,
                                                     after: KumoroEvidence.read(pid: now.processIdentifier, app: now.localizedName ?? "")) { return true }
        } while ProcessInfo.processInfo.systemUptime < end
        return false
    }

    /// Presses keys and keeps them down: for `seconds`, or until released (an open hold returns at once).
    private func hold(_ combo: String, seconds: Double?, look: KumoroLook) async throws -> String {
        lastWay = "keys"
        guard let names = KumoroHoldKeys.parse(combo) else { throw KumoroActError.failed("Those keys can't be held.") }
        onActing((seconds ?? 0) + 1)
        await Self.leaveKumoro()
        try Self.focusIsIn(look.app)
        if let front = NSWorkspace.shared.frontmostApplication { _ = await KumoroInputGuard.waitForKeyboard(front.processIdentifier) }
        guard let lock = KumoroInputGuard.lockFront(focus: false) else { throw KumoroActError.privateTarget }
        if let planned = look.anchor?.window, let now = lock.window, planned != now, look.anchor?.pid == lock.pid {
            throw KumoroActError.failed("Another \(lock.app) window or dialog is in front now. Keys not held.")
        }
        guard !KumoroProof.secureFocus(pid: lock.pid) else { throw KumoroActError.privateTarget }
        let pixels = KumoroProof.mark(pid: lock.pid)
        heldKeys.down(names, lock: lock)
        didDispatch?()
        let label = names.joined(separator: "+")
        guard let seconds else {
            return "Holding \(label) (until u \(label), at most \(Int(KumoroHoldKeys.openLimit)) s)" + (await KumoroProof.visualChange(pixels))
        }
        let end = ProcessInfo.processInfo.systemUptime + seconds
        do {
            while ProcessInfo.processInfo.systemUptime < end {
                try await Task.sleep(for: .milliseconds(min(50, max(1, Int((end - ProcessInfo.processInfo.systemUptime) * 1000)))))
                heldKeys.check()
                if names.contains(where: { heldKeys.held[$0] == nil }) {
                    let why = heldKeys.takeNotice() ?? "Held keys were released early."
                    heldKeys.up(names)
                    throw KumoroActError.failed(why)
                }
            }
        } catch {
            heldKeys.up(names)
            throw error
        }
        heldKeys.up(names)
        return "Held \(label) for \(String(format: "%.2g", seconds)) s" + (await KumoroProof.visualChange(pixels))
    }

    func releaseHeld() {
        heldKeys.releaseAll()
        pressOwner.release(at: Pointer.location)
        pressOwner = Pointer.Press()
        returnMouse()
    }

    private func label(_ t: KumoroTarget, _ look: KumoroLook) -> String {
        switch t {
        case .element(let id): look.element(id).map { "“\($0.text.prefix(40))”" } ?? id
        case .point(let p): look.element(at: p).map { "“\($0.text.prefix(40))”" } ?? "(\(Int(p.x)), \(Int(p.y)))"
        }
    }

    /// Types one character per key event (WebKit drops multi-character key events), layout-independent and never
    /// through the clipboard. Newlines press Return.
    /// Keys without a target go wherever focus is: only into the app Kumoro just looked at.
    static func focusIsIn(_ expected: String) throws {
        guard let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != getpid(),
              !ScreenPrivacy.blocked(front), !ScreenPrivacy.paused else { throw KumoroActError.privateTarget }
        guard !expected.isEmpty, front.localizedName == expected else {
            throw KumoroActError.failed("The active app changed. Kumoro stopped keyboard input.")
        }
    }

    /// Where typed keys go. `.app`: straight into the locked app's event queue, so a focus switch can't send them
    /// anywhere else (a check before each key leaves a few milliseconds in which focus can still move). `.system`:
    /// the normal input stream, for apps that ignore keys posted to them.
    enum Delivery: Equatable { case app(pid_t), system }

    static func typeFast(_ text: String, keys: ScreenDriver, check: (@MainActor () -> String?)? = nil,
                         pid: pid_t? = nil, didDispatch: (() -> Void)? = nil) async throws {
        let src = CGEventSource(stateID: .hidSystemState)
        let chars = Array(text)
        // Probe with the first characters: if the field can be read and they don't show up, the app ignores keys
        // posted to it, so send them again through the normal stream and continue that way.
        let probe = pid.flatMap { p in KumoroProof.focusedText(pid: p).map { (pid: p, before: $0, count: min(chars.count, 3)) } }
        var delivery = Self.initialDelivery(pid: pid, fieldReadable: probe != nil)
        for (i, ch) in chars.enumerated() {
            try Task.checkCancellation()
            if let probe, i == probe.count, delivery != .system,
               !(await Self.fieldChanged(pid: probe.pid, from: probe.before)) {
                Log.app.notice("kumoro input: \(NSRunningApplication(processIdentifier: probe.pid)?.localizedName ?? "app", privacy: .public) ignored keys sent to it; using system input")
                guard !chars.prefix(i).contains(where: \.isNewline) else {
                    throw KumoroActError.failed("Unverified line break. Input stopped.")
                }
                delivery = .system
                for c in chars[0..<i] {
                    try Task.checkCancellation()
                    if let problem = check?() { throw KumoroActError.failed(problem) }
                    await send(c, src: src, delivery: delivery)
                }
            }
            // Before every character: the same app owns the keyboard (cheap). Every 4: same window and field too.
            if let pid, i % 4 != 0, let owner = KumoroInputGuard.keyboardOwner(), owner != pid {
                let name = NSRunningApplication(processIdentifier: owner)?.localizedName ?? "another app"
                let problem = "The active app changed to \(name)."
                Log.app.notice("kumoro input: typing stopped after \(i) of \(text.count) characters: \(problem, privacy: .public)")
                throw KumoroActError.failed(problem + " Stopped after \(i) of \(text.count) characters.")
            }
            if let check, i % 4 == 0, let problem = await Self.settledProblem(check) {
                Log.app.notice("kumoro input: typing stopped after \(i) of \(text.count) characters: \(problem, privacy: .public)")
                throw KumoroActError.failed(problem + (i == 0 ? " Nothing typed." : " Stopped after \(i) of \(text.count) characters."))
            }
            try Task.checkCancellation()
            await send(ch, src: src, delivery: delivery)
            if i == chars.count - 1 { didDispatch?() }
            try? await Task.sleep(for: .milliseconds(5))
        }
        if let probe, chars.count <= probe.count, delivery != .system, !chars.contains(where: \.isNewline),
           !(await Self.fieldChanged(pid: probe.pid, from: probe.before)), Self.keyboardStill(probe.pid) {
            Log.app.notice("kumoro input: keys sent to the app didn't show; using system input")
            for c in chars {
                try Task.checkCancellation()
                if let problem = check?() { throw KumoroActError.failed(problem) }
                await send(c, src: src, delivery: .system)
            }
            didDispatch?()
        }
    }

    private static func keyboardStill(_ pid: pid_t) -> Bool { KumoroInputGuard.keyboardOwner() == pid }

    /// One character as a key press: Unicode text (layout-independent), Return as the Return key. Never a shortcut.
    /// Letters posted straight to an app travel apart from the keyboard stream that carries Return, Tab and shortcuts,
    /// so a following Return can overtake them (live Excel run: "INVOICE" became "INVO" in A1 and "…ICE" in A2).
    /// Post to the app only when the field can be read back, which is what lets the probe catch dropped letters;
    /// otherwise use the ordered system stream (the keyboard owner is still checked as it types).
    /// A window that can't be read for a moment (an app opening a cell editor) is not the same as one that closed:
    /// look up to three more times, 35 ms apart, before stopping. Any other problem stops at once.
    @MainActor static func settledProblem(_ check: @MainActor () -> String?,
                                          pause: @MainActor () async -> Void = { try? await Task.sleep(for: .milliseconds(35)) }) async -> String? {
        var problem = check()
        var tries = 0
        while let p = problem, p.hasSuffix("window closed or can’t be read."), tries < 3 {
            await pause()
            tries += 1
            problem = check()
        }
        return problem
    }

    nonisolated static func initialDelivery(pid: pid_t?, fieldReadable: Bool) -> Delivery {
        guard let pid, fieldReadable else { return .system }
        return .app(pid)
    }

    @MainActor static func send(_ ch: Character, src: CGEventSource?, delivery: Delivery) async {
        guard !Task.isCancelled, !ScreenPrivacy.paused else { return }
        let isReturn = ch == "\n" || ch == "\r"
        var units = Array(String(ch).utf16)
        for down in [true, false] {
            guard let e = CGEvent(keyboardEventSource: src, virtualKey: isReturn ? CGKeyCode(kVK_Return) : 0, keyDown: down) else { continue }
            if !isReturn { e.keyboardSetUnicodeString(stringLength: units.count, unicodeString: &units) }
            e.flags = []   // a stray ⌘ would turn "I" into Safari's ⌘I (Email This Page)
            e.setIntegerValueField(.eventSourceUserData, value: ScreenDriver.eventTag)
            KumoroInputTiming.current?.post()
            switch delivery {
            case .app(let pid): e.postToPid(pid)
            case .system: e.post(tap: .cghidEventTap)
            }
        }
    }

    /// Whether the focused field's text moved away from `before` within a short wait.
    @MainActor static func fieldChanged(pid: pid_t, from before: String) async -> Bool {
        for _ in 0..<6 {
            if let now = KumoroProof.focusedText(pid: pid), now != before { return true }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return false
    }
}
