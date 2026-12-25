import AppKit
import Foundation
import CoreGraphics

/// A planner can select a bounded local controller, never supply executable code.
/// Area is normalized to the screenshot. Player position is relative to that area.
struct KumoroGamePlan: Equatable {
    enum Kind: String, CaseIterable {
        case auto, typingRunner = "typing-runner", passage, replay, rules, cues, words, falling, follow, dodge, jump, signals, maneuver
        case navigate, alignX = "align-x", alignY = "align-y", glide, hurdle
        var scene: Bool { [.navigate, .alignX, .alignY, .glide, .hurdle].contains(self) }
        var visual: Bool { scene || self == .follow || self == .dodge || self == .jump }
    }
    var area: CGRect?
    var player: CGPoint?
    var controls = "arrows"
    var palette: KumoroGameScene.Palette?
    var moves: [KumoroGameManeuver.Move] = []
    /// For a maneuver: the player's color, so the plan is watched (progress, lives, level end).
    var avatar: KumoroGameScene.Paint?
    /// For replay: which saved level ("1").
    var level: String?
    /// For rules: the model's reflexes.
    var rules: KumoroGameRules.Setup?
    var signals: [KumoroGameSignals.Binding] = []

    static func parse(_ fields: [String: Any], kind: Kind, pictureSize: CGSize?) throws -> Self {
        var plan = Self()
        func numbers(_ name: String, count: Int) throws -> [Double] {
            guard let a = fields[name] as? [NSNumber], a.count == count,
                  a.allSatisfy({ CFGetTypeID($0) != CFBooleanGetTypeID() && $0.doubleValue.isFinite })
            else { throw KumoroParseError.badField(name) }
            return a.map(\.doubleValue)
        }
        if fields["area"] != nil {
            let a = try numbers("area", count: 4)
            guard let size = pictureSize, a[0] >= 0, a[1] >= 0, a[2] >= 32, a[3] >= 24,
                  a[0] + a[2] <= size.width, a[1] + a[3] <= size.height else { throw KumoroParseError.badField("area") }
            plan.area = CGRect(x: a[0] / size.width, y: a[1] / size.height, width: a[2] / size.width, height: a[3] / size.height)
        }
        if fields["player"] != nil {
            let a = try numbers("player", count: 2)
            guard kind.visual, a.allSatisfy({ (0.03...0.97).contains($0) }) else { throw KumoroParseError.badField("player") }
            plan.player = CGPoint(x: a[0], y: a[1])
        }
        if let control = fields["controls"] {
            let allowed: [String] = switch kind {
            case .jump, .glide, .hurdle: ["space", "up", "w"]
            case .navigate, .alignX, .alignY: ["arrows", "wasd"]
            default: ["arrows", "ad"]
            }
            guard kind.visual, let key = control as? String, allowed.contains(key) else { throw KumoroParseError.badField("controls") }
            plan.controls = key
        }
        guard !kind.visual || (plan.area != nil && plan.player != nil && fields["controls"] != nil) else {
            throw KumoroParseError.badField("area, player and controls")
        }
        if kind == .replay {
            guard let l = fields["level"] as? String ?? (fields["level"] as? NSNumber)?.stringValue,
                  let n = KumoroAttempts.level(in: "level " + l) else { throw KumoroParseError.badField("level") }
            plan.level = n
            plan.avatar = try fields["avatar"].map { try KumoroGameScene.Paint($0, "avatar") }
        }
        if kind == .rules {
            plan.rules = try KumoroGameRules.parse(fields)
            plan.avatar = try fields["avatar"].map { try KumoroGameScene.Paint($0, "avatar") }
        }
        if kind == .maneuver, let a = fields["avatar"] {
            guard fields["target"] == nil, fields["wall"] == nil else { throw KumoroParseError.badField("avatar") }
            plan.avatar = try KumoroGameScene.Paint(a, "avatar")
        } else if kind != .replay, kind != .rules, kind.scene || ["avatar", "target", "wall"].contains(where: { fields[$0] != nil }) {
            guard kind.scene else { throw KumoroParseError.badField("avatar") }
            plan.palette = try KumoroGameScene.Palette(fields, kind: kind)
        }
        if kind == .maneuver || fields["moves"] != nil {
            guard kind == .maneuver, plan.area == nil else { throw KumoroParseError.badField("moves") }
            plan.moves = try KumoroGameManeuver.Move.parse(fields["moves"])
        }
        if kind == .signals || fields["signals"] != nil {
            guard kind == .signals, plan.area != nil, let rules = fields["signals"] as? [[String: Any]],
                  (1...8).contains(rules.count) else { throw KumoroParseError.badField("signals") }
            plan.signals = try rules.map(KumoroGameSignals.Binding.init)
        }
        if kind == .words || kind == .falling {
            guard plan.area != nil else { throw KumoroParseError.badField("area") }
        }
        return plan
    }

    static let guidance = """
    Playing a game. Inspect the visible rules, playfield and controls. Start the requested game if necessary and look again. \
    Never ask the user during a game: if something isn't working, try a different approach yourself (up to 12 tries). \
    Use play alone, next done for a live controller or continue for a maneuver. Pick the matching local behavior regardless of game title.
    passage = a typing test: a paragraph of words to type in order (Kumoro reads and types it all locally). \
    typing-runner = a character runs on its own and a changing on-screen prompt such as "Hit A to jump" names the key. cues = explicit changing "Press X" or "Type: word" prompts. \
    words = one changing isolated word or letter (crop tightly around its slot). falling = moving words or letters, type the lowest first. \
    follow = move a bottom paddle toward a moving object. dodge = move sideways away from descending obstacles. \
    jump = jump over obstacles moving from right to left. Only choose a visual behavior on a plain contrasting background.
    Supply area [left,top,width,height] in screenshot pixels, excluding surrounding UI, required for words, falling and visual behaviors. \
    For follow/dodge/jump also provide player center [x,y] as fractions of that area and confirmed controls ("arrows" or "ad" for \
    follow/dodge, "space", "up" or "w" for jump). Example {"op":"play","game":"follow","area":[100,90,640,480],"player":[0.5,0.9],"controls":"arrows"}.
    For 2D games with distinctive colors choose by mechanics. Supply area, player and controls as above plus "avatar" (player color). \
    Use red, green, blue, yellow, orange, purple, dark, bright or #RRGGBB. Crop out scores and menus. Choose colors unique to the objects.
    navigate = four-way maze or collect items. Set target to the goal/item color and optional wall to the obstacle color. \
    align-x or align-y = track the target color horizontally or vertically, including side paddles. Use arrows or wasd.
    glide = tap to rise through scrolling gaps. hurdle = automatic rightward runner jumping blocks or holes. \
    For both set wall to barrier color (including ground for hurdle) and controls to space, up or w.
    Example {"op":"play","game":"navigate","area":[60,80,640,480],"player":[0.25,0.38],"controls":"wasd","avatar":"blue","target":"yellow","wall":"red"}.
    Use next continue for scene controls. Inspect the result before claiming success. For board, mouse and turn-based games use a single \
    verified click, drag or key per decision and look again. Check any changed rules or end screen before continuing.
    For other reaction games use signals when a known key responds to a color appearing in a fixed zone (e.g. a rhythm lane). \
    Set area to the playfield, then up to eight signals. Zone is [left,top,width,height] in fractions of area. \
    Colors are red, green, blue, yellow, orange, purple, bright or dark. Keys are single letters, digits, left, right, up, down or space. Hold is 0.02 to 0.4 seconds. \
    Example {"op":"play","game":"signals","area":[100,90,640,480],"signals":[{"zone":[0.1,0.75,0.12,0.08],"color":"green","key":"f","hold":0.06}]}.
    For anything that repeats (keep accelerating, keep steering on the road, keep running and jump when stuck, wait for a \
    text and press a key) prefer rules: Kumoro checks them every frame and acts in milliseconds, without a turn per move. \
    {"op":"play","game":"rules","avatar":"red","hold":["w"],"for":20,"rules":[{"do":{"follow":"#555555","keys":["a","d"]}},\
    {"when":{"text":"finished"},"do":{"stop":"finished"}}]}. \
    Sensors: always, player left/right/above/below of a fraction, align left/right of a color band (road, lane, platform) \
    with margin, color present/absent in zone [x,y,w,h] (fractions), scroll stopped/moving for seconds, text, life lost, \
    number next to a label below/above a value ({"number":"km/h","below":150}), all of 2-4 of these ({"all":[...]}). \
    Actions: press key with hold (0.03-2 s); keep key (held down while the condition is true, released when it isn't: \
    {"keep":"space"}, up to 3); click a point [x,y] of the area or the biggest patch of a color ({"click":"red"}; every \
    0.1 s or more; never links); follow a color band smoothly with a left/right key pair ({"follow":"#555555","keys":["a","d"]}, \
    optional ahead 0-0.6 and gain 0.2-5; one per set; the way to stay on a road, lane or path); stop with a reason. Several keys and rules run at once. Optional every (seconds between \
    firings), hold (keys held all run), for (1-60 s). Colors: red, green, blue, yellow, orange, purple, dark, bright or #RRGGBB. It reports what fired and what happened.
    For driving, platforming or other held controls, use maneuver: a plan of 1-8 moves [key,startSeconds,holdSeconds] that \
    looks ahead (about 5 moves: what to do through the next obstacles). Use only confirmed arrows (up/down/left/right), \
    w/a/s/d or space. Begin at 0, end within 8 seconds, each hold up to 6. Keys can overlap (jump while running). \
    Add "avatar" (the player's color: red, green, blue, yellow, orange, purple, dark, bright or #RRGGBB) so Kumoro watches the plan: \
    it reports progress in screens, lives, a lost life (the plan stops there) and level-complete. \
    Example {"op":"play","game":"maneuver","avatar":"red","moves":[["right",0,1.5],["up",1.1,0.3],["right",1.5,1.2]]}. \
    Read the ATTEMPTS log: after a lost life change one specific thing (jump earlier or later, hold shorter, wait for an enemy); \
    never resend a plan that failed at the same place.
    If none fits, use ordinary short, verified game moves based on the current board. Never invent future moves, select a strategy \
    that already failed, type into chat, buy items or submit scores. If controls are unclear, ask.
    """
}

/// Keep a round attached to the same window and document even when two tabs
/// share a process. Neither the title nor document identifier is logged.
struct KumoroGameFocus: Equatable {
    let title: String
    let document: String
    let webFrame: String
    var webBounds: CGRect? = nil
    /// The focused top-level page's bounds (no embedded frame), for watched plans and rules: the page, not the browser.
    var pageBounds: CGRect? = nil

    static let refocus = "Kumoro stopped sending keys. Click inside the window, then ask Kumoro again."

    // A game can update its score in the window title during a round. Prefer the
    // document when available, and track focused web content inside the page.
    func matches(_ other: Self) -> Bool {
        guard document == other.document, webFrame == other.webFrame else { return false }
        return !document.isEmpty || title == other.title
    }

    private static func url(_ element: AXUIElement, _ attribute: String) -> String {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return "" }
        return (value as? URL)?.absoluteString ?? (value as? String) ?? ""
    }


    @MainActor static func current(_ target: KumoroKeyboardTarget, measure: Bool = false) -> Self? {
        guard !NSEvent.modifierFlags.contains(.command), !NSEvent.modifierFlags.contains(.option),
              !NSEvent.modifierFlags.contains(.control) else { return nil }
        let app = AXUIElementCreateApplication(target.pid)
        AXUIElementSetMessagingTimeout(app, 0.12)
        var window: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &window) == .success,
              let window, CFGetTypeID(window) == AXUIElementGetTypeID() else { return nil }
        let win = window as! AXUIElement
        let title = ScreenControls.str(win, kAXTitleAttribute) ?? ""
        let document = url(win, kAXDocumentAttribute)
        guard !title.isEmpty || !document.isEmpty else { return nil }
        var element: CFTypeRef?
        var frame = ""
        var bounds: CGRect?
        var page: CGRect?
        if AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &element) == .success,
           let element, CFGetTypeID(element) == AXUIElementGetTypeID() {
            let focused = element as! AXUIElement
            let role = ScreenControls.str(focused, kAXRoleAttribute)
            if role == "AXWebArea" {
                frame = url(focused, kAXURLAttribute)
                // The page itself and a field inside it are the same document (typing tests move focus between them).
                if frame == document { frame = "" }
                if measure, !frame.isEmpty, frame != document { bounds = ScreenControls.axFrame(focused) }
                if measure, frame.isEmpty { page = ScreenControls.axFrame(focused) }
            }
            // A focused control would take the keys (Space presses a button), unless it's disabled (a Start button
            // the page turned off once the game began).
            if role == "AXLink" || role == "AXButton" || role == "AXMenuItem" {
                var enabled: CFTypeRef?
                let off = AXUIElementCopyAttributeValue(focused, kAXEnabledAttribute as CFString, &enabled) == .success
                    && (enabled as? Bool) == false
                if !off { return nil }
            }
        }
        return Self(title: title, document: document, webFrame: frame, webBounds: bounds, pageBounds: page)
    }
}
