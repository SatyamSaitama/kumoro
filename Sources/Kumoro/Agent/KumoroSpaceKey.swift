import AppKit

/// Space to cut in: while Kumoro is talking or working, Space (with no modifier keys) stops it and it listens. The
/// key is kept from the app in front then, so a page doesn't scroll; at other times Space types as usual. Needs the
/// Accessibility permission Kumoro already uses to act; without it Space still interrupts, but also reaches the app.
@MainActor
final class KumoroSpaceKey {
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var monitor: Any?
    private let takes: () -> Bool
    private let pressed: () -> Void
    private let released: () -> Void
    /// The keyUp of a Space that was taken is taken too.
    private var swallowingUp = false

    init(takes: @escaping () -> Bool, pressed: @escaping () -> Void, released: @escaping () -> Void = {}) {
        self.takes = takes
        self.released = released
        self.pressed = pressed
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue) | CGEventMask(1 << CGEventType.keyUp.rawValue)
        let me = Unmanaged.passUnretained(self).toOpaque()
        if let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                       eventsOfInterest: mask, callback: { _, type, event, info in
            guard let info else { return Unmanaged.passUnretained(event) }
            let key = Unmanaged<KumoroSpaceKey>.fromOpaque(info).takeUnretainedValue()
            return MainActor.assumeIsolated { key.handle(type, event) }
        }, userInfo: me) {
            self.tap = tap
            source = CFMachPortCreateRunLoopSource(nil, tap, 0)
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
            Log.app.notice("kumoro space key: ready")
        } else {
            Log.app.notice("kumoro space key: no Accessibility permission; Space interrupts but also reaches the app")
            // No Accessibility permission: hear Space without keeping it from the app.
            monitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] e in
                guard e.keyCode == 49, e.type == .keyUp || !e.isARepeat, e.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
                      e.cgEvent?.getIntegerValueField(.eventSourceUserData) != ScreenDriver.eventTag else { return }
                MainActor.assumeIsolated {
                    if e.type == .keyUp { self?.released() } else if self?.takes() == true { self?.pressed() }
                }
            }
        }
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        guard event.getIntegerValueField(.keyboardEventKeycode) == 49,
              event.getIntegerValueField(.eventSourceUserData) != ScreenDriver.eventTag,     // Kumoro's own typing
              event.flags.intersection([.maskCommand, .maskAlternate, .maskControl, .maskShift]).isEmpty
        else { return Unmanaged.passUnretained(event) }
        if type == .keyUp {
            if swallowingUp { swallowingUp = false; released(); return nil }
            return Unmanaged.passUnretained(event)
        }
        guard Self.typingInKumoro() == false, takes() else { return Unmanaged.passUnretained(event) }
        swallowingUp = true
        if event.getIntegerValueField(.keyboardEventAutorepeat) == 0 { pressed() }
        return nil
    }

    /// Typing in Kumoro's own window or its control's text field: Space is a space there.
    private static func typingInKumoro() -> Bool {
        guard let key = NSApp.keyWindow else { return false }
        return key.firstResponder is NSTextView
    }

    func stop() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let monitor { NSEvent.removeMonitor(monitor) }
        tap = nil; source = nil; monitor = nil
    }
}
