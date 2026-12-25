import AppKit

enum KumoroLabelCommand: Equatable {
    case show(links: Bool), hide, click(Int, right: Bool, open: Bool), drag(Int, Int)
    case named(String)
    case grid, zoom(Int), nudge(String), preview(Int), invalid

    static func parse(_ text: String) -> Self? {
        var phrase = KumoroGate.normalized(text)
        for prefix in ["actually ", "no ", "instead "] where phrase.hasPrefix(prefix) {
            phrase.removeFirst(prefix.count)
        }
        switch phrase {
        case "show numbers", "show labels": return .show(links: false)
        case "show links": return .show(links: true)
        case "hide numbers", "hide labels", "hide grid": return .hide
        case "show grid", "zoom grid": return .grid
        case "nudge left", "nudge right", "nudge up", "nudge down": return .nudge(String(phrase.dropFirst(6)))
        default: break
        }
        let words = phrase.replacingOccurrences(of: "right click", with: "rightclick")
            .split(separator: " ").filter { $0 != "number" }
        guard let verb = words.first, ["click","rightclick","drag","open","zoom","preview"].contains(verb), words.count >= 2 else { return nil }
        func number(_ word: Substring) -> Int? {
            Int(word) ?? "zero one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen seventeen eighteen nineteen twenty".split(separator: " ").firstIndex(of: word)
        }
        guard let n = number(words[1]) else {
            if phrase.contains(" number ") { return .invalid }
            if verb == "click", !phrase.contains(" and "), !phrase.contains(" then ") {
                return .named(words.dropFirst().joined(separator: " "))
            }
            return nil
        }
        guard words.count == 2 else {
            if verb == "drag", words.count == 4, words[2] == "to", let end = number(words[3]) { return .drag(n, end) }
            return .invalid
        }
        switch verb {
        case "preview": return .preview(n)
        case "zoom": return .zoom(n)
        case "drag": return .invalid
        default: return .click(n, right: verb == "rightclick", open: verb == "open")
        }
    }
}

/// Keep only the in-memory layout, never the screenshot. IDs are local to one observation.
struct KumoroLabels {
    let anchor: KumoroAnchor
    let light: [UInt8]
    let viewport: KumoroViewport
    let elements: [KumoroLook.Element]
    let url: String?
    var entries: [(rect: CGRect, target: KumoroTarget)]
    var grid: Bool
    var preview: Int?

    init?(_ look: KumoroLook, links: Bool = false, grid area: CGRect? = nil) {
        guard let anchor = look.anchor, anchor.window != nil else { return nil }
        self.anchor = anchor
        light = look.layoutLight
        viewport = look.viewport
        elements = look.elements
        url = look.url
        grid = area != nil
        entries = []
        if let area {
            let w = area.width / 3, h = area.height / 3
            guard min(w,h) >= 3 else { return nil }
            for i in 0..<9 {
                let rect = CGRect(x: area.minX + CGFloat(i % 3) * w, y: area.minY + CGFloat(i / 3) * h, width: w, height: h)
                entries.append((rect, .point(rect.center)))
            }
        } else {
            for e in elements where !e.role.contains("secure") && e.handle?.state.enabled != false && (!links || e.role == "link") {
                let r = e.rect
                guard !r.isEmpty, CGRect(x: 0,y: 0,width: 1,height: 1).contains(r), r.width * r.height < 0.45 else { continue }
                entries.append((CGRect(x: r.minX * viewport.pictureSize.width, y: r.minY * viewport.pictureSize.height,
                                       width: r.width * viewport.pictureSize.width, height: r.height * viewport.pictureSize.height), .element(e.id)))
                if entries.count == 99 { break }
            }
        }
        if entries.isEmpty { return nil }
    }

    func matches(_ look: KumoroLook) -> Bool {
        guard light.count == look.layoutLight.count else { return false }
        if !light.isEmpty, KumoroMemory.changedRegion(light, look.layoutLight, cols: 64, rows: 48, threshold: 35) != nil { return false }
        return anchor.window == look.anchor?.window && anchor.drift(to: look.anchor, strict: true) == nil &&
        viewport == look.viewport && elements == look.elements && url == look.url
    }

    /// Whether `step`, planned on this reading, still means the same thing on `look`: same window, view and page,
    /// and each element it targets is still there with the same role and text, in about the same place.
    /// Unrelated changes (a tab title, a clock, recognized text elsewhere) don't matter. A step with point
    /// targets or none falls back to the whole-reading check.
    func stillTargets(_ step: KumoroStep, in look: KumoroLook) -> Bool {
        guard anchor.window == look.anchor?.window, anchor.drift(to: look.anchor, strict: true) == nil,
              viewport == look.viewport, url == look.url else { return false }
        var ids: [String] = []
        switch step {
        case .click(.element(let id), _, _): ids = [id]
        case .type(.element(let id)?, _, _): ids = [id]
        case .scroll(.element(let id)?, _, _): ids = [id]
        case .drag(.element(let a), .element(let b)): ids = [a, b]
        case .pasteScreenshot, .key, .type(nil, _, _):
            // Keyboard input goes to the same window and page (checked above); focus may have moved by an earlier step.
            return true
        default: return matches(look)
        }
        return ids.allSatisfy { id in
            guard let old = elements.first(where: { $0.id == id }) else { return false }
            return look.elements.filter { Self.same($0, old) }.count == 1
        }
    }

    private static func same(_ a: KumoroLook.Element, _ b: KumoroLook.Element) -> Bool {
        a.role == b.role && a.text == b.text && abs(a.rect.midX - b.rect.midX) < 0.01 && abs(a.rect.midY - b.rect.midY) < 0.01
    }

    @MainActor func ownsTargets(of step: KumoroStep, in look: KumoroLook) -> Bool {
        let targets: [KumoroTarget]
        switch step {
        case .click(let t, _, _): targets = [t]
        case .drag(let from, let to): targets = [from, to]
        case .press(let t, _): targets = [t]
        default: return false
        }
        return targets.allSatisfy { target in
            let point: CGPoint
            switch target {
            case .point(let p): point = p
            case .element(let id):
                guard let e = look.element(id) else { return false }
                point = look.center(e)
            }
            let global = viewport.global(point)
            return ScreenPrivacy.allowsPress(at: global) && KumoroWindowUnder.at(global)?.window == anchor.window
        }
    }

    func entry(_ n: Int) -> (rect: CGRect, target: KumoroTarget)? {
        guard n > 0, n <= entries.count else { return nil }
        return entries[n - 1]
    }

    mutating func nudge(_ direction: String) -> Bool {
        guard grid, let preview, let old = entry(preview) else { return false }
        let rect = old.rect.offsetBy(dx: direction == "left" ? -4 : direction == "right" ? 4 : 0,
                                     dy: direction == "up" ? -4 : direction == "down" ? 4 : 0)
        guard CGRect(origin: .zero, size: viewport.pictureSize).contains(rect.center) else { return false }
        entries[preview - 1] = (rect, .point(rect.center))
        return true
    }
}

private extension CGRect {
    var center: CGPoint { CGPoint(x: midX, y: midY) }
}
