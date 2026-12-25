import Foundation

/// What worked in one game before, learned from a finished round, never from a built-in title list.
/// Kumoro stays general: a profile only exists after a verified round in that same document or
/// window, and it is offered to the model as a hint, not applied blindly.
struct KumoroGameProfile: Codable, Equatable {
    /// Where the game lives: the focused document's host and path, or the app and window title.
    var key: String
    var kind: String
    var controls: String?
    var rounds: Int = 1
    var lastPlayed: Date = Date()

    /// The key for a focused game: URL without query or fragment, so scores and sessions don't split it.
    static func key(app: String, focus: KumoroGameFocus) -> String? {
        for raw in [focus.webFrame, focus.document] where !raw.isEmpty {
            if let url = URL(string: raw), let host = url.host {
                return (host + url.path).lowercased()
            }
        }
        let title = focus.title.trimmingCharacters(in: .whitespaces)
        return title.isEmpty ? nil : (app + " · " + title).lowercased()
    }

    /// Behaviors that need no model-supplied playfield, player or palette, so a profile can start them directly.
    var directKind: KumoroGamePlan.Kind? {
        guard let k = KumoroGamePlan.Kind(rawValue: kind), [.typingRunner, .cues].contains(k) else { return nil }
        return k
    }

    var hint: String {
        "LEARNED HERE (an earlier task on this same page finished with this reflex): \(kind)"
            + (controls.map { " with controls \($0)" } ?? "") + ". Use it only if the screen still shows that mechanic."
    }
}

/// Learned profiles in the app's defaults, or memory only (tests).
final class KumoroGameProfiles {
    static let key = "kumoro.gameProfiles"
    static let limit = 40
    private let defaults: UserDefaults?
    private var memory: [KumoroGameProfile] = []
    init(defaults: UserDefaults?) { self.defaults = defaults }
    static func inMemory() -> KumoroGameProfiles { KumoroGameProfiles(defaults: nil) }

    var all: [KumoroGameProfile] {
        guard let defaults else { return memory }
        return (try? JSONDecoder().decode([KumoroGameProfile].self, from: defaults.data(forKey: Self.key) ?? Data())) ?? []
    }

    private func store(_ list: [KumoroGameProfile]) {
        guard let defaults else { memory = list; return }
        defaults.set(try? JSONEncoder().encode(list), forKey: Self.key)
    }

    func find(_ key: String?) -> KumoroGameProfile? {
        guard let key else { return nil }
        return all.first { $0.key == key }
    }

    /// A round finished in `key` with `kind`. Auto never becomes a profile: it says nothing learned.
    func learn(_ key: String?, kind: KumoroGamePlan.Kind, controls: String?) {
        guard let key, kind != .auto else { return }
        var list = all
        var p = list.first { $0.key == key } ?? KumoroGameProfile(key: key, kind: kind.rawValue, controls: controls, rounds: 0)
        if p.kind != kind.rawValue { p = KumoroGameProfile(key: key, kind: kind.rawValue, controls: controls, rounds: 0) }
        p.rounds += 1
        p.controls = controls ?? p.controls
        p.lastPlayed = Date()
        list.removeAll { $0.key == key }
        list.insert(p, at: 0)
        store(Array(list.prefix(Self.limit)))
    }

    func forget() { store([]) }
}
