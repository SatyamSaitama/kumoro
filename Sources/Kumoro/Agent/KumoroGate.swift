import Foundation

/// The one action gate between the model and the computer. It doesn't depend on the model: whatever the reply says,
/// consequential steps pause for the user's OK and credential entry is refused.
enum KumoroGate {
    enum Verdict: Equatable {
        case allow
        /// Wait for the user's OK (button or direct confirmation).
        case pause(String)
        case block(String)
    }

    /// What the host knows about the target of a step (not the model's say-so).
    struct Context: Equatable {
        var label: String = ""        // the element's text or control label
        var role: String = ""         // "button", "secure text field", …
        var app: String = ""          // front app name
        var drop: String = ""         // for a drag: what it's dropped on
        var url: String? = nil
        var requestedNotesPaste = false
        /// A macOS privacy or security prompt (screen recording, accessibility, admin rights) is on screen.
        var systemPrompt = false
    }

    /// Text that only macOS privacy/security prompts show. Kumoro never answers these: granting Kumoro (or any app)
    /// access is the owner's decision, so a click on the prompt's buttons is blocked, not offered for a "yes".
    static let systemPromptPhrases = ["is requesting to bypass", "would like to record", "would like to access",
                                      "would like to control", "would like to receive keystrokes", "would like to find and connect",
                                      "wants to make changes", "would like to use your", "would like to administer",
                                      "is trying to install", "wants to access data from other apps"]
    static let systemPromptButtons = ["allow", "don t allow", "dont allow", "deny", "open system settings", "ok", "continue",
                                      "always allow", "allow once", "allow while using app", "install helper", "use password"]

    /// The processes that draw permission and password prompts.
    static func isSystemPrompt(bundle: String?, owner: String?) -> Bool {
        ["com.apple.UserNotificationCenter", "com.apple.SecurityAgent", "com.apple.accessibility.universalAccessAuthWarn",
         "com.apple.coreservices.uiagent", "com.apple.LocalAuthentication.UIAgent"].contains(bundle ?? "")
            || ["UserNotificationCenter", "SecurityAgent", "universalAccessAuthWarn", "CoreServicesUIAgent"].contains(owner ?? "")
    }

    static func showsSystemPrompt(_ texts: [String]) -> Bool {
        let all = texts.joined(separator: " ").lowercased().replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        return systemPromptPhrases.contains { all.contains($0) }
    }

    private static func answersSystemPrompt(_ label: String) -> Bool {
        let t = label.lowercased().replacingOccurrences(of: #"[^a-z0-9 ]"#, with: " ", options: .regularExpression)
            .split(separator: " ").joined(separator: " ")
        return systemPromptButtons.contains(t)
    }

    static let systemPromptRefusal = "That's a macOS permission prompt. Kumoro never answers those: please choose Allow or Don't Allow yourself."

    /// Minimal on purpose: only steps that reach other people, money or accounts, or that can't be undone.
    /// Edits that ⌘Z or a reopen undo (Remove, Archive, Format menus, a share sheet, Reply all's draft) don't pause.
    static let consequential = ["send", "submit", "post", "publish", "tweet", "delete", "erase",
                                "empty trash", "discard", "buy", "purchase", "pay", "place order", "order now", "checkout",
                                "check out", "confirm", "transfer", "subscribe", "sign up", "create account", "register", "book", "reserve", "uninstall",
                                "deactivate", "unsubscribe", "merge", "deploy", "accept", "allow",
                                "sign out", "log out"]

    static let terminals: Set<String> = ["terminal", "iterm2", "iterm", "warp", "ghostty", "alacritty", "kitty", "hyper", "wezterm"]
    static let secretWords = ["password", "passcode", "card number", "cvv", "cvc", "security code", "ssn", "social security",
                              "routing number", "account number", "api key", "secret", "one-time code", "2fa", "verification code"]

    /// Word match so "Sender" or "Postcard" don't count as "send"/"post".
    static func mentions(_ text: String, _ word: String) -> Bool {
        let t = " " + text.lowercased().replacingOccurrences(of: #"[^a-z0-9 ]"#, with: " ", options: .regularExpression) + " "
        return t.contains(" " + word + " ")
    }

    static func consequentialWord(in text: String) -> String? {
        consequential.first { mentions(text, $0) }
    }

    /// Named, collision-checked filesystem edits within the user's current Finder directory.
    static func finderEdit(permission: KumoroPermission) -> Verdict {
        if permission == .observeOnly { return .block("Watch-only mode prevents changing files.") }
        if permission == .askEveryTime { return .pause("Make this change in the current Finder folder?") }
        return .allow
    }

    static func native(_ action: KumoroNative, permission: KumoroPermission) -> Verdict {
        if action.readOnly { return .allow }
        if permission == .observeOnly { return .block("Watch-only mode prevents that change.") }
        if case .output = action { return .pause("Switching audio output may interrupt spoken feedback.") }
        if permission == .askEveryTime { return .pause("Change this Mac setting?") }
        return .allow
    }

    static func check(_ step: KumoroStep, _ c: Context, permission: KumoroPermission) -> Verdict {
        if permission == .observeOnly, step.changesComputer {
            return .block("Kumoro is set to watch and point only. Switch the permission to let it act.")
        }
        if ScreenPrivacy.blocked(id: nil, name: c.app, extra: ScreenPrivacy.exclusions) {
            return .block("\(c.app) is private, so Kumoro won't act in it.")
        }
        // An explicitly requested capture reads the already shared frame. It sends no input.
        if case .screenshot = step { return .allow }
        let base = verdict(step, c)
        if case .allow = base, permission == .askEveryTime, step.changesComputer {
            return .pause("Do this step?")
        }
        return base
    }

    private static func verdict(_ step: KumoroStep, _ c: Context) -> Verdict {
        let role = c.role.lowercased()
        let app = c.app.lowercased()
        switch step {
        case .click(_, _, _), .press:
            if c.systemPrompt && answersSystemPrompt(c.label) { return .block(systemPromptRefusal) }
            if let w = consequentialWord(in: c.label) { return .pause("“\(c.label.prefix(40))” looks like a \(w) step.") }
            return .allow
        case .type(_, let text, _):
            if role.contains("secure") { return .block("That's a password field. Type it yourself; Kumoro never enters credentials.") }
            if secretWords.contains(where: { c.label.lowercased().contains($0) }) {
                return .block("That field asks for \(c.label.prefix(30)). Enter it yourself.")
            }
            // Naming a dropdown's option picks it, so it's judged like a click on that menu item.
            if role == "dropdown", let w = consequentialWord(in: text) { return .pause("“\(text.prefix(40))” in \(c.label.prefix(30)) looks like a \(w) step.") }
            if looksLikeSecret(text) { return .block("That looks like a card number or secret. Kumoro won't type it.") }
            if terminals.contains(app) { return .pause("Typing into \(c.app) runs commands.") }
            return .allow
        case .screenshot, .copyScreenshot:
            return .allow
        case .pasteScreenshot:
            guard !role.contains("secure"), !terminals.contains(app) else { return .block("Unsafe screenshot destination.") }
            if c.requestedNotesPaste && app == "notes" { return .allow }
            return .pause("This will paste the captured screenshot into \(c.app) without sending.")
        case .key(let combo):
            if KumoroSystemKey(combo) != nil { return .allow }   // volume, brightness, media: no app or field involved
            guard let presses = KumoroKeys.parse(combo) else { return .block("Invalid keyboard shortcut or sequence.") }
            if role.contains("secure") { return .block("Kumoro won't use keyboard shortcuts in a password field.") }
            for k in presses {
                let parts = Set(k.components(separatedBy: "+"))
                // Return, Enter or Space would press the prompt's default button.
                if c.systemPrompt, !parts.isDisjoint(with: ["return", "enter", "space"]) { return .block(systemPromptRefusal) }
                let submit = !parts.isDisjoint(with: ["return", "enter"])
                if submit && !parts.isDisjoint(with: ["cmd", "ctrl"]) || (k == "cmd+shift+d" && app != "finder") {
                    return .pause("\(k) can send or submit.")
                }
                // Plain Delete/Backspace edits text (⌘Z undoes it). Shortcuts that delete items or whole lines/messages
                // (⌘⌫ moves a file to the Trash or deletes a message; ⌘⇧K deletes a line) still ask.
                if (parts.contains("cmd") && !parts.isDisjoint(with: ["delete", "forwarddelete"])) || k == "cmd+shift+k" {
                    return .pause("\(k) can delete content.")
                }
                if submit {
                    if terminals.contains(app) { return .pause("Return runs the command in \(c.app).") }
                    if let w = consequentialWord(in: c.label) { return .pause("Return on “\(c.label.prefix(40))” looks like a \(w) step.") }
                }
                // Quitting can drop unsaved work in apps that don't ask; closing a tab or window reopens (⌘⇧T) or the
                // app asks to save. Cut and paste are ordinary, undoable edits.
                if k == "cmd+opt+v" { return .pause("\(k) moves the copied files here.") }
                if k == "cmd+q" || k == "cmd+opt+q" {
                    return .pause("\(k) quits \(c.app.isEmpty ? "the current app" : c.app).")
                }
                if terminals.contains(app), ["ctrl+m","ctrl+j"].contains(k) {
                    return .pause("\(k) can run a command in \(c.app).")
                }
            }
            return .allow
        case .hold(let combo, _):
            guard KumoroHoldKeys.parse(combo) != nil else { return .block("Those keys can't be held.") }
            if role.contains("secure") { return .block("Kumoro won't hold keys in a password field.") }
            if terminals.contains(app) { return .pause("Holding keys in \(c.app) types into it.") }
            return .allow
        case .release:
            return .allow
        case .open(let name):
            if ScreenPrivacy.blocked(id: nil, name: name, extra: ScreenPrivacy.exclusions) { return .block("\(name) is private.") }
            return .allow
        case .openURL(let u):
            let l = u.lowercased()
            if l.contains("citrix") { return .block("Citrix pages are private.") }
            return .allow
        case .play:
            // Bounded game keys only, into the app in front; never a terminal or a password field.
            if role.contains("secure") { return .block("Kumoro won't press keys in a password field.") }
            if terminals.contains(app) { return .block("Kumoro won't play into \(c.app).") }
            return .allow
        case .drag:
            // Sliders, cards, columns, selections: ordinary. It asks where a drop moves files, grants access or can't be taken back.
            if c.systemPrompt { return .block(systemPromptRefusal) }
            if app == "finder" { return .pause("Dragging in Finder moves files. Go ahead?") }
            if app == "system settings" || terminals.contains(app) { return .pause("Drag this item in \(c.app)?") }
            if let w = consequentialWord(in: c.drop) ?? consequentialWord(in: c.label) ?? ["trash", "bin"].first(where: { mentions(c.drop, $0) }) {
                return .pause("Dropping this on “\(c.drop.isEmpty ? c.label.prefix(40) : c.drop.prefix(40))” looks like a \(w) step.")
            }
            return .allow
        case .draw, .scroll, .wait, .mark, .sketch, .camera, .cameraMark, .cameraDraw, .clearMarks, .style, .speed, .rule:
            return .allow
        }
    }

    /// R13: a planner-chosen web destination must come from the user's own words, not from page text.
    /// Returns a pause reason when the URL's site isn't named in the request, or when it carries query
    /// data the request never contained (a common exfiltration shape). Search engines may carry the
    /// user's own search words.
    static let searchHosts: Set<String> = ["google", "bing", "duckduckgo", "search.yahoo", "ecosia", "startpage", "kagi"]
    static func unrequestedDestination(_ raw: String, goal: String) -> String? {
        guard let url = URL(string: raw), let scheme = url.scheme?.lowercased() else { return "That link isn't a web address." }
        guard scheme == "https" || scheme == "http" else { return "Open \(scheme): link? It wasn't in your request." }
        let host = (url.host ?? "").lowercased()
        guard !host.isEmpty else { return "That link has no site." }
        let ask = goal.lowercased()
        let words = Set(ask.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
        let generic: Set<String> = ["www", "com", "org", "net", "io", "co", "app", "dev", "docs", "en", "m", "uk", "in", "us", "edu", "gov"]
        let labels = host.split(separator: ".").map(String.init).filter { !generic.contains($0) && $0.count >= 2 }
        let named = ask.contains(host) || ask.contains(host.replacingOccurrences(of: "www.", with: ""))
            || (labels.last.map { words.contains($0) } ?? false)   // the site itself, not any subdomain label
        let isSearch = searchHosts.contains(where: { host == $0 + ".com" || host.hasSuffix("." + $0 + ".com") || host.hasPrefix($0 + ".") })
        let queryText = [url.query, url.fragment].compactMap { $0 }.joined(separator: " ").removingPercentEncoding ?? ""
        let queryWords = queryText.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init).filter { $0.count >= 3 }
        let foreign = queryWords.filter { !words.contains($0) && !ask.contains($0) }
        // Music and video sites: a search for the user's own words is the request itself.
        let media = ["youtube.com", "youtu.be", "spotify.com", "music.apple.com", "soundcloud.com"]
        if media.contains(where: { host == $0 || host.hasSuffix("." + $0) }) {
            let items = URLComponents(string: raw)?.queryItems ?? []
            var terms = items.filter { ["q", "query", "search_query", "term"].contains($0.name) }.compactMap(\.value)
            if let r = url.path.range(of: "/search/") { terms.append(String(url.path[r.upperBound...])) }
            let unseen = terms.joined(separator: " ").lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber })
                .map(String.init).filter { $0.count >= 3 && !words.contains($0) && !ask.contains($0) }
            return unseen.isEmpty ? nil : "Search \(host) for words you didn't ask for?"
        }
        if isSearch {
            // Parameter names (q, hl, ie, utf…) are short; any longer unseen word means page-sourced data.
            let unseen = foreign.filter { !["search", "utf", "hl", "client", "safari", "source"].contains($0) }
            return unseen.isEmpty ? nil : "Search for words you didn't ask for on \(host)?"
        }
        guard named else { return "Open \(host)? That site wasn't in your request." }
        if queryText.count > 40 && foreign.count > 3 { return "Open \(host) with extra data in the link?" }
        return nil
    }

    /// A long digit run like a card number, or a key-shaped token.
    static func looksLikeSecret(_ text: String) -> Bool {
        let digits = text.filter(\.isNumber)
        let compact = text.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "-", with: "")
        if digits.count >= 13, digits.count == compact.count, luhn(digits) { return true }
        if text.range(of: #"\b(sk|pk|rk)[-_](live|test|ant)[-_A-Za-z0-9]{12,}"#, options: .regularExpression) != nil { return true }
        if text.range(of: #"\bAKIA[0-9A-Z]{16}\b"#, options: .regularExpression) != nil { return true }
        if text.range(of: #"\bgh[pousr]_[A-Za-z0-9]{20,}"#, options: .regularExpression) != nil { return true }
        return false
    }

    static func luhn(_ digits: String) -> Bool {
        var sum = 0
        for (i, ch) in digits.reversed().enumerated() {
            guard var d = ch.wholeNumberValue else { return false }
            if i % 2 == 1 { d *= 2; if d > 9 { d -= 9 } }
            sum += d
        }
        return sum % 10 == 0
    }

    static func normalized(_ text: String) -> String {
        text.lowercased().replacingOccurrences(of: #"[^a-z0-9' ]"#, with: " ", options: .regularExpression)
            .split(separator: " ").joined(separator: " ")
    }

    /// Spoken or typed confirmations that answer a pause. "Send it" confirms; "send an email to Leah" doesn't.
    static func isConfirmation(_ text: String) -> Bool {
        let t = normalized(text)
        let exact = ["yes", "yeah", "yep", "go ahead", "do it", "send it", "send", "press send", "hit send", "confirm", "ok", "okay",
                     "sure", "approved", "approve", "continue", "delete it", "buy it", "submit", "submit it", "post it", "go", "go for it"]
        let leads = ["yes", "yeah", "yep", "ok", "okay", "sure", "go ahead", "do it", "send it", "go for it"]
        return exact.contains(t) || leads.contains { t.hasPrefix($0 + " ") && t.split(separator: " ").count <= 4 }
    }

    static func isRefusal(_ text: String) -> Bool {
        let t = normalized(text)
        return ["no", "nope", "don't", "do not", "cancel", "stop", "wait", "hold on", "not yet", "never mind", "nevermind"]
            .contains { t == $0 || t.hasPrefix($0 + " ") }
    }
}
