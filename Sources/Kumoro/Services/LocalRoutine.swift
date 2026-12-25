import AppKit
import ApplicationServices

/// Explicit, user-authored instructions. Model output and replay logs never enter this parser.
struct LocalRoutine: Codable, Equatable, Identifiable {
    var id = UUID()
    let name: String
    let lines: [String]

    enum Step: Equatable {
        case volume(Int), muted(Bool), dark(Bool), tab(title: String, app: String)

        init?(_ line: String) {
            let text = line.trimmingCharacters(in: .whitespaces).lowercased()
            switch text {
            case "mute": self = .muted(true)
            case "unmute": self = .muted(false)
            case "dark mode": self = .dark(true)
            case "light mode": self = .dark(false)
            default:
                if text.hasPrefix("volume "), let n = Int(text.dropFirst(7)), (0...100).contains(n) {
                    self = .volume(n)
                } else if text.hasPrefix("select tab "), let divider = text.range(of: " in ", options: .backwards) {
                    let title = String(text[..<divider.lowerBound].dropFirst(11))
                    let app = String(text[divider.upperBound...])
                    guard !title.isEmpty, !app.isEmpty, !text.contains(where: \.isNewline) else { return nil }
                    self = .tab(title: title, app: app)
                } else { return nil }
            }
        }
    }

    var steps: [Step]? {
        let result = lines.compactMap(Step.init)
        return (1...12).contains(lines.count) && result.count == lines.count ? result : nil
    }

    static func key(_ text: String) -> String {
        text.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " .!?"))
    }

    static func requested(_ text: String) -> Bool {
        let t = key(text)
        return t.hasPrefix("run routine ") || (t.hasPrefix("select tab ") && t.contains(" in "))
    }

    static func resolve(_ text: String, saved: [Self]) -> [Step]? {
        let t = key(text)
        if t.hasPrefix("run routine ") {
            let matches = saved.filter { "run routine " + key($0.name) == t }
            return matches.count == 1 ? matches[0].steps : nil
        }
        if let step = Step(t), case .tab = step { return [step] }
        return nil
    }

    /// A failed readback is terminal. Repeating a press could undo the user's change.
    @MainActor static func execute(_ steps: [Step], allowed: () -> Bool,
                                   apply: (Step) async throws -> Void, verify: (Step) async throws -> Bool,
                                   progress: (Int) -> Void) async throws {
        for (i, step) in steps.enumerated() {
            guard !Task.isCancelled, allowed() else { throw CancellationError() }
            progress(i)
            try await apply(step)
            guard !Task.isCancelled, allowed() else { throw CancellationError() }
            guard try await verify(step) else { throw ToolError.failed("Couldn’t verify step \(i + 1).") }
        }
    }
}

/// Only native tabs in the target app's current window. No synthetic clicks,
/// coordinate fallback, typing, window activation or arbitrary button traversal.
private enum NativeTab {
    static func find(pid: pid_t, title: String) throws -> AXUIElement {
        let unavailable = ToolError.failed("I couldn’t identify one accessible tab with that name.")
        guard ScreenPrivacy.permitted(pid: pid), AXIsProcessTrusted() else { throw unavailable }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.15)
        guard let win = attr(app, kAXFocusedWindowAttribute) ?? attr(app, kAXMainWindowAttribute),
              CFGetTypeID(win) == AXUIElementGetTypeID() else { throw unavailable }
        let window = win as! AXUIElement
        guard ScreenControls.str(window, kAXSubroleAttribute) == kAXStandardWindowSubrole,
              (attr(window, "AXSheets") as? [AXUIElement] ?? []).isEmpty else { throw unavailable }
        let start = ProcessInfo.processInfo.systemUptime
        var stack = [window], count = 0
        var matches: [AXUIElement] = []
        while let node = stack.popLast() {
            count += 1
            guard count <= 600, ProcessInfo.processInfo.systemUptime - start < 1.5,
                  !Task.isCancelled else { throw unavailable }
            let role = ScreenControls.str(node, kAXRoleAttribute)
            if role == "AXWebArea" || role == "AXTable" || role == "AXOutline" { continue }
            if role == "AXTabGroup" {
                for tab in attr(node, kAXTabsAttribute) as? [AXUIElement] ?? [] {
                    let label = ScreenControls.str(tab, kAXTitleAttribute) ?? ScreenControls.str(tab, kAXDescriptionAttribute)
                    if label?.lowercased() == title { matches.append(tab) }
                }
            }
            stack += attr(node, kAXChildrenAttribute) as? [AXUIElement] ?? []
        }
        var owner: pid_t = 0
        guard matches.count == 1, let tab = matches.first, AXUIElementGetPid(tab, &owner) == .success, owner == pid,
              attr(tab, kAXEnabledAttribute) as? Bool == true, selected(tab) != nil else { throw unavailable }
        return tab
    }

    static func attr(_ el: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(el, key as CFString, &value) == .success ? value : nil
    }

    static func selected(_ tab: AXUIElement) -> Bool? {
        (attr(tab, kAXSelectedAttribute) as? NSNumber ?? attr(tab, kAXValueAttribute) as? NSNumber)?.boolValue
    }
}

@MainActor private final class RoutineDriver {
    var target: pid_t?
    let started = Date()
    var allowed: Bool {
        !ScreenPrivacy.paused && !Task.isCancelled && AppState.shared.userStoppedAt < started
    }

    func apply(_ step: LocalRoutine.Step) async throws {
        switch step {
        case .volume(let n): _ = try await SystemControls.run("volume_set", value: String(n))
        case .muted(let flag): _ = try await SystemControls.run(flag ? "mute" : "unmute", value: nil)
        case .dark(let flag): _ = try await SystemControls.run(flag ? "dark_mode_on" : "dark_mode_off", value: nil)
        case .tab(let title, let name):
            let apps = NSWorkspace.shared.runningApplications.filter { $0.localizedName?.lowercased() == name }
            guard apps.count == 1, let app = apps.first, !ScreenPrivacy.blocked(app),
                  !ComputerControl.isSensitive(title) else { throw ToolError.failed("No unique permitted app or tab.") }
            let pid = app.processIdentifier
            target = pid
            let tab = try await Task.detached { try NativeTab.find(pid: pid, title: title) }.value
            guard allowed, !app.isTerminated, !ScreenPrivacy.blocked(app) else { throw CancellationError() }
            if NativeTab.selected(tab) == false {
                guard AXUIElementPerformAction(tab, kAXPressAction as CFString) == .success else {
                    throw ToolError.failed("The app didn’t accept the tab change.")
                }
            }
        }
    }

    func verify(_ step: LocalRoutine.Step) async throws -> Bool {
        try await Task.sleep(for: .milliseconds(150))
        guard allowed else { throw CancellationError() }
        switch step {
        case .volume(let n):
            let value = try SystemControls.script("output volume of (get volume settings)")
            return Int(value) == n
        case .muted(let flag):
            return try SystemControls.script("output muted of (get volume settings)") == String(flag)
        case .dark(let flag):
            return try SystemControls.script("tell application \"System Events\" to tell appearance preferences to get dark mode") == String(flag)
        case .tab(let title, _):
            guard let pid = target else { return false }
            return try await Task.detached { NativeTab.selected(try NativeTab.find(pid: pid, title: title)) == true }.value
        }
    }
}

extension AppState {
    func runRoutine(_ text: String, voice: Bool, conversation: UUID? = nil) {
        func report(_ message: String) {
            if voice { say(message) } else { showBubble(message, seconds: 5) }
            if let conversation {
                mutateConversation(conversation) { $0.messages.append(Message(role: .coordinator, authorName: "Kumoro", text: message)) }
                scheduleSave()
            }
        }
        guard let steps = LocalRoutine.resolve(text, saved: settings.localRoutines ?? []) else {
            report("I couldn’t match that request. Check your routines in Library › Tools.")
            return
        }
        guard !ScreenPrivacy.paused else { report(ScreenPrivacy.notice); return }
        guard !assistantActing, !talkBusy, !routineRunning else { report("An action is already in progress."); return }
        routineRunning = true
        let driver = RoutineDriver()
        Task {
            defer { routineRunning = false }
            do {
                try await LocalRoutine.execute(steps, allowed: { driver.allowed }, apply: driver.apply, verify: driver.verify) { i in
                    showBubble("Step \(i + 1) of \(steps.count)…", seconds: 3)
                }
                guard driver.allowed else { return }
                record("routine.verified", "steps=\(steps.count)")
                report("Verified \(steps.count) \(steps.count == 1 ? "step" : "steps").")
            } catch is CancellationError {
                record("routine.stopped", "")
            } catch {
                record("routine.failed", "")
                report("Routine stopped. \(error.localizedDescription)")
            }
        }
    }
}
