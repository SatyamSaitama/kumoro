import AppKit
import Foundation

/// A shell command the user (or an agent, with the user's OK) saved under a name so the assistant can run it later
/// ("start my dev server", "backup photos").
struct SavedFunction: Codable, Hashable, Identifiable {
    var id = UUID()
    var name: String
    var description: String
    var command: String
}

/// Where "play …" plays. Auto remembers the last service you named ("play X on YouTube Music").
enum MusicService: String, Codable, CaseIterable, Identifiable {
    case auto, appleMusic, spotify, youtubeMusic
    var id: String { rawValue }
    var title: String {
        switch self {
        case .auto: "Automatic"
        case .appleMusic: "Apple Music"
        case .spotify: "Spotify"
        case .youtubeMusic: "YouTube Music"
        }
    }
    static let names: [(String, MusicService)] = [("youtube music", .youtubeMusic), ("yt music", .youtubeMusic), ("youtube", .youtubeMusic),
                                                  ("apple music", .appleMusic), ("itunes", .appleMusic), ("music", .appleMusic), ("spotify", .spotify)]

    /// "YouTube Music" → .youtubeMusic.
    static func named(_ name: String) -> MusicService? {
        let n = name.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " .!?"))
        return names.first { $0.0 == n }?.1
    }

    /// "yellow by coldplay on youtube music" → ("yellow by coldplay", .youtubeMusic).
    static func split(_ query: String) -> (String, MusicService?) {
        let q = query.trimmingCharacters(in: .whitespaces)
        for (name, service) in names {
            for joint in [" on ", " in ", " using ", " with ", " from "] where q.lowercased().hasSuffix(joint + name) {
                return (String(q.dropLast(joint.count + name.count)).trimmingCharacters(in: .whitespaces), service)
            }
        }
        return (q, nil)
    }
}

/// A built-in control got partway (or couldn't start) and Operator should finish the job: open the app another way,
/// or click play on screen. `screen` means it needs to see and click (edit mode).
struct NeedsOperator: LocalizedError {
    var task: String
    var screen: Bool
    var note: String
    var errorDescription: String? { "\(note) Built-in controls can't finish this — do it yourself: \(task)" }
}

/// Built-in Mac controls a general-purpose assistant needs: volume, brightness, music, appearance, Wi-Fi, lock,
/// battery, apps and macOS Shortcuts. Each one is a fixed, known-safe function, so none of them needs a model
/// to write shell code.
@MainActor
enum SystemControls {
    /// Actions that change more than a level or the music (they lock, sleep or cut the network) always ask first.
    static let consequential: Set<String> = ["lock_screen", "sleep_display", "wifi_off", "quit_app", "run_shortcut", "run_saved", "save_function", "delete_saved",
                                             "bluetooth_off", "empty_trash", "sleep_mac", "restart", "shut_down", "set_wallpaper"]

    static let actions = ["volume_set", "volume_up", "volume_down", "mute", "unmute", "get_volume",
                          "brightness_set", "brightness_up", "brightness_down", "get_brightness",
                          "play_pause", "play", "pause", "next_track", "previous_track", "play_song", "now_playing", "set_music_service",
                          "dark_mode_on", "dark_mode_off", "toggle_dark_mode", "wifi_on", "wifi_off", "battery",
                          "lock_screen", "sleep_display", "open_app", "quit_app",
                          "list_shortcuts", "run_shortcut", "list_saved", "run_saved", "save_function", "delete_saved"] + SystemExtras.actions

    /// Runs one action. `value` is a level 0–100, a song, an app or shortcut name, or a saved function's name.
    /// Actions that only look (nothing to log or undo).
    static let readOnly: Set<String> = ["get_volume", "get_brightness", "now_playing", "battery", "list_shortcuts", "list_saved", "audio_outputs",
                                         "bluetooth_status", "bluetooth_devices", "disk_space", "ip_address", "system_info"]

    /// Runs an action and records it in the activity log, with how to undo it when that's possible.
    static func run(_ action: String, value: String?, command: String? = nil, description: String? = nil) async throws -> String {
        let undo = priorUndo(action)
        let out = try await perform(action, value: value, command: command, description: description)
        if !readOnly.contains(action) { AppState.shared.logActivity(out, undo: undo) }
        return out
    }

    /// The state before a change, so "undo that" can put it back.
    static func priorUndo(_ action: String) -> UndoStep? {
        if action.hasPrefix("volume") || action == "mute" || action == "unmute", let v = try? script("output volume of (get volume settings)") {
            return UndoStep(kind: .volume, value: v)
        }
        if action.hasPrefix("brightness"), let b = Brightness.get() { return UndoStep(kind: .brightness, value: String(b)) }
        if action.contains("dark_mode"), let d = try? script("tell application \"System Events\" to tell appearance preferences to get dark mode") {
            return UndoStep(kind: .darkMode, value: d)
        }
        return nil
    }

    private static func perform(_ action: String, value: String?, command: String? = nil, description: String? = nil) async throws -> String {
        let v = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        func level() throws -> Int {
            guard let n = Int(v.replacingOccurrences(of: "%", with: "")) else { throw ToolError.badArgument("\(action) needs a value from 0 to 100.") }
            return max(0, min(100, n))
        }
        switch action {
        case "volume_set":
            let n = try level()
            try script("set volume output volume \(n)\(n > 0 ? " without output muted" : "")")
            return "Volume set to \(n)%."
        case "volume_up", "volume_down":
            let step = Int(v) ?? 10
            let now = try Int(script("output volume of (get volume settings)")) ?? 50
            let n = max(0, min(100, now + (action == "volume_up" ? step : -step)))
            try script("set volume output volume \(n) without output muted")
            return "Volume \(action == "volume_up" ? "up" : "down") to \(n)%."
        case "mute": try script("set volume with output muted"); return "Muted."
        case "unmute": try script("set volume without output muted"); return "Unmuted."
        case "get_volume":
            let n = try script("output volume of (get volume settings)")
            let muted = (try? script("output muted of (get volume settings)")) == "true"
            return "Volume is \(n)%\(muted ? " (muted)" : "")."

        case "brightness_set":
            let n = try level()
            if Brightness.set(Float(n) / 100) { return "Brightness set to \(n)%." }
            // No direct control: step with the brightness keys, 16 steps from the bottom.
            try requireKeys()
            for _ in 0..<16 { mediaKey(3) }
            for _ in 0..<Int((Double(n) / 100 * 16).rounded()) { mediaKey(2) }
            return "I pressed the brightness keys to get to about \(n)%. " + Brightness.externalHint
        case "brightness_up", "brightness_down":
            let up = action == "brightness_up"
            let step = Float(Int(v) ?? 15) / 100
            if let now = Brightness.get(), Brightness.set(max(0, min(1, now + (up ? step : -step)))) {
                return "Brightness \(up ? "up" : "down") to \(Int(((Brightness.get() ?? now) * 100).rounded()))%."
            }
            try requireKeys()
            for _ in 0..<max(1, Int((step * 16).rounded())) { mediaKey(up ? 2 : 3) }
            return "I pressed brightness \(up ? "up" : "down"). " + Brightness.externalHint
        case "get_brightness":
            guard let b = Brightness.get() else { return "I can't read this display's brightness. " + Brightness.externalHint }
            return "Brightness is \(Int((b * 100).rounded()))%."

        case "play_pause": try requireKeys(); mediaKey(16); return "Toggled play/pause."
        case "play":
            if !v.isEmpty { return try await playSong(v) }
            if try musicApp().map({ try script("tell application \"\($0)\" to play") }) == nil { mediaKey(16) }
            return "Playing."
        case "pause":
            if try musicApp().map({ try script("tell application \"\($0)\" to pause") }) == nil { mediaKey(16) }
            return "Paused."
        case "next_track":
            if let app = try musicApp() { try script("tell application \"\(app)\" to next track") } else { try requireKeys(); mediaKey(17) }
            return "Skipped to the next track."
        case "previous_track":
            if let app = try musicApp() { try script("tell application \"\(app)\" to previous track") } else { try requireKeys(); mediaKey(18) }
            return "Back to the previous track."
        case "play_song":
            guard !v.isEmpty else { throw ToolError.badArgument("play_song needs a song, artist or album.") }
            return try await playSong(v)
        case "now_playing":
            guard let app = try musicApp() else { return "Nothing is playing in Music or Spotify." }
            let s = try script("tell application \"\(app)\" to if player state is playing then return (name of current track) & \" — \" & (artist of current track)")
            return s.isEmpty ? "\(app) is paused." : "Now playing in \(app): \(s)."

        case "dark_mode_on", "dark_mode_off", "toggle_dark_mode":
            let to = action == "toggle_dark_mode" ? "not dark mode" : action == "dark_mode_on" ? "true" : "false"
            try script("tell application \"System Events\" to tell appearance preferences to set dark mode to \(to)")
            return action == "toggle_dark_mode" ? "Toggled dark mode." : "Dark mode \(action == "dark_mode_on" ? "on" : "off")."
        case "wifi_on", "wifi_off":
            let dev = try await wifiDevice()
            _ = try await sh("networksetup -setairportpower \(dev) \(action == "wifi_on" ? "on" : "off")", in: home, timeout: 15)
            return "Wi-Fi \(action == "wifi_on" ? "on" : "off")."
        case "battery":
            let out = try await sh("pmset -g batt", in: home, timeout: 10)
            return out.replacingOccurrences(of: "\t", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        case "lock_screen":
            try script("tell application \"System Events\" to keystroke \"q\" using {control down, command down}")
            return "Locked the screen."
        case "sleep_display":
            _ = try await sh("pmset displaysleepnow", in: home, timeout: 10)
            return "Display is asleep."

        case "open_app":
            guard !v.isEmpty else { throw ToolError.badArgument("open_app needs an app name.") }
            return try await openApp(v)
        case "quit_app":
            guard let app = NSWorkspace.shared.runningApplications.first(where: {
                $0.activationPolicy == .regular && ($0.localizedName ?? "").lowercased() == v.lowercased() }) else {
                return "\(v) isn't running."
            }
            app.terminate()
            return "Asked \(app.localizedName ?? v) to quit."

        case "set_music_service":
            guard let s = MusicService(rawValue: v) ?? MusicService.allCases.first(where: { $0.title.lowercased() == v.lowercased() }) else {
                throw ToolError.badArgument("Music service must be apple music, spotify or youtube music.")
            }
            AppState.shared.settings.musicService = s
            return s == .auto ? "I'll pick the music app automatically." : "Got it — I'll play music on \(s.title)."

        case "list_shortcuts":
            let out = try await sh("shortcuts list", in: home, timeout: 20)
            return out.isEmpty ? "No Shortcuts found." : "Shortcuts:\n" + out
        case "run_shortcut":
            guard !v.isEmpty else { throw ToolError.badArgument("run_shortcut needs the shortcut's name.") }
            let out = try await sh("shortcuts run \(shellQuote(v))", in: home, timeout: 120)
            return "Ran the “\(v)” shortcut." + (out.isEmpty ? "" : "\n" + String(out.prefix(4_000)))

        case "list_saved":
            let saved = AppState.shared.settings.savedFunctions
            return saved.isEmpty ? "No saved functions yet." : saved.map { "- \($0.name): \($0.description) (`\($0.command)`)" }.joined(separator: "\n")
        case "run_saved":
            guard let f = AppState.shared.settings.savedFunctions.first(where: { $0.name.lowercased() == v.lowercased() }) else {
                throw ToolError.badArgument("No saved function called “\(v)”. Use list_saved.")
            }
            let out = try await sh(f.command, in: home, timeout: 300)
            return "Ran “\(f.name)”.\n" + String(out.suffix(6_000))
        case "save_function":
            guard !v.isEmpty, let command, !command.trimmingCharacters(in: .whitespaces).isEmpty else {
                throw ToolError.badArgument("save_function needs value (the name) and command.")
            }
            AppState.shared.settings.savedFunctions.removeAll { $0.name.lowercased() == v.lowercased() }
            AppState.shared.settings.savedFunctions.append(SavedFunction(name: v, description: description ?? "", command: command))
            AppState.shared.scheduleSave()
            return "Saved “\(v)”. Run it any time with run_saved."
        case "delete_saved":
            let before = AppState.shared.settings.savedFunctions.count
            AppState.shared.settings.savedFunctions.removeAll { $0.name.lowercased() == v.lowercased() }
            AppState.shared.scheduleSave()
            return before == AppState.shared.settings.savedFunctions.count ? "No saved function called “\(v)”." : "Deleted “\(v)”."
        default:
            if let out = try await SystemExtras.run(action, value: v) { return out }
            throw ToolError.badArgument("Unknown action “\(action)”.")
        }
    }

    // MARK: quick commands (no model)

    /// Plain requests like "turn up the volume", "brightness 40", "play Clair de Lune", "next song", "mute".
    /// Returns the action and value, or nil when it needs the assistant.
    static func quickCommand(_ text: String) -> (action: String, value: String?)? {
        var t = text.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " ,.!?"))
        for p in ["please ", "can you ", "could you ", "hey ", "go ahead and "] { t = t.replacingOccurrences(of: p, with: "") }
        t = t.trimmingCharacters(in: .whitespaces)
        if let extra = extrasCommand(t) { return extra }   // first: "switch sound to AirPods" isn't a volume change
        let number = spokenNumber(t)
        let extreme = level(extremeIn: t)
        let step = number.flatMap { Int($0) }.flatMap { $0 >= 5 ? String($0) : nil }   // "up one notch" is not a 1% step
        let isVolume = t.contains("volume") || t.contains("sound") || t.hasPrefix("louder") || t.hasPrefix("quieter")
        let isBrightness = t.contains("brightness")
            || (["brighter", "dimmer", "dim "].contains { t.contains($0) } && (t.contains("screen") || t.contains("display")))
        let up = ["up", "increase", "raise", "louder", "higher", "brighter", "more"].contains { t.contains($0) }
        let down = ["down", "decrease", "lower", "reduce", "quieter", "softer", "dimmer", "dim ", "less"].contains { t.contains($0) }
        if isVolume {
            if t.contains("unmute") { return ("unmute", nil) }
            if t.contains("mute") { return ("mute", nil) }
            if let extreme { return ("volume_set", extreme) }
            if let number, t.contains(" to ") || t.contains("percent") || t.contains("%") || !(up || down) { return ("volume_set", number) }
            if up { return ("volume_up", step) }
            if down { return ("volume_down", step) }
            if t.contains("what") || t.contains("how loud") { return ("get_volume", nil) }
            return nil
        }
        if isBrightness {
            if let extreme { return ("brightness_set", extreme) }
            if let number, t.contains(" to ") || t.contains("percent") || t.contains("%") || !(up || down) { return ("brightness_set", number) }
            if up || t.hasPrefix("turn on") || t.contains("brighter") { return ("brightness_up", step) }
            if down || t.hasPrefix("turn off") { return ("brightness_down", step) }
            if t.contains("what") || t.contains("how bright") { return ("get_brightness", nil) }
            return nil
        }
        if ["mute", "mute the mac", "mute my mac", "mute sound"].contains(t) { return ("mute", nil) }
        if ["unmute", "unmute the mac", "unmute my mac"].contains(t) { return ("unmute", nil) }
        if ["pause", "pause music", "pause the music", "stop the music", "stop music", "pause the song", "pause song"].contains(t) { return ("pause", nil) }
        if ["play", "resume", "resume music", "play music", "resume the music", "play the music"].contains(t) { return ("play", nil) }
        if ["next", "next song", "next track", "skip", "skip song", "skip this song", "skip track"].contains(t) { return ("next_track", nil) }
        if ["previous", "previous song", "previous track", "last song", "go back a song"].contains(t) { return ("previous_track", nil) }
        if ["what's playing", "what is playing", "what song is this", "what's this song", "now playing"].contains(t) { return ("now_playing", nil) }
        if t.contains("dark mode") {
            if t.contains("off") || t.contains("disable") || t.contains("light mode") { return ("dark_mode_off", nil) }
            if t.contains("toggle") || t.contains("switch") { return ("toggle_dark_mode", nil) }
            return ("dark_mode_on", nil)
        }
        if t.contains("light mode") && (t.hasPrefix("turn on") || t.hasPrefix("switch") || t.hasPrefix("enable")) { return ("dark_mode_off", nil) }
        if t.contains("wifi") || t.contains("wi-fi") {
            if t.hasPrefix("turn off") || t.hasSuffix(" off") || t.hasPrefix("disable") { return ("wifi_off", nil) }
            if t.hasPrefix("turn on") || t.hasSuffix(" on") || t.hasPrefix("enable") { return ("wifi_on", nil) }
        }
        if ["battery", "battery level", "how much battery", "what's my battery", "battery status"].contains(where: { t.hasPrefix($0) }) { return ("battery", nil) }
        if ["lock my mac", "lock the screen", "lock screen", "lock my screen", "lock the mac", "lock my computer"].contains(t) { return ("lock_screen", nil) }
        if ["sleep the display", "turn off the display", "turn off the screen", "turn off my screen", "sleep display"].contains(t) { return ("sleep_display", nil) }
        for p in ["play the song ", "play song ", "play "] where t.hasPrefix(p) {
            var song = String(t.dropFirst(p.count))
            song = song.replacingOccurrences(of: " for me", with: "")
            song = song.trimmingCharacters(in: .whitespaces)
            // "play a game", "play the video": not music.
            if song.isEmpty || ["video", "game", "movie", "podcast", "episode"].contains(where: { song.contains($0) }) { return nil }
            return ("play_song", song)
        }
        for p in ["run the ", "run "] where t.hasPrefix(p) {
            let name = String(t.dropFirst(p.count))
            if AppState.shared.settings.savedFunctions.contains(where: { $0.name.lowercased() == name }) { return ("run_saved", name) }
        }
        // "Open Safari", "launch youtube music", "fire up spotify" — one app, nothing else to do.
        for p in ["open up ", "open ", "launch ", "fire up ", "start up ", "bring up "] where t.hasPrefix(p) {
            var name = String(t.dropFirst(p.count)).trimmingCharacters(in: .whitespaces)
            if name.hasPrefix("the ") { name = String(name.dropFirst(4)) }
            let first = name.split(separator: " ").first.map(String.init) ?? ""
            let compound = ["my", "this", "that", "a", "an", "all", "some"].contains(first)
                || [" and ", " then ", " so ", " to ", " in ", " with ", " file", " folder", " document", " tab", " window"].contains { (" " + name + " ").contains($0) }
            if !name.isEmpty, name.split(separator: " ").count <= 4, !compound { return ("open_app", name) }
        }
        // "I listen to YouTube Music", "use Spotify for music": remember where to play.
        for p in ["i listen to ", "i listen on ", "i use ", "use "] where t.hasPrefix(p) {
            let rest = String(t.dropFirst(p.count)).replacingOccurrences(of: " for music", with: "")
            if let service = MusicService.named(rest) { return ("set_music_service", service.rawValue) }
        }
        if t.hasPrefix("run shortcut ") || t.hasPrefix("run the shortcut ") {
            return ("run_shortcut", String(t.dropFirst(t.hasPrefix("run shortcut ") ? 13 : 17)))
        }
        return nil
    }

    /// Everyday extras: audio output, Bluetooth, Night Shift, Focus, keep awake, screenshots, settings, reminders, notes…
    static func extrasCommand(_ t: String) -> (action: String, value: String?)? {
        func after(_ prefixes: [String]) -> String? {
            for p in prefixes where t.hasPrefix(p) {
                let rest = String(t.dropFirst(p.count)).trimmingCharacters(in: .whitespaces)
                return rest.isEmpty ? nil : rest
            }
            return nil
        }
        // Audio output: "switch sound to airpods", "play audio through the speakers", "use my headphones for sound".
        for p in ["switch sound to ", "switch audio to ", "switch output to ", "switch the sound to ", "switch the audio to ", "change output to ",
                  "set output to ", "play sound through ", "play audio through ", "sound through ", "audio to ", "output to "] where t.hasPrefix(p) {
            return ("audio_output", String(t.dropFirst(p.count)))
        }
        if t.hasSuffix(" for sound") || t.hasSuffix(" for audio"), let dev = after(["use "]) {
            return ("audio_output", dev.replacingOccurrences(of: " for sound", with: "").replacingOccurrences(of: " for audio", with: ""))
        }
        if ["list audio outputs", "what audio outputs", "which speakers", "audio outputs", "sound outputs"].contains(where: { t.hasPrefix($0) }) { return ("audio_outputs", nil) }
        if ["mute the mic", "mute my mic", "mute microphone", "mute the microphone", "mute my microphone", "mic off"].contains(t) { return ("mic_mute", nil) }
        if ["unmute the mic", "unmute my mic", "unmute microphone", "unmute the microphone", "unmute my microphone", "mic on"].contains(t) { return ("mic_unmute", nil) }
        // Bluetooth.
        if t.contains("bluetooth") {
            if t.hasPrefix("turn off") || t.hasSuffix(" off") || t.hasPrefix("disable") { return ("bluetooth_off", nil) }
            if t.hasPrefix("turn on") || t.hasSuffix(" on") || t.hasPrefix("enable") { return ("bluetooth_on", nil) }
            if t.contains("devices") || t.contains("paired") { return ("bluetooth_devices", nil) }
            if t.hasPrefix("is ") || t.contains("status") { return ("bluetooth_status", nil) }
        }
        if let dev = after(["connect my ", "connect to my ", "connect to ", "connect the ", "connect "]),
           !dev.contains("wifi"), !dev.contains("wi-fi"), !dev.contains("vpn"), dev.split(separator: " ").count <= 4 { return ("bluetooth_connect", dev) }
        if let dev = after(["disconnect my ", "disconnect from ", "disconnect the ", "disconnect "]), dev.split(separator: " ").count <= 4 { return ("bluetooth_disconnect", dev) }
        // Night Shift and Focus.
        if t.contains("night shift") || t.contains("night light") || t.contains("blue light") {
            return (t.contains(" off") || t.hasPrefix("disable") || t.hasPrefix("stop") ? "night_shift_off" : "night_shift_on", nil)
        }
        if t.contains("do not disturb") || t.contains("dnd") || t.hasPrefix("turn on focus") || t.hasPrefix("turn off focus") {
            return (t.contains(" off") || t.hasPrefix("disable") || t.hasPrefix("stop") ? "focus_off" : "focus_on", nil)
        }
        // Staying awake.
        if t.hasPrefix("keep my mac awake") || t.hasPrefix("keep the mac awake") || t.hasPrefix("keep awake") || t.hasPrefix("don't let my mac sleep")
            || t.hasPrefix("keep my screen on") || t.hasPrefix("keep the screen on") {
            var minutes: Int?
            if let n = spokenNumber(t).flatMap({ Int($0) }) { minutes = t.contains("hour") ? n * 60 : n }
            else if t.contains("hour") { minutes = 60 }
            return ("keep_awake", minutes.map(String.init))
        }
        if ["let my mac sleep", "allow sleep", "stop keeping awake", "stop keeping my mac awake", "let the mac sleep"].contains(where: { t.hasPrefix($0) }) { return ("allow_sleep", nil) }
        // Screen and settings.
        if ["take a screenshot", "take screenshot", "screenshot my screen", "capture my screen", "screenshot"].contains(t) { return ("screenshot", nil) }
        if ["mission control", "show mission control", "open mission control", "show all windows"].contains(t) { return ("mission_control", nil) }
        if let pane = after(["open ", "show ", "go to "]), pane.hasSuffix(" settings") || pane.hasSuffix(" preferences") {
            return ("open_settings", pane.replacingOccurrences(of: " settings", with: "").replacingOccurrences(of: " preferences", with: ""))
        }
        if ["open system settings", "open settings", "open system preferences"].contains(t) { return ("open_settings", "") }
        // Facts about the Mac.
        if ["how much space", "how much storage", "disk space", "storage left", "free space", "how much disk"].contains(where: { t.contains($0) }) { return ("disk_space", nil) }
        if ["my ip", "ip address"].contains(where: { t.contains($0) }) && !t.contains("public") { return ("ip_address", nil) }
        if ["system info", "how long has my mac been on", "uptime", "about this mac"].contains(where: { t.contains($0) }) { return ("system_info", nil) }
        // Reminders and notes (timed reminders are timers, handled before this).
        if let what = after(["remind me to ", "add a reminder to ", "add reminder to ", "add a reminder ", "create a reminder to "]) { return ("reminder_add", what) }
        if t.hasPrefix("add ") && t.hasSuffix(" to my reminders") {
            return ("reminder_add", String(t.dropFirst(4).dropLast(" to my reminders".count)))
        }
        if let what = after(["take a note ", "make a note ", "note that ", "write a note ", "save a note ", "create a note "]) {
            return ("note_add", what.hasPrefix("that ") ? String(what.dropFirst(5)) : what)
        }
        return nil
    }

    /// A level in a request: digits ("40", "40%") or words ("forty", "twenty five", "a hundred", "half").
    static func spokenNumber(_ t: String) -> String? {
        if let r = t.range(of: #"\d{1,3}"#, options: .regularExpression) { return String(t[r]) }
        let ones = ["zero": 0, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9,
                    "ten": 10, "eleven": 11, "twelve": 12, "thirteen": 13, "fourteen": 14, "fifteen": 15, "sixteen": 16,
                    "seventeen": 17, "eighteen": 18, "nineteen": 19]
        let tens = ["twenty": 20, "thirty": 30, "forty": 40, "fourty": 40, "fifty": 50, "sixty": 60, "seventy": 70, "eighty": 80, "ninety": 90]
        let words = t.split { !$0.isLetter }.map(String.init)
        if words.contains("hundred") { return "100" }
        if words.contains("half") { return "50" }
        for (i, w) in words.enumerated() {
            if let n = tens[w] {
                if i + 1 < words.count, let o = ones[words[i + 1]], o < 10 { return String(n + o) }
                return String(n)
            }
            if let n = ones[w] { return String(n) }
        }
        return nil
    }

    /// "All the way up", "max", "lowest": the ends of the scale.
    static func level(extremeIn t: String) -> String? {
        if ["max", "maximum", "full", "highest", "all the way up", "hundred percent"].contains(where: { t.contains($0) }) { return "100" }
        if ["minimum", "lowest", "all the way down", "min ", "zero"].contains(where: { t.contains($0) }) || t.hasSuffix(" min") { return "0" }
        return nil
    }

    static let messagingApps: [(String, String)] = [("whatsapp", "WhatsApp"), ("imessage", "Messages"), ("telegram", "Telegram"),
                                                    ("signal", "Signal"), ("slack", "Slack"), ("discord", "Discord"), ("messenger", "Messenger"),
                                                    ("microsoft teams", "Microsoft Teams"), ("teams", "Microsoft Teams"), ("wechat", "WeChat")]

    /// "Send a WhatsApp to Rahul saying I'm late", "text mom I'm on my way", "message Alex on Slack": the chat app to use,
    /// or nil when it isn't a messaging request.
    static func messagingApp(_ text: String) -> String? {
        let t = text.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " ,.!?"))
            .replacingOccurrences(of: "please ", with: "").replacingOccurrences(of: "can you ", with: "")
            .replacingOccurrences(of: "could you ", with: "")
        guard !t.hasPrefix("tell me") else { return nil }
        let verbs = ["send ", "message ", "text ", "tell ", "whatsapp ", "dm ", "reply to ", "write to ", "ping ", "msg "]
        guard verbs.contains(where: { t.hasPrefix($0) }) else { return nil }
        if let app = messagingApps.first(where: { t.contains($0.0) })?.1 { return app }
        if t.hasPrefix("text ") && !t.hasPrefix("text to speech") { return "Messages" }
        return nil
    }

    /// Step-by-step brief for Operator: open the chat app, find the person, check it's the right chat, send.
    static func messagingTask(app: String) -> String {
        let open = app == "WhatsApp"
            ? "Open WhatsApp with mac open_app \"WhatsApp\" (if it isn't installed, open_url https://web.whatsapp.com)."
            : "Open \(app) with mac open_app \"\(app)\"."
        return open + " Then take a screenshot. Find the chat: click the search field (or press cmd+f), type the person's name, "
            + "and click the matching chat. Check the chat header shows that exact name — if nobody matches or several do, ask_user "
            + "which one. Click the message box at the bottom, type the message exactly as the user wants it, and press Return to "
            + "send. Take a screenshot to confirm it was sent, then say who you messaged and what."
    }

    /// Anything about the Mac's own settings, media or apps that the instant parser didn't catch: it goes to Operator
    /// (which has the mac tool, the terminal and the screen) instead of the chat model, which can't act.
    static func isMacIntent(_ text: String) -> Bool {
        let t = " " + text.lowercased() + " "
        let words = ["brightness", "volume", " sound ", " mute", "wifi", "wi-fi", "bluetooth", "dark mode", "light mode", "night shift",
                     "do not disturb", "focus mode", "battery", " music", " song", "spotify", "playlist", "album",
                     "screen saver", "wallpaper", "lock my", "lock the", "screen off", "display", "keyboard light", "backlight",
                     "hotspot", "airdrop", "airpods", "restart my", "shut down", "shutdown", "log out", "empty the trash", "empty trash",
                     "brighter", "dimmer", "louder", "quieter"]
        return words.contains { t.contains($0) }
    }

    // MARK: helpers

    /// Runs a command and returns its output; a non-zero exit becomes an error with that output.
    static func sh(_ command: String, in folder: URL, timeout: TimeInterval) async throws -> String {
        let raw = try await ToolBroker.runShell(command, in: folder, timeout: timeout)
        let lines = raw.components(separatedBy: "\n")
        let body = lines.dropFirst().joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard lines.first == "[exit 0]" else { throw ToolError.failed(body.isEmpty ? "The command failed \(lines.first ?? "")." : String(body.prefix(2_000))) }
        return body
    }

    private static var home: URL { URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true) }

    static func shellQuote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
    static func appleQuote(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\"" }

    @discardableResult
    static func script(_ source: String) throws -> String {
        var err: NSDictionary?
        let result = NSAppleScript(source: source)?.executeAndReturnError(&err)
        if let err {
            let msg = err[NSAppleScript.errorMessage] as? String ?? "AppleScript failed."
            throw ToolError.failed(msg.contains("Not authorized") ? "macOS blocked this. Allow Kumoro in System Settings › Privacy & Security › Automation." : msg)
        }
        return result?.stringValue ?? ""
    }

    /// The running music app to talk to (Spotify first when it's running), or nil.
    static func musicApp() throws -> String? {
        let running = NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)
        if running.contains("com.spotify.client") { return "Spotify" }
        if running.contains("com.apple.Music") { return "Music" }
        return nil
    }

    static func playSong(_ request: String) async throws -> String {
        let (query, named) = MusicService.split(request)
        guard !query.isEmpty else { throw ToolError.badArgument("Which song should I play?") }
        // "Play my Focus playlist": one of your own playlists in Music, whichever service you usually play songs on.
        if named == nil || named == .appleMusic, let list = playlistName(in: query), let hit = playMusicPlaylist(list) {
            return "Playing your \(hit) playlist."
        }
        if let named { AppState.shared.settings.lastMusicService = named }   // remember what you listen on
        let service = named ?? preferredMusic()
        switch service {
        case .youtubeMusic: return try await playOnYouTubeMusic(query)
        case .spotify: return try await playOnSpotify(query)
        case .appleMusic, .auto:
            if let hit = playFromMusicLibrary(query) { return "Playing \(hit) in Music." }
            if service == .appleMusic {
                throw NeedsOperator(task: "Play “\(query)” in the Music app (search Apple Music and start the top song).", screen: true,
                                    note: "“\(query)” isn't in your Music library.")
            }
            if NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.spotify.client") != nil { return try await playOnSpotify(query) }
            return try await playOnYouTubeMusic(query)
        }
    }

    /// Your setting, else the service you last named, else whatever's running.
    static func preferredMusic() -> MusicService {
        let s = AppState.shared.settings
        if s.musicService != .auto { return s.musicService }
        if let last = s.lastMusicService { return last }
        let running = NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)
        if running.contains("com.spotify.client") { return .spotify }
        return .auto
    }

    /// Finds the song on YouTube and opens it in YouTube Music, which starts playing; falls back to the search page
    /// plus Operator clicking play.
    static func playOnYouTubeMusic(_ query: String) async throws -> String {
        if let id = await youtubeVideoID(query), let url = URL(string: "https://music.youtube.com/watch?v=\(id)") {
            NSWorkspace.shared.open(url)
            return "Playing “\(query)” on YouTube Music in your browser."
        }
        let q = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? query
        if let url = URL(string: "https://music.youtube.com/search?q=\(q)") { NSWorkspace.shared.open(url) }
        throw NeedsOperator(task: "YouTube Music is open on the search results for “\(query)” in the browser. Click the top song result to play it and check it's playing.",
                            screen: true, note: "Opened a YouTube Music search for “\(query)”.")
    }

    static func playOnSpotify(_ query: String) async throws -> String {
        guard NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.spotify.client") != nil else { return try await playOnYouTubeMusic(query) }
        let q = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? query
        if let url = URL(string: "spotify:search:\(q)") { NSWorkspace.shared.open(url) }
        throw NeedsOperator(task: "Spotify is open on the search results for “\(query)”. Click play on the top song result and check it's playing.",
                            screen: true, note: "Opened a Spotify search for “\(query)”.")
    }

    /// The first YouTube video for a search, from the public results page (no account or API key).
    static func youtubeVideoID(_ query: String) async -> String? {
        var c = URLComponents(string: "https://www.youtube.com/results")!
        c.queryItems = [URLQueryItem(name: "search_query", value: query)]
        guard let url = c.url else { return nil }
        var req = URLRequest(url: url, timeoutInterval: 8)
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15", forHTTPHeaderField: "User-Agent")
        req.setValue("en-US,en", forHTTPHeaderField: "Accept-Language")
        guard let (data, _) = try? await URLSession.shared.data(for: req) else { return nil }
        let html = String(decoding: data, as: UTF8.self)
        guard let r = html.range(of: #""videoId":"[A-Za-z0-9_-]{11}""#, options: .regularExpression) else { return nil }
        return String(html[r].dropFirst(11).dropLast(1))
    }

    /// Plays the best match from your Music library; nil when there's none.
    /// "my kumoro demo playlist" → "kumoro demo"; nil when it isn't about a playlist.
    nonisolated static func playlistName(in query: String) -> String? {
        let q = query.lowercased()
        guard q.contains("playlist") else { return nil }
        let name = q.replacingOccurrences(of: #"\b(my|the|playlist|called|named)\b"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: " ,.!?\"'"))
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        return name.isEmpty ? nil : name
    }

    /// Plays the Music playlist that best matches what was heard (speech often bends a word: "kumoro demon" for
    /// "Kumoro Demo"). Returns its name, or nil.
    static func playMusicPlaylist(_ name: String) -> String? {
        guard let listing = try? script("tell application \"Music\" to get name of every user playlist"), !listing.isEmpty else { return nil }
        let names = listing.components(separatedBy: ", ")
        guard let best = bestPlaylist(name, in: names) else { return nil }
        let found = try? script("""
            tell application "Music"
                set p to first user playlist whose name is \(appleQuote(best))
                play p
                return name of p
            end tell
            """)
        guard let found, !found.isEmpty else { return nil }
        return found
    }

    /// The playlist whose words best match the heard words (prefix-tolerant); nil if nothing is close enough.
    nonisolated static func bestPlaylist(_ heard: String, in names: [String]) -> String? {
        func words(_ s: String) -> [String] { s.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init) }
        let q = words(heard)
        guard !q.isEmpty else { return nil }
        func close(_ a: String, _ b: String) -> Bool { a == b || (min(a.count, b.count) >= 3 && (a.hasPrefix(b) || b.hasPrefix(a))) }
        var best: (String, Double)?
        for n in names {
            let w = words(n)
            guard !w.isEmpty else { continue }
            let hits = q.filter { qw in w.contains { close($0, qw) } }.count
            let score = Double(hits) / Double(max(q.count, w.count))
            if score >= 0.6, score > (best?.1 ?? 0) { best = (n, score) }
        }
        return best?.0
    }

    static func playFromMusicLibrary(_ query: String) -> String? {
        let found = try? script("""
            tell application "Music"
                set hits to (search playlist "Library" for \(appleQuote(query)))
                if hits is {} then return ""
                play item 1 of hits
                return (name of item 1 of hits) & " — " & (artist of item 1 of hits)
            end tell
            """)
        guard let found, !found.isEmpty else { return nil }
        return found
    }

    /// Web apps people ask to "open" like apps.
    static let webApps: [String: String] = [
        "youtube music": "https://music.youtube.com", "yt music": "https://music.youtube.com", "youtube": "https://www.youtube.com",
        "gmail": "https://mail.google.com", "google docs": "https://docs.google.com", "google drive": "https://drive.google.com",
        "google calendar": "https://calendar.google.com", "google": "https://www.google.com", "chatgpt": "https://chatgpt.com",
        "claude": "https://claude.ai", "github": "https://github.com", "netflix": "https://www.netflix.com", "twitter": "https://x.com",
        "x": "https://x.com", "instagram": "https://www.instagram.com", "facebook": "https://www.facebook.com", "linkedin": "https://www.linkedin.com",
        "reddit": "https://www.reddit.com", "whatsapp web": "https://web.whatsapp.com", "notion": "https://www.notion.so",
        "figma": "https://www.figma.com", "excalidraw": "https://excalidraw.com", "amazon": "https://www.amazon.com",
    ]

    /// Opens an app by name, forgiving about the exact name: running apps, installed apps (Spotlight), then web apps
    /// and sites. When nothing matches, Operator takes over.
    static func openApp(_ raw: String) async throws -> String {
        var name = raw.trimmingCharacters(in: CharacterSet(charactersIn: " .!?"))
        for suffix in [" app", " application"] where name.lowercased().hasSuffix(suffix) { name = String(name.dropLast(suffix.count)) }
        let lower = name.lowercased()
        // Installed apps win over web apps with the same name (the Spotify app over spotify.com), except YouTube Music.
        if lower != "youtube music", lower != "yt music", let url = installedApp(named: name) {
            let cfg = NSWorkspace.OpenConfiguration()
            cfg.activates = true
            _ = try await NSWorkspace.shared.openApplication(at: url, configuration: cfg)
            return "Opened \(url.deletingPathExtension().lastPathComponent)."
        }
        if let site = webApps[lower], let url = URL(string: site) {
            NSWorkspace.shared.open(url)
            return "Opened \(name) in your browser."
        }
        if lower.range(of: #"^[a-z0-9-]+(\.[a-z0-9-]+)+(/.*)?$"#, options: .regularExpression) != nil, let url = URL(string: "https://" + lower) {
            NSWorkspace.shared.open(url)
            return "Opened \(lower)."
        }
        throw NeedsOperator(task: "Open “\(name)” for the user. It isn't an app name I recognise — find it (it may be installed under another name, be a web app, or need installing) and open it.",
                            screen: false, note: "I couldn't find an app called “\(name)”.")
    }

    /// Sanitizes free text before placing it inside an `mdfind` predicate literal.
    static func spotlightSafeQuery(_ raw: String) -> String {
        let mapped = raw.unicodeScalars.map { scalar -> UnicodeScalar in
            (CharacterSet.alphanumerics.contains(scalar) || scalar == "-" || scalar == "." || scalar == "_") ? scalar : " "
        }
        return String(String.UnicodeScalarView(mapped))
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .prefix(50).description
    }

    /// Queries macOS Spotlight (`mdfind`) for installed app bundles matching `raw`.
    static func spotlightApps(matching raw: String, timeout: TimeInterval = 0.5) -> [URL] {
        let safe = spotlightSafeQuery(raw)
        guard !safe.isEmpty else { return [] }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
        p.arguments = ["kMDItemContentType == 'com.apple.application-bundle' && kMDItemDisplayName == '*\(safe)*'cd"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return [] }
        let deadline = Date().addingTimeInterval(timeout)
        while p.isRunning && Date() < deadline { usleep(15_000) }
        if p.isRunning { p.terminate() }
        let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return out.split(separator: "\n").map { URL(fileURLWithPath: String($0)).standardizedFileURL.resolvingSymlinksInPath() }
    }

    /// The best installed app for a name: exact match, then prefix, then contains, via Spotlight and the usual folders.
    static func installedApp(named name: String) -> URL? {
        let lower = name.lowercased()
        if let running = NSWorkspace.shared.runningApplications.first(where: { ($0.localizedName ?? "").lowercased() == lower }), let url = running.bundleURL {
            return url
        }
        var candidates: [URL] = []
        let fm = FileManager.default
        for dir in ["/Applications", "/System/Applications", "/System/Applications/Utilities", "/Applications/Utilities", NSHomeDirectory() + "/Applications"] {
            for item in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] where item.hasSuffix(".app") {
                candidates.append(URL(fileURLWithPath: dir).appendingPathComponent(item))
            }
        }
        // Spotlight also knows apps in odd places (Chrome/Edge web apps, Setapp, Homebrew casks).
        candidates += spotlightApps(matching: name, timeout: 1.5)
        func base(_ u: URL) -> String { u.deletingPathExtension().lastPathComponent.lowercased() }
        let squashed = lower.replacingOccurrences(of: " ", with: "")
        return candidates.first { base($0) == lower || base($0).replacingOccurrences(of: " ", with: "") == squashed }
            ?? candidates.first { base($0).hasPrefix(lower) }
            ?? candidates.filter { base($0).contains(lower) }.min { base($0).count < base($1).count }
    }

    static func wifiDevice() async throws -> String {
        let out = try await sh("networksetup -listallhardwareports", in: home, timeout: 10)
        let lines = out.components(separatedBy: "\n")
        if let i = lines.firstIndex(where: { $0.contains("Wi-Fi") || $0.contains("AirPort") }), i + 1 < lines.count,
           let dev = lines[i + 1].components(separatedBy: "Device: ").last?.trimmingCharacters(in: .whitespaces), !dev.isEmpty {
            return dev
        }
        return "en0"
    }

    /// Synthetic key presses need Accessibility; without it macOS drops them silently, so say so instead.
    static func requireKeys() throws {
        guard AXIsProcessTrusted() else {
            throw ToolError.failed("I need Accessibility permission to press media and brightness keys. Turn it on in Settings › Computer control.")
        }
    }

    /// Presses a hardware media/brightness key (NX_KEYTYPE_*): 2 brightness up, 3 down, 16 play, 17 next, 18 previous.
    static func mediaKey(_ key: Int) {
        for down in [true, false] {
            let flags = NSEvent.ModifierFlags(rawValue: down ? 0xa00 : 0xb00)
            let data1 = (key << 16) | ((down ? 0xa : 0xb) << 8)
            NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                               context: nil, subtype: 8, data1: data1, data2: -1)?.cgEvent?.post(tap: .cghidEventTap)
        }
    }
}

/// Display brightness through the system's private display frameworks (loaded at runtime, so a missing symbol just
/// means "not available"): DisplayServices on Apple Silicon and recent Macs, CoreDisplay on older ones. Tries every
/// online display, built-in first; external monitors usually can't be changed this way.
enum Brightness {
    private typealias DSGet = @convention(c) (UInt32, UnsafeMutablePointer<Float>) -> Int32
    private typealias DSSet = @convention(c) (UInt32, Float) -> Int32
    private typealias CDGet = @convention(c) (UInt32) -> Double
    private typealias CDSet = @convention(c) (UInt32, Double) -> Void
    private static let ds = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY)
    private static let cd = dlopen("/System/Library/Frameworks/CoreDisplay.framework/CoreDisplay", RTLD_LAZY)
    private static let dsGet: DSGet? = ds.flatMap { dlsym($0, "DisplayServicesGetBrightness") }.map { unsafeBitCast($0, to: DSGet.self) }
    private static let dsSet: DSSet? = ds.flatMap { dlsym($0, "DisplayServicesSetBrightness") }.map { unsafeBitCast($0, to: DSSet.self) }
    private static let cdGet: CDGet? = cd.flatMap { dlsym($0, "CoreDisplay_Display_GetUserBrightness") }.map { unsafeBitCast($0, to: CDGet.self) }
    private static let cdSet: CDSet? = cd.flatMap { dlsym($0, "CoreDisplay_Display_SetUserBrightness") }.map { unsafeBitCast($0, to: CDSet.self) }

    static let externalHint = "If nothing changed, this display doesn't let apps change its brightness — external monitors usually need their own buttons or an app like MonitorControl."

    /// Online displays, built-in first.
    static var displays: [CGDirectDisplayID] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(16, &ids, &count) == .success else { return [CGMainDisplayID()] }
        return Array(ids.prefix(Int(count))).sorted { CGDisplayIsBuiltin($0) != 0 && CGDisplayIsBuiltin($1) == 0 }
    }

    static func get() -> Float? {
        for d in displays {
            var b: Float = -1
            if let dsGet, dsGet(d, &b) == 0, (0...1).contains(b) { return b }
            if let cdGet, CGDisplayIsBuiltin(d) != 0 {
                let v = cdGet(d)
                if (0...1).contains(v) { return Float(v) }
            }
        }
        return nil
    }

    /// Sets every display that accepts it; true if at least one did (checked by reading it back when possible).
    static func set(_ value: Float) -> Bool {
        let v = max(0, min(1, value))
        var changed = false
        for d in displays {
            if let dsSet, dsSet(d, v) == 0 { changed = true; continue }
            if let cdSet, CGDisplayIsBuiltin(d) != 0 { cdSet(d, Double(v)); changed = true }
        }
        guard changed else { return false }
        if let now = get() { return abs(now - v) < 0.08 }
        return true
    }
}
