import AppKit
import Foundation

/// The user's own browser, driven like a browser agent (Comet, Claude for Chrome): go to a URL in the current tab and
/// read the page as text instead of squinting at a screenshot. Works with Safari and Chromium browsers through
/// AppleScript; reading the page needs "Allow JavaScript from Apple Events" (asked for once, with instructions).
@MainActor
enum BrowserControl {
    static let chromium = ["Google Chrome", "Brave Browser", "Microsoft Edge", "Arc", "Chromium", "Vivaldi", "Opera"]
    static let all = ["Safari"] + chromium

    private static var available: Set<String> {
        guard !ScreenPrivacy.paused else { return [] }
        return Set(NSWorkspace.shared.runningApplications.filter { !ScreenPrivacy.blocked($0) }.compactMap(\.localizedName))
    }

    /// The browser the user is in (or the one that's open), if any.
    static func front() -> String? {
        guard !ScreenPrivacy.paused else { return nil }
        if let name = ScreenContextService.shared.lastExternalApp?.localizedName, all.contains(name) { return name }
        let running = available
        return all.first { running.contains($0) }
    }

    private static func tab(_ browser: String) -> String {
        browser == "Safari" ? "current tab of front window" : "active tab of front window"
    }

    /// Opens a URL in the current tab of the front browser (a new window if none), else the default browser.
    static func navigate(_ raw: String) throws -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if !s.contains("://") { s = "https://" + s }
        guard let url = URL(string: s), ["http", "https"].contains(url.scheme ?? "") else { throw ToolError.badArgument("navigate needs a web address.") }
        guard let b = front() else {
            NSWorkspace.shared.open(url)
            return "Opened \(url.host ?? s) in your browser."
        }
        let q = SystemControls.appleQuote(url.absoluteString)
        let script = """
        tell application "\(b)"
            activate
            if (count of windows) = 0 then
                open location \(q)
            else
                set URL of \(tab(b)) to \(q)
            end if
        end tell
        """
        do { try SystemControls.script(script) } catch { NSWorkspace.shared.open(url) }
        return "Went to \(url.host ?? s) in \(b)."
    }

    /// Brings forward a tab that already shows one of `prefixes` (the browser, its window, the tab), so "show me" lands
    /// where you were looking instead of opening a second copy. The front browser is tried first. False if none.
    static func show(matching prefixes: [String]) -> Bool {
        guard !prefixes.isEmpty else { return false }
        let running = available
        let conds = prefixes.map { "(u starts with \(SystemControls.appleQuote($0)))" }.joined(separator: " or ")
        let order = ([front()].compactMap { $0 } + all).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        for b in order where running.contains(b) {
            let pick = b == "Safari" ? "set current tab of w to t" : "set active tab index of w to i"
            let script = """
            tell application "\(b)"
                repeat with w in windows
                    set i to 0
                    repeat with t in tabs of w
                        set i to i + 1
                        try
                            set u to URL of t
                            if \(conds) then
                                \(pick)
                                set index of w to 1
                                activate
                                return "yes"
                            end if
                        end try
                    end repeat
                end repeat
                return "no"
            end tell
            """
            if (try? SystemControls.script(script)) == "yes" { return true }
        }
        return false
    }

    /// Reloads every open tab whose address starts with one of `prefixes`, in any running browser. Returns how many.
    /// Safari is sent back to the same address and Chromium browsers reload the tab, so neither needs "Allow JavaScript
    /// from Apple Events". Only browsers that are already running are touched (AppleScript would launch the others).
    @discardableResult
    static func reload(matching prefixes: [String]) -> Int {
        guard !prefixes.isEmpty else { return 0 }
        let running = available
        let conds = prefixes.map { "(u starts with \(SystemControls.appleQuote($0)))" }.joined(separator: " or ")
        var total = 0
        for b in all where running.contains(b) {
            let action = b == "Safari" ? "set URL of t to u" : "reload t"
            let script = """
            tell application "\(b)"
                set n to 0
                repeat with w in windows
                    repeat with t in tabs of w
                        try
                            set u to URL of t
                            if \(conds) then
                                \(action)
                                set n to n + 1
                            end if
                        end try
                    end repeat
                end repeat
                return n
            end tell
            """
            total += Int((try? SystemControls.script(script)) ?? "0") ?? 0
        }
        return total
    }

    /// Title and address of the front tab (no page-reading permission needed).
    static func current() -> (title: String, url: String)? {
        guard let b = front() else { return nil }
        guard let url = try? SystemControls.script("tell application \"\(b)\" to get URL of \(tab(b))"), !url.isEmpty else { return nil }
        let title = (try? SystemControls.script("tell application \"\(b)\" to get \(b == "Safari" ? "name" : "title") of \(tab(b))")) ?? ""
        return (title, url)
    }

    /// Runs JavaScript in the front tab; nil when the browser doesn't allow JavaScript from Apple Events.
    static func runJS(_ js: String) -> String? {
        guard let b = front() else { return nil }
        let run = b == "Safari"
            ? "tell application \"Safari\" to do JavaScript \(SystemControls.appleQuote(js)) in current tab of front window"
            : "tell application \"\(b)\" to execute active tab of front window javascript \(SystemControls.appleQuote(js))"
        return try? SystemControls.script(run)
    }

    /// The page element at a screen point (top-left screen coordinates, in points): its selector path, a few styles
    /// and the start of its HTML, so a coding agent can find it in the source.
    static func element(atScreen p: CGPoint) -> String? {
        let js = """
        (function(x,y){var top=window.screenY+(window.outerHeight-window.innerHeight),left=window.screenX+(window.outerWidth-window.innerWidth)/2;\
        var e=document.elementFromPoint(x-left,y-top);if(!e)return '';var path=[];\
        for(var n=e;n&&n.nodeType===1&&path.length<6;n=n.parentElement){var s=n.tagName.toLowerCase();\
        if(n.id)s+='#'+n.id;else if(n.classList.length)s+='.'+Array.from(n.classList).slice(0,3).join('.');path.unshift(s);}\
        var c=getComputedStyle(e);return 'Selector: '+path.join(' > ')+'\\nStyles: color '+c.color+'; background '+c.backgroundColor+\
        '; font-size '+c.fontSize+'; padding '+c.padding+'\\nHTML: '+e.outerHTML.slice(0,1500);})(\(Int(p.x)),\(Int(p.y)))
        """
        guard let out = runJS(js)?.trimmingCharacters(in: .whitespacesAndNewlines), !out.isEmpty else { return nil }
        return out
    }

    /// Title, address and visible text of the front tab.
    static func readPage(limit: Int = 12_000) throws -> String {
        guard let b = front() else { throw ToolError.failed("No browser is open. Use navigate first.") }
        let url = (try? SystemControls.script("tell application \"\(b)\" to get URL of \(tab(b))")) ?? ""
        let title = (try? SystemControls.script("tell application \"\(b)\" to get \(b == "Safari" ? "name" : "title") of \(tab(b))")) ?? ""
        let js = "(document.body ? document.body.innerText : '').slice(0, \(limit))"
        let run = b == "Safari"
            ? "tell application \"Safari\" to do JavaScript \(SystemControls.appleQuote(js)) in current tab of front window"
            : "tell application \"\(b)\" to execute active tab of front window javascript \(SystemControls.appleQuote(js))"
        do {
            let text = try SystemControls.script(run)
            return "\(title)\n\(url)\n\n\(text.isEmpty ? "(the page has no readable text yet — wait and try again)" : text)"
        } catch {
            let how = b == "Safari" ? "Safari › Settings › Advanced › Show features for web developers, then Develop › Allow JavaScript from Apple Events"
                                    : "\(b) › View › Developer › Allow JavaScript from Apple Events"
            return "\(title)\n\(url)\n\n(I can't read this page's text until JavaScript from Apple Events is allowed: \(how). Use the screenshot instead for now.)"
        }
    }
}
