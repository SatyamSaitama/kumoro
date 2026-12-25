import AppKit

/// Whether other apps' screen sharing, screenshots and recordings show Kumoro's floating windows. Hidden unless the
/// user turns it on for a demo. Kumoro's own look at the screen leaves its windows out either way
/// (`ScreenPrivacy.displayFilter`). `-kumoro.debug.visible YES` at launch shows them too.
@MainActor enum KumoroCaptureVisibility {
    static let key = "kumoro.visibleInSharing"
    private static let panels = NSHashTable<NSWindow>.weakObjects()

    static func mode(_ defaults: UserDefaults = .standard) -> NSWindow.SharingType {
        let asked = defaults.volatileDomain(forName: UserDefaults.argumentDomain)["kumoro.debug.visible"] as? String == "YES"
        return asked || defaults.bool(forKey: key) ? .readOnly : .none
    }

    /// Every floating window goes through here once, so the switch reaches the ones already open.
    static func manage(_ panel: NSWindow) {
        panels.add(panel)
        panel.sharingType = mode()
    }

    static func apply() {
        for panel in panels.allObjects { panel.sharingType = mode() }
    }
}
