import Foundation

/// U13: a truthful, local answer to "what can you do?" built from the session's actual state.
/// Never promises a feature whose access or provider is missing; always offers a safe example.
struct KumoroCapabilities: Equatable, Sendable {
    enum Provider: Equatable, Sendable {
        case cloud(String)            // e.g. "Claude" — leaves the Mac, needs network and sign-in
        case onMac(String)            // local model or Apple model — stays on this Mac
        case missing(String)          // reason
    }

    var provider: Provider
    var callCapReached: Bool
    var accessibility: Bool
    var screenRecording: Bool
    var microphone: Bool
    var watchOnly: Bool

    static func isRequest(_ raw: String) -> Bool {
        let t = KumoroGate.normalized(raw).replacingOccurrences(of: "?", with: "")
        let asks = ["what can you do", "what can kumoro do", "what can kumoro do", "what do you do", "what works offline",
                    "what can you do offline", "what can i ask", "what can i do with kumoro", "what can i do with kumoro", "what are your capabilities",
                    "help", "kumoro help", "kumoro help", "what can you do without internet", "what can you do without a model"]
        return asks.contains(t) || asks.contains { t.hasPrefix($0 + " ") && t.count <= $0.count + 24 }
    }

    /// Two or three short sentences: what works now, what would unlock more, and where your screen goes.
    var answer: String {
        var blocked: String?      // why bigger tasks can't run
        var privacy = "Everything stays on this Mac."
        switch provider {
        case .cloud(let name): privacy = "I use \(name), so what’s on screen leaves this Mac."
        case .onMac: break
        case .missing(let why): blocked = "For bigger tasks I need a model: \(why)"
        }
        if callCapReached { blocked = "Bigger tasks are paused: this session reached its limit." }

        var can: [String] = []
        if blocked != nil {
            can = ["open apps", "do sums", "set timers"]
        } else {
            if !watchOnly { can.append(accessibility ? "use your apps, click and type for you" : "open apps") }
            if screenRecording { can.append("explain what’s on screen") }
            can.append("teach with drawings")
        }
        let list = can.count > 1 ? can.dropLast().joined(separator: ", ") + " and " + can.last! : can.joined()
        var lines = ["I can " + list + "." + (blocked == nil && !watchOnly ? " Tell me what you’d like done." : "")]
        if watchOnly { lines.append("Acting on apps is switched off in Settings.") }
        if let blocked { lines.append(blocked) } else { lines.append(privacy) }
        let missing = [accessibility ? nil : "Accessibility", screenRecording ? nil : "Screen Recording", microphone ? nil : "Microphone"].compactMap { $0 }
        if !missing.isEmpty { lines.append("To do more, allow \(missing.joined(separator: ", ")) in Settings.") }
        return lines.joined(separator: "\n")
    }
}
