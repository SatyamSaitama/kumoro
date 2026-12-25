import Carbon.HIToolbox
import Foundation

/// System-wide shortcuts via Carbon hot keys. These don't need Accessibility permission
/// and report both press and release, which push-to-talk needs.
final class HotKeyCenter {
    static let shared = HotKeyCenter()

    private var refs: [UInt32: EventHotKeyRef] = [:]
    fileprivate var handlers: [UInt32: (Bool) -> Void] = [:]
    private var installed = false

    func register(id: UInt32, _ spec: HotKeySpec, handler: @escaping (_ pressed: Bool) -> Void) -> Bool {
        installIfNeeded()
        unregister(id)
        var ref: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: OSType(0x4C43_4D50), id: id)  // 'LCMP'
        let status = RegisterEventHotKey(spec.keyCode, spec.modifiers, hotKeyID, GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let ref else { return false }
        refs[id] = ref
        handlers[id] = handler
        return true
    }

    func unregister(_ id: UInt32) {
        if let r = refs.removeValue(forKey: id) { UnregisterEventHotKey(r) }
        handlers[id] = nil
    }

    private func installIfNeeded() {
        guard !installed else { return }
        installed = true
        var types = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                     EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))]
        InstallEventHandler(GetApplicationEventTarget(), hotKeyCallback, 2, &types, nil, nil)
    }
}

private func hotKeyCallback(_ next: EventHandlerCallRef?, _ event: EventRef?, _ userData: UnsafeMutableRawPointer?) -> OSStatus {
    guard let event else { return noErr }
    var hk = EventHotKeyID()
    GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                      nil, MemoryLayout<EventHotKeyID>.size, nil, &hk)
    let pressed = GetEventKind(event) == UInt32(kEventHotKeyPressed)
    if let handler = HotKeyCenter.shared.handlers[hk.id] {
        DispatchQueue.main.async { handler(pressed) }
    }
    return noErr
}

extension HotKeySpec {
    static let modifierChoices: [(symbol: String, name: String, mask: UInt32)] = [
        ("⌃", "Control", UInt32(controlKey)), ("⌥", "Option", UInt32(optionKey)),
        ("⇧", "Shift", UInt32(shiftKey)), ("⌘", "Command", UInt32(cmdKey)),
    ]

    static let keyChoices: [(name: String, code: UInt32)] = {
        var keys: [(String, UInt32)] = [("Space", UInt32(kVK_Space)), ("Return", UInt32(kVK_Return))]
        let letters: [(String, Int)] = [("A", kVK_ANSI_A), ("B", kVK_ANSI_B), ("C", kVK_ANSI_C), ("D", kVK_ANSI_D),
            ("E", kVK_ANSI_E), ("F", kVK_ANSI_F), ("G", kVK_ANSI_G), ("H", kVK_ANSI_H), ("I", kVK_ANSI_I),
            ("J", kVK_ANSI_J), ("K", kVK_ANSI_K), ("L", kVK_ANSI_L), ("M", kVK_ANSI_M), ("N", kVK_ANSI_N),
            ("O", kVK_ANSI_O), ("P", kVK_ANSI_P), ("Q", kVK_ANSI_Q), ("R", kVK_ANSI_R), ("S", kVK_ANSI_S),
            ("T", kVK_ANSI_T), ("U", kVK_ANSI_U), ("V", kVK_ANSI_V), ("W", kVK_ANSI_W), ("X", kVK_ANSI_X),
            ("Y", kVK_ANSI_Y), ("Z", kVK_ANSI_Z), ("0", kVK_ANSI_0), ("1", kVK_ANSI_1), ("2", kVK_ANSI_2),
            ("3", kVK_ANSI_3), ("4", kVK_ANSI_4), ("5", kVK_ANSI_5), ("6", kVK_ANSI_6), ("7", kVK_ANSI_7),
            ("8", kVK_ANSI_8), ("9", kVK_ANSI_9), ("`", kVK_ANSI_Grave), ("/", kVK_ANSI_Slash)]
        keys += letters.map { ($0.0, UInt32($0.1)) }
        return keys
    }()

    var keyName: String { Self.keyChoices.first { $0.code == keyCode }?.name ?? "Key \(keyCode)" }

    var display: String {
        Self.modifierChoices.filter { modifiers & $0.mask != 0 }.map(\.symbol).joined() + keyName
    }

    var spokenDisplay: String {
        (Self.modifierChoices.filter { modifiers & $0.mask != 0 }.map(\.name) + [keyName]).joined(separator: " ")
    }
}
