import AppKit
import ApplicationServices

/// An explicit, single field assignment. Multi-step instructions remain with the planner.
struct KumoroFieldCommand: Equatable {
    let label: String
    let value: String

    static func parse(_ raw: String) -> Self? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // The explicit stop condition makes this a fully bound, non-submitting operation.
        let patterns = [#"(?i)^enter (.+) in (?:the )?([\p{L}\p{N} ]+) without submitting[.!]?$"#,
                        #"(?i)^set (?:the )?([\p{L}\p{N} ]+) to (.+) without submitting[.!]?$"#]
        for (index, pattern) in patterns.enumerated() {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let a = Range(match.range(at: 1), in: text), let b = Range(match.range(at: 2), in: text) else { continue }
            let label = String(text[index == 0 ? b : a])
            let value = String(text[index == 0 ? a : b])
            guard !label.isEmpty, !value.isEmpty, label.count <= 60, value.count <= 120,
                  !KumoroGate.looksLikeSecret(value),
                  !(index == 0 ? value.lowercased().contains(" in ") : label.lowercased().contains(" to ")),
                  ![label, value].contains(where: { part in
                      part.contains(where: \.isNewline) || ["and", "then", "without", "submit"].contains(where: { KumoroGate.mentions(part, $0) })
                  }) else { return nil }
            return Self(label: label, value: value)
        }
        return nil
    }

    enum Resolution { case unique(AXHandle), ambiguous, unavailable }

    /// Scan the focused window only. An incomplete scan is not proof of uniqueness.
    static func resolve(_ command: Self, pid: pid_t) async -> Resolution {
        await resolve(label: command.label, roles: KumoroAccess.fieldRoles.union(["AXSecureTextField"]), pid: pid)
    }

    static func resolve(label: String, roles: Set<String>, pid: pid_t) async -> Resolution {
        let all = await resolveAll(labels: [label], roles: roles, pid: pid)
        return all[label.lowercased()] ?? .unavailable
    }

    /// A complete traversal proves uniqueness for all labels together.
    static func resolveAll(labels: [String], roles: Set<String>, pid: pid_t) async -> [String: Resolution] {
        let requested = Set(labels.map { $0.lowercased() })
        return await Task.detached(priority: .userInitiated) { () -> [String: Resolution] in
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.15)
            ScreenControls.enableWebAccessibility(app, pid: pid)
            var ref: CFTypeRef?
            guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &ref) == .success,
                  let ref, CFGetTypeID(ref) == AXUIElementGetTypeID() else { return [:] }
            let deadline = ProcessInfo.processInfo.systemUptime + 0.9
            let maxNodes = 3000
            var queue: [(AXUIElement, Bool)] = [(ref as! AXUIElement, false)]
            var head = 0
            var visited = 0
            var matches: [String: Resolution] = [:]
            while head < queue.count {
                guard visited < maxNodes, ProcessInfo.processInfo.systemUptime < deadline else { return [:] }
                let (element, web) = queue[head]
                head += 1
                visited += 1
                guard let role = ScreenControls.str(element, kAXRoleAttribute) else {
                    if web { return [:] }
                    continue
                }
                if roles.contains(role) {
                    let name = ScreenControls.label(element, role: role)
                    let key = name.lowercased()
                    if requested.contains(key) {
                        if matches[key] != nil { return [key: .ambiguous] }
                        let secure = ScreenControls.str(element, kAXSubroleAttribute) == "AXSecureTextField"
                        matches[key] = .unique(AXHandle(element: element, pid: pid, role: secure ? "AXSecureTextField" : role,
                                                frame: ScreenControls.axFrame(element), web: web, listedLabel: name))

                    }
                }
                var children: CFTypeRef?
                let err = AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &children)
                if err == .success, let children = children as? [AXUIElement] {
                    guard (queue.count - head) + visited + children.count <= maxNodes else { return [:] }
                    let childWeb = web || role == "AXWebArea"
                    let tagged = children.map { ($0, childWeb) }
                    if role == "AXWebArea" {
                        // Explore web document contents ahead of large tab strips while still verifying the whole window.
                        queue.insert(contentsOf: tagged, at: head)
                    } else {
                        queue += tagged
                    }
                } else if err != .attributeUnsupported && err != .noValue {
                    if web { return [:] }
                }
            }
            return matches
        }.value
    }
}
