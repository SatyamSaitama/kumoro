import AppKit
import ApplicationServices

/// Calculator's focused window, title and focused button can stay identical through a complete expression.
/// A second key can also arrive while the previous button is still animating, making per-key pixels busy.
/// Compare the displayed numbers or the upper display region once, after the entire turn.
@MainActor
final class KumoroCalculatorBatch {
    private let pid: pid_t
    private let window: CGWindowID
    private var before: Set<String> = []
    private var mark: KumoroPixelWatch.Mark?
    private(set) var count = 0

    init?(look: KumoroLook) {
        guard let anchor = look.anchor, let window = anchor.window,
              NSRunningApplication(processIdentifier: anchor.pid)?.bundleIdentifier == "com.apple.calculator" else { return nil }
        pid = anchor.pid
        self.window = window
    }

    private var active: Bool {
        guard !Task.isCancelled, !ScreenPrivacy.paused, ScreenPrivacy.permitted(pid: pid),
              let now = KumoroAnchor.current(), now.pid == pid, now.window == window else { return false }
        return true
    }

    /// Establish the baseline immediately before the first press. With no reliable baseline, check each step.
    func prepare(pid target: pid_t) -> Bool {
        guard target == pid else { return false }
        if count != 0 { return true }
        guard active else { return false }
        before = Self.display(pid: pid)
        if let frame = KumoroWindowPick.focusedFrame(pid)?.frame {
            var top = frame
            top.size.height *= 0.3
            mark = KumoroPixelWatch.shared.mark(region: top, now: ProcessInfo.processInfo.systemUptime)
        }
        return !before.isEmpty || mark?.busy == false
    }

    func dispatched() { count += 1 }

    func finish() async -> String? {
        guard count > 0 else { return nil }
        let label = "Calculator batch (\(count) actions)"
        guard active else { return label + " · no change verified, focus changed" }
        let end = ProcessInfo.processInfo.systemUptime + 0.18
        repeat {
            if !before.isEmpty, Self.changed(before: before, after: Self.display(pid: pid)) {
                return label + " · confirmed: displayed numbers changed"
            }
            if let mark, KumoroPixelWatch.shared.settledChange(mark, now: ProcessInfo.processInfo.systemUptime) {
                return label + " · confirmed: the display region changed"
            }
            try? await Task.sleep(for: .milliseconds(25))
        } while ProcessInfo.processInfo.systemUptime < end && active
        return label + " · no change verified, check the result before repeating"
    }

    nonisolated static func changed(before: Set<String>, after: Set<String>) -> Bool {
        !before.isEmpty && !after.isEmpty && !after.isSubset(of: before)
    }

    /// Only Calculator's focused window. Never count digit labels on buttons as the result.
    static func display(pid: pid_t) -> Set<String> {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.04)
        var win: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &win) == .success,
              let win, CFGetTypeID(win) == AXUIElementGetTypeID() else { return [] }
        var queue = [win as! AXUIElement], numbers = Set<String>()
        let deadline = ProcessInfo.processInfo.systemUptime + 0.04
        var index = 0
        while index < queue.count, index < 96, ProcessInfo.processInfo.systemUptime < deadline {
            let el = queue[index]
            index += 1
            let role = ScreenControls.str(el, kAXRoleAttribute)
            if role == "AXButton" || role == "AXMenuBar" { continue }
            if role == "AXStaticText" || role == "AXTextField" {
                guard ScreenControls.str(el, kAXSubroleAttribute) != "AXSecureTextField",
                      let value = ScreenControls.str(el, kAXValueAttribute) ?? ScreenControls.str(el, kAXTitleAttribute),
                      value.contains(where: \.isNumber) else { continue }
                numbers.insert(value)
                continue
            }
            var children: CFTypeRef?
            if AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &children) == .success,
               let list = children as? [AXUIElement] { queue += list.prefix(96) }
        }
        return numbers
    }
}

/// Whole arithmetic requests with a deterministic expected result and a bounded key sequence.
struct KumoroCalculatorCommand: Equatable {
    let keys: String
    let expected: String

    static func parse(_ raw: String) -> Self? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // Percentage requests: "Open Calculator and calculate 12% of 4500." / "calculate 12 percent of 4,500"
        let pctPattern = #"(?i)^(?:(?:open|in) calculator,?\s*(?:and\s+)?)?(?:calculate\s+|compute\s+|find\s+)?(\d{1,6}(?:\.\d{1,4})?)\s*(?:%|percent)\s+of\s+([\d,]{1,12}(?:\.\d{1,4})?)[.!]?$"#
        if let regex = try? NSRegularExpression(pattern: pctPattern),
           let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
           let a = Range(match.range(at: 1), in: text), let b = Range(match.range(at: 2), in: text),
           let pct = Double(text[a]),
           let base = Double(text[b].replacingOccurrences(of: ",", with: "")) {
            let answer = (pct / 100.0) * base
            guard answer.isFinite else { return nil }
            let cleanBase = text[b].replacingOccurrences(of: ",", with: "")
            func typed(_ number: String) -> [String] { number.map { $0 == "." ? "period" : String($0) } }
            var keys: [String] = ["escape"]
            keys += typed(String(text[a])) + ["shift+8"]
            keys += typed(cleanBase) + ["slash", "1", "0", "0", "return"]
            return Self(keys: keys.joined(separator: ", "), expected: formatNumber(answer))
        }

        let pattern = #"(?i)^(?:in calculator,?|open calculator and)\s*(calculate |multiply |divide )?([\d,]{1,10}) (times|by|plus|minus|divided by|over) ([\d,]{1,10})[.!]?$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let a = Range(match.range(at: 2), in: text), let op = Range(match.range(at: 3), in: text),
              let b = Range(match.range(at: 4), in: text),
              let lhs = Int(text[a].replacingOccurrences(of: ",", with: "")),
              let rhs = Int(text[b].replacingOccurrences(of: ",", with: "")) else { return nil }
        let symbol: String, expected: String
        let verb = Range(match.range(at: 1), in: text).map { text[$0].lowercased().trimmingCharacters(in: .whitespaces) } ?? ""
        // "By" means what the verb says: divide 100 by 4 is 25. A verb that contradicts the sign is left to the model.
        let sign = text[op].lowercased() == "by" ? (verb == "divide" ? "divided by" : "times") : text[op].lowercased()
        guard verb != "divide" || ["divided by", "over"].contains(sign), verb != "multiply" || sign == "times" else { return nil }
        switch sign {
        case "times":
            let product = lhs.multipliedReportingOverflow(by: rhs)
            guard !product.overflow, abs(product.partialValue) < 1_000_000_000_000_000 else { return nil }   // Calculator would show it rounded
            symbol = "shift+8"; expected = String(product.partialValue)
        case "plus":
            symbol = "shift+equal"; expected = String(lhs + rhs)
        case "minus":
            symbol = "minus"; expected = String(lhs - rhs)
        case "divided by", "over":
            guard rhs != 0 else { return nil }
            symbol = "slash"; expected = formatNumber(Double(lhs) / Double(rhs))
        default: return nil
        }
        var keys: [String] = ["escape"]
        keys += String(lhs).map { String($0) } + [symbol]
        keys += String(rhs).map { String($0) } + ["return"]
        return Self(keys: keys.joined(separator: ", "), expected: expected)
    }

    private static func formatNumber(_ value: Double) -> String {
        if abs(value - value.rounded()) < 1e-9, abs(value) < 1e15 {
            return String(Int64(value.rounded()))
        }
        let f = NumberFormatter()
        f.maximumFractionDigits = 6
        f.minimumFractionDigits = 0
        f.usesGroupingSeparator = false
        return f.string(from: NSNumber(value: value)) ?? String(value)
    }

    enum Start: Equatable { case unreadable, alreadyShown, press }

    /// What to do given the display before the first key. The same sum asked twice needs no key at all, and pressing
    /// it again couldn't prove anything: the display would read the same before and after.
    func start(display: Set<String>) -> Start {
        guard !display.isEmpty else { return .unreadable }
        guard represented(in: display) else { return .press }
        // The sum and its answer are two numbers. More means the history list is showing, and the match may be in there.
        return display.count <= 2 ? .alreadyShown : .unreadable
    }

    func represented(in numbers: Set<String>) -> Bool {
        numbers.contains {
            let shown = $0.replacingOccurrences(of: ",", with: "").replacingOccurrences(of: "−", with: "-").trimmingCharacters(in: .whitespacesAndNewlines)
            if shown == expected { return true }
            // 100 ÷ 3: Calculator shows more digits than the six kept here.
            guard expected.contains("."), shown.contains("."), let a = Double(shown), let b = Double(expected) else { return false }
            return abs(a - b) <= 0.000_000_6
        }
    }
}
