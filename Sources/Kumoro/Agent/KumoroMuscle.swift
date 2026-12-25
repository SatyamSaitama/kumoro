import CoreGraphics
import Foundation

/// Muscle memory: when a goal finishes and the check confirms it, Kumoro keeps the steps that worked, with each
/// target remembered by what it says ("[button] Compose"), not by position. The next time you ask for the same
/// thing it replays them without asking Claude at each step (each one still passes the safety gate), then lets
/// Claude look once to confirm or carry on from where the replay stopped.
///
/// Kept: the goal as you typed it, the app it started in, the steps, and text it typed only when that text came
/// from your own goal. Never screen images or text read off the screen. Off and "Forget" are in Settings.
struct KumoroRoutine: Codable, Equatable {
    struct Move: Codable, Equatable {
        enum Op: String, Codable { case click, type, key, scroll, open, openURL, wait }
        var op: Op
        /// The target's text as Kumoro saw it ("[button] Send"), and where it was (normalized), to pick between twins.
        var label: String?
        var role: String?
        var x: Double?
        var y: Double?
        var text: String?
        var replace: Bool?
        var keys: String?
        var button: String?
        var count: Int?
        var direction: String?
        var amount: Int?
        var app: String?
        var url: String?
        var seconds: Double?
        /// For a shortcut: the menu command it carried out ("as list"), so a remapped binding is
        /// resolved again when the routine replays instead of pressing the old keys.
        var command: String?
    }
    /// What the screen looked like when the goal was verified, checked locally after a replay.
    /// Only structure and words from the goal itself: never text read off the screen.
    struct Check: Codable, Equatable {
        var app: String
        /// The window title, kept only when every word of it is in the goal ("Downloads").
        var title: String?
        /// The focused control's role ("text field"), when one had focus.
        var focusRole: String?

        /// Enough to call the goal done without asking a model.
        var decisive: Bool { title != nil || focusRole != nil }

        func passes(app: String, window: String, focusRole: String?) -> Bool {
            guard decisive, app.lowercased() == self.app.lowercased() else { return false }
            if let title, !window.lowercased().contains(title.lowercased()) { return false }
            if let role = self.focusRole, role != focusRole { return false }
            return true
        }
    }
    var goal: String
    var app: String
    var moves: [Move]
    var uses: Int = 0
    var learned: Date = Date()
    var lastUsed: Date?
    var check: Check? = nil
    /// Replays that stopped early or failed their check (the model then finished the goal).
    var repairs: Int? = nil
    /// Replays confirmed by the local check alone.
    var localPasses: Int? = nil
}

enum KumoroMuscle {
    static let maxMoves = 20
    static let maxRoutines = 60

    /// The same request, however it was punctuated or capitalized.
    static func normalize(_ goal: String) -> String {
        goal.lowercased()
            .replacingOccurrences(of: "[^a-z0-9@.:/ ]+", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "\\b(please|can you|could you|now|just)\\b", with: " ", options: .regularExpression)
            .split(separator: " ").joined(separator: " ")
    }

    /// One step that ran, as a move to keep. nil when it can't be replayed safely (a point on screen, a drawing,
    /// or typed text that didn't come from the goal).
    static func move(for step: KumoroStep, look: KumoroLook, goal: String) -> KumoroRoutine.Move?? {
        func target(_ t: KumoroTarget?) -> (String, String, Double, Double)?? {
            guard let t else { return .some(nil) }
            guard case .element(let id) = t, let e = look.element(id), !e.text.isEmpty else { return nil }
            return .some((e.text, e.role, e.rect.midX, e.rect.midY))
        }
        switch step {
        case .click(let t, let button, let count):
            guard let tt = target(t), let v = tt else { return nil }
            return .some(.init(op: .click, label: v.0, role: v.1, x: v.2, y: v.3, button: button, count: count))
        case .type(let t, let text, let replace):
            guard fromGoal(text, goal), let tt = target(t) else { return nil }
            return .some(.init(op: .type, label: tt?.0, role: tt?.1, x: tt?.2, y: tt?.3, text: text, replace: replace))
        case .key(let k):
            return .some(.init(op: .key, keys: k))
        case .scroll(let t, let direction, let amount):
            guard let tt = target(t) else { return nil }
            return .some(.init(op: .scroll, label: tt?.0, role: tt?.1, x: tt?.2, y: tt?.3, direction: direction, amount: amount))
        case .open(let app):
            return .some(.init(op: .open, app: app))
        case .openURL(let u):
            return .some(.init(op: .openURL, url: u))
        case .wait(let s):
            return .some(.init(op: .wait, seconds: s))
        case .screenshot, .copyScreenshot, .pasteScreenshot, .drag, .draw, .camera, .cameraMark, .cameraDraw:
            return nil
        case .play, .hold, .release, .press:
            return nil   // a game or a timed hold isn't a routine to replay
        case .mark, .sketch, .clearMarks, .style, .speed, .rule:
            return .some(nil)   // nothing to replay, but nothing in the way either
        }
    }

    /// Typed text is kept only when every word of it is in the goal ("search for weather in Paris" → "weather in
    /// Paris"), so nothing read off the screen ends up stored.
    static func fromGoal(_ text: String, _ goal: String) -> Bool {
        let g = normalize(goal)
        let words = normalize(text).split(separator: " ")
        return !words.isEmpty && words.allSatisfy { g.contains($0) }
    }

    /// The menu command a shortcut carried out, when exactly one command has those keys:
    /// first in the live menu, then in Kumoro's defaults for the app.
    static func command(for keys: String, bundle: String, menu: KumoroMenu) -> String? {
        guard let chords = KumoroKeys.parse(keys), chords.count == 1, let chord = chords.first else { return nil }
        let live = menu.bindings.filter { $0.value == chord }.map(\.key)
        if live.count == 1 { return live[0] }
        if live.count > 1 { return nil }
        let names = (KumoroShortcuts.bindings(bundle) + KumoroShortcuts.common)
            .filter { $0.keys == chord }.compactMap { $0.phrases.first(where: KumoroMenu.labels.contains) }
        return Set(names).count == 1 ? names[0] : nil
    }

    /// The keys for `command` now: the live menu's binding, else the app default, else what was pressed before.
    /// nil when the menu shows the command disabled or ambiguous.
    static func keys(for m: KumoroRoutine.Move, bundle: String, menu: KumoroMenu) -> String? {
        guard let command = m.command else { return m.keys }
        if menu.unavailable(command) { return nil }
        if let live = menu.bindings[command] { return live }
        let fallback = (KumoroShortcuts.bindings(bundle) + KumoroShortcuts.common).first { $0.phrases.contains(command) }
        return fallback?.keys ?? m.keys
    }

    /// The completion check for a verified run, from the final reading.
    static func check(goal: String, app: String, window: String, focusRole: String?) -> KumoroRoutine.Check {
        let title = window.trimmingCharacters(in: .whitespaces)
        let keep = !title.isEmpty && title.count <= 60 && fromGoal(title, goal)
        let role = focusRole.flatMap { ["text field", "search field", "text area", "combo box"].contains($0) ? $0 : nil }
        return .init(app: app, title: keep ? title : nil, focusRole: role)
    }

    /// A remembered move as a step on the screen as it is now; nil when its target isn't there.
    static func step(_ m: KumoroRoutine.Move, look: KumoroLook) -> KumoroStep? {
        func find() -> KumoroTarget?? {
            guard let label = m.label else { return .some(nil) }
            let same = look.elements.filter { $0.text == label && (m.role == nil || $0.role == m.role) }
            let x = m.x ?? 0.5, y = m.y ?? 0.5
            guard let best = same.min(by: { hypot($0.rect.midX - x, $0.rect.midY - y) < hypot($1.rect.midX - x, $1.rect.midY - y) })
            else { return nil }
            return .some(.element(best.id))
        }
        switch m.op {
        case .click:
            guard let t = find(), let t else { return nil }
            return .click(t, button: m.button ?? "left", count: m.count ?? 1)
        case .type:
            guard let text = m.text, let t = find() else { return nil }
            return .type(t, text: text, replace: m.replace ?? false)
        case .key:
            return m.keys.map { .key($0) }
        case .scroll:
            guard let t = find() else { return nil }
            return .scroll(t, direction: m.direction ?? "down", amount: m.amount ?? 3)
        case .open:
            return m.app.map { .open($0) }
        case .openURL:
            return m.url.map { .openURL($0) }
        case .wait:
            return .wait(min(5, m.seconds ?? 0.5))
        }
    }

    // MARK: store

    static func all(_ store: KumoroMuscleStore) -> [KumoroRoutine] {
        (try? JSONDecoder().decode([KumoroRoutine].self, from: store.data ?? Data())) ?? []
    }

    static func find(_ goal: String, _ store: KumoroMuscleStore) -> KumoroRoutine? {
        let g = normalize(goal)
        return all(store).first { $0.goal == g }
    }

    static func save(_ r: KumoroRoutine, _ store: KumoroMuscleStore) {
        var list = all(store).filter { $0.goal != r.goal }
        list.insert(r, at: 0)
        if list.count > maxRoutines { list.removeLast(list.count - maxRoutines) }
        store.data = try? JSONEncoder().encode(list)
    }

    static func forget(_ goal: String? = nil, _ store: KumoroMuscleStore) {
        guard let goal else { store.data = nil; return }
        let g = normalize(goal)
        store.data = try? JSONEncoder().encode(all(store).filter { $0.goal != g })
    }
}

/// Where learned routines live: the app's defaults, or memory only (tests).
final class KumoroMuscleStore {
    private let defaults: UserDefaults?
    private var memory: Data?
    static let key = "kumoro.muscle"
    init(defaults: UserDefaults?) { self.defaults = defaults }
    static func inMemory() -> KumoroMuscleStore { KumoroMuscleStore(defaults: nil) }
    var data: Data? {
        get { defaults.map { $0.data(forKey: Self.key) } ?? memory }
        set {
            guard let defaults else { memory = newValue; return }
            if let newValue { defaults.set(newValue, forKey: Self.key) } else { defaults.removeObject(forKey: Self.key) }
        }
    }
}
