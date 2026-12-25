import AppKit
import ApplicationServices

/// One gesture per chord. A third key disarms it until both modifiers are up.
struct KumoroChord {
    enum Action { case none, arm, listen, begin, finish, cancel }
    private enum Phase { case idle, pending, holding, blocked }
    private var phase = Phase.idle

    mutating func update(_ flags: NSEvent.ModifierFlags, keyDown: Bool = false) -> Action {
        let pair: NSEvent.ModifierFlags = [.control, .option]
        let down = flags.intersection([.control, .option, .shift, .command, .function])
        let released = down.isDisjoint(with: pair)
        if keyDown || !down.isSubset(of: pair) || phase == .blocked {
            let cancel = phase == .pending || phase == .holding
            phase = released ? .idle : .blocked
            return cancel ? .cancel : .none
        }
        if down == pair {
            guard phase == .idle else { return .none }
            phase = .pending
            return .arm
        }
        let previous = phase
        phase = released || previous == .idle ? .idle : .blocked
        switch previous {
        case .pending: return .listen
        case .holding: return .finish
        default: return .none
        }
    }

    mutating func timeout() -> Action {
        guard phase == .pending else { return .none }
        phase = .holding
        return .begin
    }
}

/// Detects "hold a modifier chord" (e.g. Right ⌥) for push-to-talk and dictation.
/// Global key monitoring needs Accessibility; without it this stays inactive and the Carbon shortcut is used.
@MainActor
final class ModifierMonitor {
    static let shared = ModifierMonitor()

    struct Binding {
        var chord: ModifierChord
        var onChange: (_ pressed: Bool) -> Void
        var onCancel: () -> Void
        /// Two quick taps of the chord (press + release before it counts as a hold).
        var onDoubleTap: (() -> Void)? = nil
    }
    private var lastTap: [String: Date] = [:]

    private var bindings: [String: Binding] = [:]
    private var active: Set<String> = []
    private var pending: [String: DispatchWorkItem] = [:]
    private var monitors: [Any] = []

    private var chord = KumoroChord()
    private var hold: DispatchWorkItem?
    var kumoro: ((KumoroChord.Action) -> Void)? {
        willSet {
            hold?.cancel()
            chord = KumoroChord()
            kumoro?(.cancel)
        }
        didSet { restart() }
    }

    var isRunning: Bool { !monitors.isEmpty }

    func set(_ id: String, _ binding: Binding?) {
        if let b = binding { bindings[id] = b } else { bindings[id] = nil; release(id) }
        restart()
    }

    func restart() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        guard kumoro != nil || !bindings.isEmpty || onDoubleControl != nil, AXIsProcessTrusted() else { return }
        if let g = NSEvent.addGlobalMonitorForEvents(matching: [.flagsChanged, .keyDown], handler: { e in
            MainActor.assumeIsolated { ModifierMonitor.shared.handle(e) }
        }) { monitors.append(g) }
        if let l = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown], handler: { e in
            MainActor.assumeIsolated { ModifierMonitor.shared.handle(e) }
            return e
        }) { monitors.append(l) }
    }

    /// Double-tap ⌃ (alone) → callback. Tracks bare Control press/release pairs.
    var onDoubleControl: (() -> Void)?
    private var lastControlTap: Date?
    private var controlDownAt: Date?

    private func trackDoubleControl(_ e: NSEvent) {
        let f = e.modifierFlags.intersection([.control, .option, .command, .shift, .function])
        if e.type == .keyDown { controlDownAt = nil; lastControlTap = nil; return }
        if f == [.control] { controlDownAt = Date(); return }
        if f.isEmpty, let down = controlDownAt, Date().timeIntervalSince(down) < 0.3 {
            controlDownAt = nil
            if let last = lastControlTap, Date().timeIntervalSince(last) < 0.4 {
                lastControlTap = nil
                onDoubleControl?()
            } else {
                lastControlTap = Date()
            }
            return
        }
        controlDownAt = nil
    }

    private func handle(_ e: NSEvent) {
        if let kumoro {
            guard e.cgEvent?.getIntegerValueField(.eventSourceUserData) != ScreenDriver.eventTag else { return }
            let action = chord.update(e.modifierFlags, keyDown: e.type == .keyDown)
            // Kumoro's ⌃⌥ comes first; other hold chords (⌃fn dictation) still work alongside it.
            guard action != .none else {
                if !bindings.isEmpty { handleBindings(e) }
                return
            }
            hold?.cancel()
            if action == .arm {
                let timer = DispatchWorkItem { [weak self] in
                    guard let self, self.chord.timeout() == .begin else { return }
                    self.kumoro?(.begin)
                }
                hold = timer
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: timer)
            } else {
                kumoro(action)
            }
            return
        }
        if onDoubleControl != nil { trackDoubleControl(e) }
        handleBindings(e)
    }

    private func handleBindings(_ e: NSEvent) {
        if e.type == .keyDown {
            // Another key while holding means the user is typing a shortcut, not talking: cancel.
            for id in active.union(pending.keys) {
                pending[id]?.cancel(); pending[id] = nil
                if active.remove(id) != nil { bindings[id]?.onCancel() }
            }
            return
        }
        for (id, b) in bindings {
            let matches = Self.matches(b.chord, e)
            if matches, id == "ptt", !active.contains(id) { Router.shared.cursorWake() }   // cursor pops up the instant ⌃⌥ goes down
            if matches, !active.contains(id), pending[id] == nil {
                // Short delay so quick ⌥-shortcuts don't start recording.
                let work = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    self.pending[id] = nil
                    self.active.insert(id)
                    b.onChange(true)
                }
                pending[id] = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work)
            } else if !matches {
                release(id)
            }
        }
    }

    private func release(_ id: String) {
        if pending[id] != nil {   // released before the hold kicked in: a tap
            if let last = lastTap[id], Date().timeIntervalSince(last) < 0.5 {
                lastTap[id] = nil
                bindings[id]?.onDoubleTap?()
            } else {
                lastTap[id] = Date()
            }
        }
        pending[id]?.cancel(); pending[id] = nil
        if active.remove(id) != nil { bindings[id]?.onChange(false) }
    }

    static func matches(_ chord: ModifierChord, _ e: NSEvent) -> Bool {
        let f = e.modifierFlags.intersection([.control, .option, .command, .shift, .function])
        let raw = e.modifierFlags.rawValue
        switch chord {
        case .rightOption: return f == [.option] && raw & 0x40 != 0         // NX_DEVICERALTKEYMASK
        case .rightCommand: return f == [.command] && raw & 0x10 != 0       // NX_DEVICERCMDKEYMASK
        case .controlOption: return f == [.control, .option]
        case .controlShift: return f == [.control, .shift]
        case .controlFn: return f == [.control, .function]
        case .optionCommand: return f == [.option, .command]
        }
    }
}

/// Types dictated text into the frontmost app by pasting, then restores the previous clipboard.
@MainActor
enum TextInserter {
    static func insert(_ text: String) -> Bool {
        guard AXIsProcessTrusted() else { return false }
        let pb = NSPasteboard.general
        let saved: [[NSPasteboard.PasteboardType: Data]] = (pb.pasteboardItems ?? []).map { item in
            Dictionary(uniqueKeysWithValues: item.types.compactMap { t in item.data(forType: t).map { (t, $0) } })
        }
        pb.clearContents()
        pb.setString(text, forType: .string)
        let src = CGEventSource(stateID: .combinedSessionState)
        let down = CGEvent(keyboardEventSource: src, virtualKey: 9, keyDown: true)   // V
        let up = CGEvent(keyboardEventSource: src, virtualKey: 9, keyDown: false)
        down?.flags = .maskCommand
        up?.flags = .maskCommand
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            pb.clearContents()
            let items = saved.map { dict -> NSPasteboardItem in
                let item = NSPasteboardItem()
                for (t, d) in dict { item.setData(d, forType: t) }
                return item
            }
            if !items.isEmpty { pb.writeObjects(items) }
        }
        return true
    }
}
