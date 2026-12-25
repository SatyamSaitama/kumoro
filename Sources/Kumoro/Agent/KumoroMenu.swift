import AppKit
import ApplicationServices

/// Read only the active app's command menus. File names, history, document
/// titles and arbitrary application strings never become shortcut instructions.
struct KumoroMenu: Equatable {
    var bindings: [String: String] = [:]
    private var ambiguous = Set<String>()
    private var disabled = Set<String>()

    func unavailable(_ name: String) -> Bool {
        ambiguous.contains(name) || (disabled.contains(name) && bindings[name] == nil)
    }

    static let labels: Set<String> = [
        "new tab", "new window", "new folder", "new document", "new note", "open", "open quickly",
        "save", "save as", "duplicate", "page setup", "print", "copy", "paste", "paste and match style",
        "select all", "find", "find next", "find previous", "replace", "use selection for find",
        "show find bar", "hide find bar", "zoom in", "zoom out", "actual size", "reset zoom",
        "show toolbar", "hide toolbar", "show sidebar", "hide sidebar", "toggle sidebar",
        "show bookmarks bar", "hide bookmarks bar", "show tab overview", "show all tabs",
        "select next tab", "select previous tab", "next tab", "previous tab", "reopen closed tab",
        "reload page", "reload this page", "back", "forward", "go to folder", "enclosing folder",
        "minimize", "enter full screen", "exit full screen", "settings", "preferences",
        "show view options", "show path bar", "hide path bar", "show status bar", "hide status bar",
        "bring all to front", "bold", "italic", "underline", "show fonts", "show colors",
        "align left", "align right", "center", "show inspector", "hide inspector", "command palette",
        "find in files", "go to line", "split editor", "toggle line comment", "toggle word wrap",
        "as icons", "as list", "as columns", "as gallery"
    ]

    static func chord(_ character: String, modifiers: Int) -> String? {
        guard (0...15).contains(modifiers), character.utf8.count == 1 else { return nil }
        let key = character.lowercased()
        let names = [",":"comma", ".":"period", "-":"minus", "=":"equal", "/":"slash", "\\":"backslash", "`":"grave"]
        guard "abcdefghijklmnopqrstuvwxyz0123456789[]".contains(key) || names[key] != nil else { return nil }
        var parts: [String] = []
        if modifiers & 8 == 0 { parts.append("cmd") }
        if modifiers & 4 != 0 { parts.append("ctrl") }
        if modifiers & 2 != 0 { parts.append("opt") }
        if modifiers & 1 != 0 { parts.append("shift") }
        guard parts.contains("cmd") || parts.contains("ctrl") else { return nil }
        return (parts + [names[key] ?? key]).joined(separator: "+")
    }

    mutating func add(title: String, character: String, modifiers: Int, enabled: Bool) {
        let name = title.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".…")))
        guard Self.labels.contains(name), !ambiguous.contains(name) else { return }
        guard enabled else { disabled.insert(name); return }
        guard let chord = Self.chord(character, modifiers: modifiers) else { return }
        if let previous = bindings[name], previous != chord {
            bindings[name] = nil
            ambiguous.insert(name)
        } else { bindings[name] = chord }
    }

    /// Match the command and its spoken aliases. Only these navigation and
    /// formatting labels may introduce an app-specific binding for direct use.
    static let direct: Set<String> = [
        "new tab", "show sidebar", "hide sidebar", "toggle sidebar", "show toolbar", "hide toolbar",
        "show path bar", "hide path bar", "show status bar", "hide status bar", "show view options",
        "show inspector", "hide inspector", "show tab overview", "show all tabs", "show find bar",
        "hide find bar", "select next tab", "select previous tab", "next tab", "previous tab",
        "zoom in", "zoom out", "reset zoom", "actual size", "find", "find next", "find previous",
        "select all", "bold", "italic", "underline", "command palette", "toggle word wrap", "split editor",
        "as icons", "as list", "as columns", "as gallery"
    ]

    static func name(for text: String, target: KumoroKeyboardTarget) -> String? {
        let phrase = KumoroShortcuts.request(text, app: target.app)
        if labels.contains(phrase) { return phrase }
        let local = KumoroShortcuts.bindings(target.bundle)
        guard let binding = (local + KumoroShortcuts.common).first(where: { $0.phrases.contains(phrase) }) else { return nil }
        return binding.phrases.first(where: labels.contains)
    }

    var hint: String? {
        guard !bindings.isEmpty else { return nil }
        return "Enabled menu shortcuts in this window (prefer over defaults when applicable): " +
            bindings.keys.sorted().prefix(32).map { $0 + "=" + bindings[$0]! }.joined(separator: ", ")
    }

    /// Read-only and time limited. Never open menus, activate an app or walk
    /// recent documents, bookmarks, services, window lists or browser history.
    static func read(pid: pid_t) async -> Self {
        let worker = Task.detached(priority: .utility) { () -> Self in
            var menu = Self()
            let deadline = ContinuousClock.now.advanced(by: .milliseconds(115))
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.04)
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(app, kAXMenuBarAttribute as CFString, &value) == .success,
                  let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return menu }
            func children(_ element: AXUIElement) -> [AXUIElement] {
                var children: CFArray?
                guard AXUIElementCopyAttributeValues(element, kAXChildrenAttribute as CFString, 0, 80, &children) == .success
                else { return [] }
                return children as? [AXUIElement] ?? []
            }
            let attrs = [kAXTitleAttribute, kAXMenuItemCmdCharAttribute, kAXMenuItemCmdModifiersAttribute, kAXEnabledAttribute] as CFArray
            let groups = ["view", "file", "edit", "format", "tab", "navigation", "go", "editor"]
            for item in children(value as! AXUIElement) {
                if Task.isCancelled || ContinuousClock.now >= deadline { break }
                guard let title = ScreenControls.str(item, kAXTitleAttribute)?.lowercased(), groups.contains(title),
                      let submenu = children(item).first else { continue }
                for entry in children(submenu) {
                    if Task.isCancelled || ContinuousClock.now >= deadline { return menu }
                    var result: CFArray?
                    guard AXUIElementCopyMultipleAttributeValues(entry, attrs, [], &result) == .success,
                          let list = result as? [Any], list.count == 4, let title = list[0] as? String,
                          let key = list[1] as? String, let flags = list[2] as? Int, let enabled = list[3] as? Bool else { continue }
                    menu.add(title: title, character: key, modifiers: flags, enabled: enabled)
                }
            }
            return menu
        }
        return await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
    }
}
