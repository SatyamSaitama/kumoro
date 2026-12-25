import AppKit

enum KumoroNative: Equatable {
    case level(brightness: Bool, delta: Int, absolute: Int?)
    case battery, outputs, output(String), media(String), half(app: String, left: Bool)

    static func parse(_ raw: String) -> Self? {
        let t = KumoroGate.normalized(raw)
        switch t {
        case "battery", "battery level", "check battery", "how much battery is left": return .battery
        case "list audio outputs", "show audio outputs": return .outputs
        case "pause music", "pause playback": return .media("pause")
        case "play music", "resume playback": return .media("play")
        case "next track": return .media("next_track")
        case "previous track": return .media("previous_track")
        default: break
        }
        if t.hasPrefix("switch audio output to ") { return .output(String(t.dropFirst("switch audio output to ".count))) }
        for side in ["left", "right"] {
            let suffix = " to the \(side) half"
            if t.hasPrefix("move "), t.hasSuffix(suffix) {
                return .half(app: String(t.dropFirst(5).dropLast(suffix.count)), left: side == "left")
            }
        }
        for name in ["brightness","volume"] {
            if [name, "get \(name)", "what is the \(name)"].contains(t) {
                return .level(brightness: name == "brightness", delta: 0, absolute: nil)
            }
            for direction in ["up","down"] {
                for amount in ["", " a little"] {
                    if ["\(name) \(direction)", "turn the \(name) \(direction)", "turn \(direction) the \(name)",
                        "turn \(name) \(direction)"].contains(where: { $0 + amount == t }) {
                        return .level(brightness: name == "brightness", delta: (direction == "up" ? 1 : -1) * (amount.isEmpty ? 10 : 5), absolute: nil)
                    }
                }
            }
            let prefix = "set \(name) to "
            if t.hasPrefix(prefix), let n = Int(t.dropFirst(prefix.count).replacingOccurrences(of: " percent", with: "")), (0...100).contains(n) {
                return .level(brightness: name == "brightness", delta: 0, absolute: n)
            }
        }
        return nil
    }

    var readOnly: Bool {
        switch self {
        case .battery, .outputs, .level(_, 0, nil): return true
        default: return false
        }
    }

    @MainActor func perform(_ target: KumoroKeyboardTarget) async throws -> String {
        try Task.checkCancellation()
        let unsupported = ToolError.failed("I couldn’t verify that control on this Mac.")
        switch self {
        case .battery: return try await SystemControls.run("battery", value: nil)
        case .outputs: return try await SystemControls.run("audio_outputs", value: nil)
        case .output(let name):
            let matches = AudioOutputs.all().filter { KumoroGate.normalized($0.name) == name }
            guard matches.count == 1, let device = matches.first, let before = AudioOutputs.defaultOutput else {
                throw ToolError.failed("Say list audio outputs and choose one exact connected name.")
            }
            guard before == device.id || AudioOutputs.setDefault(device.id), AudioOutputs.defaultOutput == device.id else { throw unsupported }
            return "Audio output is \(device.name)."
        case .media(let action):
            let before = try? await SystemControls.run("now_playing", value: nil)
            try Task.checkCancellation()
            _ = try await SystemControls.run(action, value: nil)
            let after = try? await SystemControls.run("now_playing", value: nil)
            guard let after, before != after else { throw unsupported }
            return after
        case .level(let brightness, let delta, let absolute):
            func read() throws -> Int {
                if brightness {
                    guard let v = Brightness.get() else { throw unsupported }
                    return Int((v * 100).rounded())
                }
                guard let v = try Int(SystemControls.script("output volume of (get volume settings)")) else { throw unsupported }
                return v
            }
            let before = try read()
            let desired = absolute ?? min(100, max(0, before + delta))
            if desired != before {
                if brightness {
                    guard Brightness.set(Float(desired) / 100) else { throw unsupported }
                } else {
                    try SystemControls.script("set volume output volume \(desired)")
                }
            }
            let after = try read()
            guard abs(after - desired) <= 1 else { throw unsupported }
            return "\(brightness ? "Brightness" : "Volume") is \(after)%."
        case .half(let name, let left):
            guard ["window", "this window", "the window", KumoroGate.normalized(target.app)].contains(name) else {
                throw ToolError.failed("Bring that window to the front first.")
            }
            var ref: CFTypeRef?
            guard AXUIElementCopyAttributeValue(AXUIElementCreateApplication(target.pid), kAXFocusedWindowAttribute as CFString, &ref) == .success,
                  let ref else { throw unsupported }
            let window = ref as! AXUIElement
            let old = ScreenControls.axFrame(window)
            let top = NSScreen.screens.first?.frame.height ?? 0
            guard let screen = NSScreen.screens.first(where: { $0.frame.contains(CGPoint(x: old.midX, y: top - old.midY)) }) else { throw unsupported }
            let visible = screen.visibleFrame
            let desired = CGRect(x: left ? visible.minX : visible.midX, y: top - visible.maxY, width: visible.width/2, height: visible.height)
            var point = desired.origin, size = desired.size
            guard let p = AXValueCreate(.cgPoint, &point), let s = AXValueCreate(.cgSize, &size),
                  AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, s) == .success,
                  AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, p) == .success,
                  KumoroWindowPick.close(desired, ScreenControls.axFrame(window)) else { throw unsupported }
            return "\(target.app) is on the \(left ? "left" : "right") half."
        }
    }
}
