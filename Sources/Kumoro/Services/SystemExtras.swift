import AppKit
import CoreAudio
import Foundation
import IOBluetooth

/// Everyday Mac controls beyond volume and brightness, modelled on the open-source command-line tools people use for
/// them (SwitchAudioSource, blueutil, nightlight, m-cli's nosleep/trash/screensaver, do-not-disturb-cli) but built in,
/// so nothing needs installing.
@MainActor
enum SystemExtras {
    static let actions = ["audio_outputs", "audio_output", "mic_mute", "mic_unmute",
                          "bluetooth_on", "bluetooth_off", "bluetooth_status", "bluetooth_devices", "bluetooth_connect", "bluetooth_disconnect",
                          "night_shift_on", "night_shift_off", "focus_on", "focus_off",
                          "keep_awake", "allow_sleep", "empty_trash", "sleep_mac", "restart", "shut_down",
                          "screenshot", "mission_control", "open_settings", "disk_space", "ip_address", "system_info",
                          "reminder_add", "note_add", "set_wallpaper"]

    /// Runs one of the extras; nil when `action` isn't one of them.
    static func run(_ action: String, value v: String) async throws -> String? {
        switch action {
        case "audio_outputs":
            let outs = AudioOutputs.all()
            let current = AudioOutputs.defaultOutput
            return outs.isEmpty ? "No audio outputs found." : "Audio outputs:\n" + outs.map { "- \($0.name)\($0.id == current ? " (current)" : "")" }.joined(separator: "\n")
        case "audio_output":
            guard !v.isEmpty else { throw ToolError.badArgument("Which output? Try audio_outputs to list them.") }
            if let d = AudioOutputs.best(v) {
                guard AudioOutputs.setDefault(d.id) else { throw ToolError.failed("macOS didn't switch to \(d.name).") }
                return "Sound now plays through \(d.name)."
            }
            // Not connected yet (AirPods in their case): try Bluetooth first, then switch.
            if let dev = Bluetooth.best(v) {
                _ = Bluetooth.connect(dev)
                try? await Task.sleep(for: .seconds(3))
                if let d = AudioOutputs.best(v), AudioOutputs.setDefault(d.id) { return "Connected \(dev.name ?? v) and switched sound to it." }
            }
            let list = try await run("audio_outputs", value: "") ?? ""
            throw ToolError.failed("No audio output matching “\(v)”. " + list)
        case "mic_mute": try SystemControls.script("set volume input volume 0"); return "Microphone muted."
        case "mic_unmute": try SystemControls.script("set volume input volume 75"); return "Microphone on."

        case "bluetooth_on", "bluetooth_off":
            guard Bluetooth.setPower(action == "bluetooth_on") else { throw ToolError.failed("macOS didn't let me change Bluetooth. Allow Bluetooth for Kumoro in System Settings › Privacy & Security.") }
            return "Bluetooth \(action == "bluetooth_on" ? "on" : "off")."
        case "bluetooth_status":
            guard let on = Bluetooth.power else { return "I can't read Bluetooth's state." }
            let connected = Bluetooth.paired().filter { $0.isConnected() }.compactMap(\.name)
            return "Bluetooth is \(on ? "on" : "off")." + (connected.isEmpty ? "" : " Connected: \(connected.joined(separator: ", ")).")
        case "bluetooth_devices":
            let list = Bluetooth.paired()
            return list.isEmpty ? "No paired Bluetooth devices." : "Paired devices:\n" + list.map { "- \($0.name ?? "Unknown")\($0.isConnected() ? " (connected)" : "")" }.joined(separator: "\n")
        case "bluetooth_connect", "bluetooth_disconnect":
            guard let dev = Bluetooth.best(v) else { throw ToolError.failed("No paired device matching “\(v)”. Pair it first in Bluetooth settings.") }
            if action == "bluetooth_connect" {
                if Bluetooth.power == false { _ = Bluetooth.setPower(true); try? await Task.sleep(for: .seconds(2)) }
                guard Bluetooth.connect(dev) else { throw ToolError.failed("Couldn't connect \(dev.name ?? v) — is it nearby and awake (case open)?") }
                return "Connected \(dev.name ?? v)."
            }
            _ = dev.closeConnection()
            return "Disconnected \(dev.name ?? v)."

        case "night_shift_on", "night_shift_off":
            guard NightShift.set(action == "night_shift_on") else { throw ToolError.failed("Night Shift isn't available on this Mac or display.") }
            return "Night Shift \(action == "night_shift_on" ? "on" : "off")."
        case "focus_on", "focus_off":
            // macOS has no public switch for Focus; a Shortcut does it cleanly, otherwise Operator clicks it in Control Center.
            let on = action == "focus_on"
            let names = on ? ["Do Not Disturb On", "Turn On Do Not Disturb", "Focus On", "DND On"] : ["Do Not Disturb Off", "Turn Off Do Not Disturb", "Focus Off", "DND Off"]
            let list = (try? await SystemControls.sh("shortcuts list", in: URL(fileURLWithPath: NSHomeDirectory()), timeout: 15)) ?? ""
            if let name = names.first(where: { n in list.split(separator: "\n").contains { $0.lowercased() == n.lowercased() } }) {
                _ = try await SystemControls.sh("shortcuts run \(SystemControls.shellQuote(name))", in: URL(fileURLWithPath: NSHomeDirectory()), timeout: 30)
                return "Do Not Disturb \(on ? "on" : "off")."
            }
            throw NeedsOperator(task: "Turn Do Not Disturb \(on ? "on" : "off"): click the Control Center icon at the right of the menu bar, click Focus, then click Do Not Disturb, and check it's \(on ? "on" : "off").",
                                screen: true, note: "(Tip: make Shortcuts named “Do Not Disturb On” and “Do Not Disturb Off” and I'll do this instantly.)")

        case "keep_awake":
            let minutes = Int(v.filter(\.isNumber)).map { max(1, min($0, 24 * 60)) } ?? 60
            Awake.start(minutes: minutes)
            return "Keeping your Mac awake for \(minutes >= 60 && minutes % 60 == 0 ? "\(minutes / 60) hour\(minutes == 60 ? "" : "s")" : "\(minutes) minutes")."
        case "allow_sleep": Awake.stop(); return "Your Mac can sleep normally again."
        case "empty_trash": try SystemControls.script("tell application \"Finder\" to empty trash"); return "Emptied the Trash."
        case "sleep_mac": _ = try await SystemControls.sh("pmset sleepnow", in: URL(fileURLWithPath: NSHomeDirectory()), timeout: 10); return "Going to sleep."
        case "restart": try SystemControls.script("tell application \"System Events\" to restart"); return "Restarting (apps may ask to save first)."
        case "shut_down": try SystemControls.script("tell application \"System Events\" to shut down"); return "Shutting down (apps may ask to save first)."

        case "screenshot":
            let stamp = Date().formatted(.iso8601).replacingOccurrences(of: ":", with: ".")
            let path = NSHomeDirectory() + "/Desktop/Screenshot \(stamp).png"
            guard let screen = ScreenDriver.screenUnderMouse() else { throw CaptureError.noDisplay }
            let image = try await ScreenContextService.shared.captureDisplay(screen)
            guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
                throw CaptureError.failed("Could not encode screenshot.")
            }
            try png.write(to: URL(fileURLWithPath: path), options: .withoutOverwriting)
            return "Saved a screenshot to your Desktop."
        case "mission_control":
            _ = try await SystemControls.sh("open -a 'Mission Control'", in: URL(fileURLWithPath: NSHomeDirectory()), timeout: 10)
            return "Opened Mission Control."
        case "open_settings":
            let url = settingsPane(v)
            NSWorkspace.shared.open(url)
            return "Opened \(v.isEmpty ? "System Settings" : v.capitalized + " settings")."
        case "disk_space":
            let home = URL(fileURLWithPath: NSHomeDirectory())
            let r = try home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey])
            let free = Double(r.volumeAvailableCapacityForImportantUsage ?? 0), total = Double(r.volumeTotalCapacity ?? 0)
            let f = ByteCountFormatter()
            return "\(f.string(fromByteCount: Int64(free))) free of \(f.string(fromByteCount: Int64(total)))."
        case "ip_address":
            var parts: [String] = []
            for dev in ["en0", "en1"] {
                if let ip = try? await SystemControls.sh("ipconfig getifaddr \(dev)", in: URL(fileURLWithPath: NSHomeDirectory()), timeout: 5), !ip.isEmpty { parts.append(ip) }
            }
            return parts.isEmpty ? "You don't seem to be on a network." : "Your local IP address is \(parts.joined(separator: ", "))."
        case "system_info":
            let p = ProcessInfo.processInfo
            let up = Int(p.systemUptime)
            let mem = ByteCountFormatter.string(fromByteCount: Int64(p.physicalMemory), countStyle: .memory)
            let thermal = ["normal", "fair", "serious", "critical"][min(3, p.thermalState.rawValue)]
            return "macOS \(p.operatingSystemVersionString), \(mem) memory, \(p.processorCount) cores, up \(up / 86_400)d \(up % 86_400 / 3600)h \(up % 3600 / 60)m, thermal state \(thermal)."

        case "reminder_add":
            guard !v.isEmpty else { throw ToolError.badArgument("What should the reminder say?") }
            try SystemControls.script("tell application \"Reminders\" to make new reminder with properties {name:\(SystemControls.appleQuote(v))}")
            return "Added a reminder: \(v)."
        case "note_add":
            guard !v.isEmpty else { throw ToolError.badArgument("What should the note say?") }
            try SystemControls.script("tell application \"Notes\" to make new note with properties {body:\(SystemControls.appleQuote(v))}")
            return "Saved a note in Notes."
        case "set_wallpaper":
            let path = (v as NSString).expandingTildeInPath
            guard FileManager.default.fileExists(atPath: path) else { throw ToolError.badArgument("set_wallpaper needs the path of an image file.") }
            for screen in NSScreen.screens { try NSWorkspace.shared.setDesktopImageURL(URL(fileURLWithPath: path), for: screen, options: [:]) }
            return "Wallpaper changed."
        default:
            return nil
        }
    }

    /// System Settings panes by everyday name.
    static func settingsPane(_ name: String) -> URL {
        let n = name.lowercased()
        let panes: [(String, String)] = [("bluetooth", "com.apple.BluetoothSettings"), ("wi-fi", "com.apple.wifi-settings-extension"),
                                         ("wifi", "com.apple.wifi-settings-extension"), ("network", "com.apple.Network-Settings.extension"),
                                         ("sound", "com.apple.Sound-Settings.extension"), ("display", "com.apple.Displays-Settings.extension"),
                                         ("battery", "com.apple.Battery-Settings.extension"), ("privacy", "com.apple.settings.PrivacySecurity.extension"),
                                         ("security", "com.apple.settings.PrivacySecurity.extension"), ("notification", "com.apple.Notifications-Settings.extension"),
                                         ("focus", "com.apple.Focus-Settings.extension"), ("keyboard", "com.apple.Keyboard-Settings.extension"),
                                         ("trackpad", "com.apple.Trackpad-Settings.extension"), ("mouse", "com.apple.Mouse-Settings.extension"),
                                         ("wallpaper", "com.apple.Wallpaper-Settings.extension"), ("appearance", "com.apple.Appearance-Settings.extension"),
                                         ("accessibility", "com.apple.Accessibility-Settings.extension"), ("update", "com.apple.Software-Update-Settings.extension"),
                                         ("control center", "com.apple.ControlCenter-Settings.extension"), ("lock screen", "com.apple.Lock-Screen-Settings.extension"),
                                         ("users", "com.apple.Users-Groups-Settings.extension"), ("storage", "com.apple.settings.Storage"),
                                         ("general", "com.apple.systempreferences.GeneralSettings")]
        let id = panes.first { n.contains($0.0) }?.1
        return URL(string: "x-apple.systempreferences:" + (id ?? ""))!
    }
}

/// Audio output devices (what SwitchAudioSource does), through Core Audio.
enum AudioOutputs {
    struct Device { var id: AudioDeviceID; var name: String }

    static func all() -> [Device] {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            guard outputChannels(id) > 0, let name = name(id) else { return nil }
            return Device(id: id, name: name)
        }
    }

    static var defaultOutput: AudioDeviceID? {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var id: AudioDeviceID = 0
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        return AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id) == noErr ? id : nil
    }

    /// "airpods" → "Alex's AirPods Pro"; "speakers" → "MacBook Pro Speakers".
    static func best(_ query: String) -> Device? {
        let q = query.lowercased().replacingOccurrences(of: "my ", with: "").replacingOccurrences(of: "the ", with: "").trimmingCharacters(in: .whitespaces)
        let outs = all()
        return outs.first { $0.name.lowercased() == q } ?? outs.first { $0.name.lowercased().contains(q) }
            ?? outs.first { d in q.split(separator: " ").allSatisfy { d.name.lowercased().contains($0) } }
            ?? (q.contains("speaker") || q.contains("built") || q.contains("mac") ? outs.first { $0.name.lowercased().contains("speaker") } : nil)
    }

    /// Makes a device the output for both sound and alerts.
    static func setDefault(_ id: AudioDeviceID) -> Bool {
        var dev = id
        let size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var ok = false
        for selector in [kAudioHardwarePropertyDefaultOutputDevice, kAudioHardwarePropertyDefaultSystemOutputDevice] {
            var addr = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            let err = AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, size, &dev)
            if selector == kAudioHardwarePropertyDefaultOutputDevice { ok = err == noErr }
        }
        return ok
    }

    private static func outputChannels(_ id: AudioDeviceID) -> Int {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration, mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, raw) == noErr else { return 0 }
        return UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self)).reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    private static func name(_ id: AudioDeviceID) -> String? {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &value) == noErr, let v = value else { return nil }
        return v.takeRetainedValue() as String
    }
}

/// Bluetooth power and connections (what blueutil does): power through IOBluetooth's preference functions, loaded at
/// runtime; paired devices through the public IOBluetooth API.
enum Bluetooth {
    private typealias GetPower = @convention(c) () -> Int32
    private typealias SetPower = @convention(c) (Int32) -> Void
    private static let handle = dlopen("/System/Library/Frameworks/IOBluetooth.framework/IOBluetooth", RTLD_LAZY)
    private static let getFn: GetPower? = handle.flatMap { dlsym($0, "IOBluetoothPreferenceGetControllerPowerState") }.map { unsafeBitCast($0, to: GetPower.self) }
    private static let setFn: SetPower? = handle.flatMap { dlsym($0, "IOBluetoothPreferenceSetControllerPowerState") }.map { unsafeBitCast($0, to: SetPower.self) }

    static var power: Bool? { getFn.map { $0() != 0 } }

    static func setPower(_ on: Bool) -> Bool {
        guard let setFn else { return false }
        setFn(on ? 1 : 0)
        return true
    }

    static func paired() -> [IOBluetoothDevice] {
        (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice]) ?? []
    }

    static func best(_ query: String) -> IOBluetoothDevice? {
        let q = query.lowercased().replacingOccurrences(of: "my ", with: "").replacingOccurrences(of: "the ", with: "").trimmingCharacters(in: .whitespaces)
        let list = paired()
        return list.first { ($0.name ?? "").lowercased() == q } ?? list.first { ($0.name ?? "").lowercased().contains(q) }
            ?? list.first { d in q.split(separator: " ").allSatisfy { (d.name ?? "").lowercased().contains($0) } }
    }

    static func connect(_ d: IOBluetoothDevice) -> Bool {
        if d.isConnected() { return true }
        return d.openConnection() == 0   // kIOReturnSuccess
    }
}

/// Night Shift through CoreBrightness's CBBlueLightClient (what the `nightlight` tool does), via the Objective-C runtime.
enum NightShift {
    private static let loaded = dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_LAZY) != nil

    static func set(_ on: Bool) -> Bool {
        guard loaded, let cls = NSClassFromString("CBBlueLightClient") as? NSObject.Type else { return false }
        let client = cls.init()
        let sel = NSSelectorFromString("setEnabled:")
        guard client.responds(to: sel), let imp = client.method(for: sel) else { return false }
        typealias SetEnabled = @convention(c) (AnyObject, Selector, Bool) -> Bool
        return unsafeBitCast(imp, to: SetEnabled.self)(client, sel, on)
    }
}

/// Keeps the Mac awake (what `caffeinate` / m-cli nosleep do) for a while.
@MainActor
enum Awake {
    private static var process: Process?

    static func start(minutes: Int) {
        stop()
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/caffeinate")
        p.arguments = ["-dimsu", "-t", String(minutes * 60)]
        try? p.run()
        process = p
    }

    static func stop() {
        process?.terminate()
        process = nil
    }
}
