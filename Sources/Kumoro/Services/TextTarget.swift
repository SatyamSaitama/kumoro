import AppKit
import ApplicationServices

/// The text a request like "fix the grammar" means: what's selected in the app you were using, or else everything in the
/// text box you were typing in. Read through Accessibility; never from a password field.
@MainActor
enum TextTarget {
    struct Found {
        var text: String
        /// The selection (replace just that), as opposed to the whole box.
        var isSelection: Bool
        var app: NSRunningApplication
    }
    enum Result { case found(Found), secure, nothing }

    static func find() -> Result {
        guard AXIsProcessTrusted(), let app = ScreenContextService.shared.lastExternalApp, let e = focusedElement(app) else { return .nothing }
        if ScreenControls.str(e, kAXSubroleAttribute) == "AXSecureTextField" { return .secure }
        if let sel = raw(e, kAXSelectedTextAttribute), !sel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .found(Found(text: sel, isSelection: true, app: app))
        }
        let role = ScreenControls.str(e, kAXRoleAttribute) ?? ""
        if ["AXTextArea", "AXTextField", "AXComboBox", "AXWebArea"].contains(role),
           let v = raw(e, kAXValueAttribute), !v.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .found(Found(text: v, isSelection: false, app: app))
        }
        return .nothing
    }

    /// The whole text of the box that has the cursor, to check a replacement landed (nil when the app won't say).
    static func fieldValue() -> String? {
        guard AXIsProcessTrusted(), let app = ScreenContextService.shared.lastExternalApp, let e = focusedElement(app) else { return nil }
        return raw(e, kAXValueAttribute)
    }

    /// Exactly as the app has it: spaces and line breaks at the ends matter when the text is put back.
    private static func raw(_ e: AXUIElement, _ attr: String) -> String? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, attr as CFString, &v) == .success else { return nil }
        return v as? String
    }

    private static func focusedElement(_ app: NSRunningApplication) -> AXUIElement? {
        let ax = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(ax, 0.6)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(ax, kAXFocusedUIElementAttribute as CFString, &focused) == .success, let f = focused else { return nil }
        return (f as! AXUIElement)
    }
}
