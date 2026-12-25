import AppKit

/// A user-requested image, separate from the numbered JPEG sent to the planner.
struct KumoroScreenshot {
    let png: Data
    let source: String
    let scope: KumoroScope
    var pasted = false

    static func capture(_ look: KumoroLook, rect: CGRect?, scope: KumoroScope) -> Self? {
        guard let image = look.cleanFrame else { return nil }
        let size = look.viewport.pictureSize
        let bounds = CGRect(origin: .zero, size: size)
        let region = rect ?? bounds
        guard !region.isEmpty, bounds.contains(region) else { return nil }
        let pixels = region.applying(CGAffineTransform(scaleX: CGFloat(image.width) / size.width,
                                                      y: CGFloat(image.height) / size.height)).integral
        guard let crop = image.cropping(to: pixels),
              let png = NSBitmapImageRep(cgImage: crop).representation(using: .png, properties: [:]) else { return nil }
        return Self(png: png, source: look.app, scope: scope)
    }

    static func matches(_ text: String, _ pattern: String) -> Bool {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Separate the source from the later destination before looking up windows.
    static func route(_ text: String) -> (source: String, destination: String?) {
        guard let split = text.range(of: #"(?i)\b(?:paste|attach|insert|put|add)\b"#, options: .regularExpression) else {
            return (text, nil)
        }
        let source = String(text[..<split.lowerBound])
        let destination = String(text[split.lowerBound...])
        if matches(destination, #"\b(?:into|in|to) (?:a |the |my |a new |apple )?notes?\b"#) {
            return (source, "Notes")
        }
        return (source, destination)
    }

    static func requestsCapture(_ text: String) -> Bool {
        matches(text, #"\b(?:take|grab|capture|snap|make|copy|new|fresh|another|retake)\b.{0,70}\bscreen[ -]?shot\b|^\s*(?:(?:can|could|would) you )?(?:please )?screenshot\b|\b(?:capture|screenshot) (?:this|that|the) (?:window|log|screen|error|page|section|game|area|region)\b"#)
        && !matches(text, #"\b(?:do not|don't|don’t|never)\s+(?:take|capture|copy|screenshot|grab|snap)\b"#)
    }

    static func requestsPaste(_ text: String) -> Bool {
        matches(text, #"\b(?:paste|attach|insert)\b|\b(?:put|add)\b.*\b(?:in|into|to) (?:a |the |my |a new |apple )?notes?\b"#) && !matches(text, #"\b(?:do not|don't|don’t|never|without)\s+(?:paste|attach|insert|put|add)"#)
    }

    /// Retain the source when the user corrects the crop. A new crop never resends an earlier attachment.
    static func continuedRequest(_ text: String, pending: String?, previousSource: String?) -> String {
        if let pending, isFollowUp(text) {
            if matches(text, #"\b(?:other|second|left|right) (?:screen|display|monitor)\b"#),
               let split = pending.range(of: #"(?i)\b(?:paste|attach|insert|put|add)\b"#, options: .regularExpression) {
                return String(pending[..<split.lowerBound]) + " " + text + " " + String(pending[split.lowerBound...])
            }
            return pending + " — " + text
        }
        if let previousSource, matches(text, #"^\s*(?:no[, ]+|actually[, ]+)?(?:just|only|crop to) (?:the |that )?(?:game|error|log|top|bottom|left|right|middle|center|selected)\b"#) {
            return previousSource + " — " + text
        }
        return text
    }

    /// True for short clarifications or destination refinements following a screenshot prompt/question.
    static func isFollowUp(_ text: String) -> Bool {
        guard !requestsCapture(text) else { return false }
        return matches(
            text,
            #"^\s*(?:(?:yes|yeah|yep|sure|correct|right|exactly|go ahead|do it|please do)\b|on (?:the )?(?:other|second|left|right) (?:screen|display|monitor)|that (?:one|part|section|region|area)|this (?:one|part|section|region|area)|the (?:game|error|log|top|bottom|left|right|middle|center|whole|full|first|last)\b|just (?:the|this|that)\b|only (?:the|this|that)\b|(?:in|into|to|from)\s+\p{L}[\p{L}0-9 .-]{1,40}\s*[.!?]?\s*$)"#
        )
    }

    /// Restrict both streamed action lines and complete JSON batches. After a paste, only observe.
    static func allows(_ step: KumoroStep, goal: String, scope: KumoroScope, pasted: Bool) -> Bool {
        guard !pasted else { return false }
        switch step {
        case .screenshot, .copyScreenshot, .pasteScreenshot, .scroll, .click: return true
        case .open(let app): return KumoroSession.allowedSwitch(app, goal: goal, scope: scope)
        case .key(let combo):
            return ["tab", "shift+tab", "escape", "pageup", "pagedown", "up", "down"].contains(combo.lowercased())
        default: return false
        }
    }

    static func instructions(capture: Bool, available: Bool, paste: Bool, copy: Bool) -> String {
        var lines = ["SCREENSHOT: Use ONE JSON step per turn, next continue. Continue the original task. Do not ask for capture permission, window activation or instructions already given. Never guess a filename or ask where a new image is saved."]
        if capture {
            lines.append(#"Reveal the requested content first (expand a matching collapsed log yourself), then on a fresh picture use {"op":"screenshot","rect":[x,y,width,height]} in picture pixels, top left. Crop tightly for a log, error or section. Omit rect only for the whole focused window. Capture before switching apps."#)
        }
        if available {
            lines.append("A clean screenshot is already held in this session. Reuse it without looking for a file.")
            if copy { lines.append(#"Copy it with {"op":"copy_screenshot"}."#) }
            if paste {
                lines.append(#"Open the requested app yourself (spoken spaced names can map to one-word app names), focus the draft, then {"op":"paste_screenshot"}. Never use a plain paste shortcut. Verify the attachment visually, never send."#)
            }
        }
        return lines.joined(separator: "\n")
    }
}

/// Bind the approved image to the exact field across approval and keyboard dispatch.
struct KumoroImagePaste {
    let png: Data
    let target: KumoroInputState

    @MainActor func paste(using driver: ScreenDriver, board: NSPasteboard = .general) async throws {
        let generation = board.changeCount
        let saved = try (board.pasteboardItems ?? []).map { item in
            let copy = NSPasteboardItem()
            for type in item.types {
                guard let data = item.data(forType: type), copy.setData(data, forType: type) else {
                    throw KumoroActError.failed("Couldn’t preserve the clipboard.")
                }
            }
            return copy
        }
        try Task.checkCancellation()
        guard generation == board.changeCount, target == KumoroInputGuard.read(), !target.blocked else {
            throw KumoroActError.failed("The destination or clipboard changed.")
        }
        board.clearContents()
        let written = board.setData(png, forType: .png)
        let staged = board.changeCount
        defer {
            if board.changeCount == staged {
                board.clearContents()
                if !saved.isEmpty { board.writeObjects(saved) }
            }
        }
        guard written, target == KumoroInputGuard.read(), board.changeCount == staged else {
            throw KumoroActError.failed("Couldn’t safely paste the screenshot.")
        }
        try await driver.key("cmd+v")
        try? await Task.sleep(for: .milliseconds(450))
    }
}
