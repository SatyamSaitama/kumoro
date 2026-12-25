import AppKit
import Foundation

/// "Say hi" / "look around": the companion reads your screen, flies to one specific thing near the middle and makes a
/// short, playful remark about it. Also the first-launch hello. (From Clicky's onboarding demo.)
extension AppState {
    static let sayHiPhrases = ["say hi", "say hello", "look around", "point at something", "show me what you can do", "surprise me"]

    static func looksLikeSayHi(_ text: String) -> Bool {
        let t = text.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " ,.!?"))
        // Whole phrase only: "say hi to Priya on WhatsApp" is a message, not this.
        return sayHiPhrases.contains { t == $0 || t == $0 + " companion" || t == $0 + " kumoro" || t == $0 + " buddy" }
    }

    /// Picks something on screen and points at it with a comment. Doesn't ask for any permission it doesn't already have.
    func lookAround() async {
        guard CGPreflightScreenCaptureAccess() else {
            showBubble("Hi! Give me Screen Recording (Settings › Permissions) and I can look around with you.", seconds: 8)
            return
        }
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main!
        guard let image = try? await ScreenContextService.shared.captureDisplay(screen) else { return }
        // Only things near the middle: edges are menus, docks and sidebars, which make dull targets.
        let middle = await ScreenGuide.elements(from: image).filter { e in
            (0.2...0.8).contains(e.rect.midX) && (0.2...0.8).contains(e.rect.midY) && (3...40).contains(e.text.count)
        }
        guard !middle.isEmpty else { showBubble("Hi! Hold your talk keys and ask me anything about your screen.", seconds: 6); return }
        let list = middle.prefix(60).map { "\($0.id): \($0.text)" }.joined(separator: "\n")
        let reply = await askModel(system: """
            You're Companion, a small cursor buddy on the user's Mac, showing off that you can see their screen. From the list of \
            things on screen, pick ONE specific, recognisable thing (a named app, a filename, a heading, a button label, a tab title) \
            — not something vague. Make a playful, curious 3–6 word remark about it, all lowercase, no emoji, and don't quote \
            its text back. Reply with JSON only: {"id": number, "comment": "..."}
            """, list, json: true)
        guard let reply, let start = reply.firstIndex(of: "{"), let end = reply.lastIndex(of: "}"),
              let obj = try? JSONSerialization.jsonObject(with: Data(reply[start...end].utf8)) as? [String: Any],
              let id = (obj["id"] as? Int) ?? (obj["id"] as? String).flatMap({ Int($0) }),
              let e = middle.first(where: { $0.id == id }) else { return }
        let comment = (obj["comment"] as? String ?? "ooh, this one").trimmingCharacters(in: .whitespacesAndNewlines)
        let f = screen.frame
        Router.shared.cursorWake()
        Router.shared.bridgePoint(NSPoint(x: f.minX + e.rect.midX * f.width, y: f.maxY - e.rect.midY * f.height),
                                  String(comment.split(separator: " ").prefix(8).joined(separator: " ")), 3.5)
        record("sayhi", "")
    }

    /// First launch: a typed hello beside the pointer, then (if it can already see the screen) a look around.
    func firstRunHello() {
        Router.shared.cursorWake()
        showBubble("\(KumoroPhrases.line(.hello)) Hold \(settings.pushToTalkChord.title) and ask me anything about your screen.", seconds: 7)
        guard CGPreflightScreenCaptureAccess() else { return }
        Task {
            try? await Task.sleep(for: .seconds(4))
            await lookAround()
        }
    }
}
