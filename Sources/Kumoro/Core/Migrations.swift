import Foundation

/// A one-time upgrade to saved data. Its id is the UserDefaults key that remembers it ran (the same keys the old
/// one-off flags used, so upgrades that already ran on this Mac don't run again).
struct Migration<Value> {
    let id: String
    let run: (inout Value) -> Void
}

/// Every upgrade to saved data, oldest first. Add new ones at the end with a new id; never reuse or edit an old one.
@MainActor enum Migrations {
    static let settings: [Migration<AppSettings>] = [
        // v0.6 moved push-to-talk to holding ⌃⌥ and changed the default shortcuts.
        Migration(id: "migrated.shortcuts.v06") { s in
            let d = AppSettings()
            s.pushToTalkChord = d.pushToTalkChord
            s.dictationChord = d.dictationChord
            s.hotkeyToggle = d.hotkeyToggle
            s.modifierPushToTalk = true
        },
        // Big models were making the Mac unresponsive: move existing setups to the light profile.
        Migration(id: "migrated.lightProfile") { s in
            if s.memoryProfile == .auto { s.memoryProfile = .light }
        },
    ]

    /// Runs the upgrades that haven't run on this Mac, in order, and returns their ids. With `remember` false (self
    /// tests, nothing is saved) they still apply to the data in memory but aren't marked done.
    @discardableResult
    static func apply<V>(_ list: [Migration<V>], to value: inout V, defaults: UserDefaults = .standard, remember: Bool = true) -> [String] {
        var ran: [String] = []
        for m in list where !defaults.bool(forKey: m.id) {
            m.run(&value)
            ran.append(m.id)
            if remember { defaults.set(true, forKey: m.id) }
        }
        return ran
    }

    /// A fresh install has nothing old to upgrade: mark everything done so an upgrade can't later "fix" choices made
    /// on this version (it used to reset your shortcuts on the second launch).
    static func markDone<V>(_ list: [Migration<V>], defaults: UserDefaults = .standard) {
        for m in list { defaults.set(true, forKey: m.id) }
    }
}
