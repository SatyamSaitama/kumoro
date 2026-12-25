import AppKit
import AVFoundation
import ApplicationServices
import Observation
import Security
import Speech

enum PermissionKind: String, CaseIterable, Identifiable {
    case microphone, speechRecognition, screenRecording, systemAudio, accessibility
    var id: String { rawValue }

    var title: String {
        switch self {
        case .microphone: "Microphone"
        case .speechRecognition: "Speech Recognition"
        case .screenRecording: "Screen Recording"
        case .systemAudio: "System Audio Recording"
        case .accessibility: "Accessibility"
        }
    }
    var symbol: String {
        switch self {
        case .microphone: "mic"
        case .speechRecognition: "waveform"
        case .screenRecording: "rectangle.dashed.badge.record"
        case .systemAudio: "speaker.wave.2"
        case .accessibility: "accessibility"
        }
    }
    /// Plain-language explanation: feature, data, where it's processed.
    var explanation: String {
        switch self {
        case .microphone:
            "Used while Kumoro listens, while the wake word is on (if you turn it on), and while taking meeting notes. Speech is turned into text on this Mac; audio is never saved."
        case .speechRecognition:
            "Turns your speech into text. Kumoro uses on-device recognition, so audio doesn’t leave this Mac unless you allow server recognition in Voice settings."
        case .screenRecording:
            "Lets the assistant see the screen you’re asking about, and hear the call’s sound when you ask it to take meeting notes. Screenshots stay in memory and go only to the model you picked."
        case .systemAudio:
            "Only for meeting notes, when you ask: the call’s sound is transcribed on this Mac so others’ words make it into the notes. Only text is kept, never audio. macOS grants this with Screen Recording."
        case .accessibility:
            "Lets it click, type and press keys for you when you ask, and read what’s on screen. Your approval level decides when it stops to ask first."
        }
    }
    var settingsURL: URL? {
        let anchor: String? = switch self {
        case .microphone: "Privacy_Microphone"
        case .speechRecognition: "Privacy_SpeechRecognition"
        case .screenRecording: "Privacy_ScreenCapture"
        case .systemAudio: "Privacy_AudioCapture"
        case .accessibility: "Privacy_Accessibility"
        }
        return anchor.flatMap { URL(string: "x-apple.systempreferences:com.apple.preference.security?\($0)") }
    }
    /// The TCC service name `tccutil` uses.
    var tccService: String {
        switch self {
        case .microphone: "Microphone"
        case .speechRecognition: "SpeechRecognition"
        case .screenRecording, .systemAudio: "ScreenCapture"
        case .accessibility: "Accessibility"
        }
    }
}

enum PermissionState: String {
    case notRequested = "Not requested"
    case allowed = "Allowed"
    case denied = "Denied"
    case needsRecheck = "Needs restart/recheck"
    case notUsed = "Not used"

    var symbol: String {
        switch self {
        case .allowed: "checkmark.circle.fill"
        case .denied: "xmark.octagon.fill"
        case .needsRecheck: "arrow.clockwise.circle"
        case .notRequested: "circle.dashed"
        case .notUsed: "minus.circle"
        }
    }
}

@MainActor @Observable
final class PermissionCenter {
    private(set) var states: [PermissionKind: PermissionState] = [:]
    /// Granted to an older build of Kumoro, so System Settings shows it on while macOS refuses this one. The fix is
    /// removing the old entry and adding it again.
    private(set) var stale: Set<PermissionKind> = []
    /// Called after a refresh that changed something (a permission was granted or revoked while running).
    @ObservationIgnored var onChange: (() -> Void)?

    init() { refresh() }

    func state(_ k: PermissionKind) -> PermissionState { states[k] ?? .notRequested }

    func refresh() {
        var next: [PermissionKind: PermissionState] = [:]
        next[.microphone] = switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: .allowed
        case .denied, .restricted: .denied
        default: .notRequested
        }
        next[.speechRecognition] = switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: .allowed
        case .denied, .restricted: .denied
        default: .notRequested
        }
        // macOS doesn't report "denied" for these two; after a prompt we can only say "recheck".
        next[.screenRecording] = CGPreflightScreenCaptureAccess() ? .allowed
            : (UserDefaults.standard.bool(forKey: "requested.screen") ? .needsRecheck : .notRequested)
        next[.accessibility] = AXIsProcessTrusted() ? .allowed
            : (UserDefaults.standard.bool(forKey: "requested.ax") ? .needsRecheck : .notRequested)
        next[.systemAudio] = next[.screenRecording] ?? .notRequested   // ScreenCaptureKit audio (meeting notes) rides on Screen Recording

        var nextStale: Set<PermissionKind> = []
        for k in [PermissionKind.screenRecording, .accessibility] {
            let key = "permission.grantedTo.\(k.rawValue)"
            if next[k] == .allowed {
                if let me = Self.codeIdentity, UserDefaults.standard.string(forKey: key) != me { UserDefaults.standard.set(me, forKey: key) }
            } else if Self.isStale(grantedTo: UserDefaults.standard.string(forKey: key), current: Self.codeIdentity) {
                nextStale.insert(k)
            }
        }
        // Only publish real changes: views watching these redraw on every assignment.
        guard next != states || nextStale != stale else { return }
        let first = states.isEmpty
        states = next
        stale = nextStale
        if !first { onChange?() }
    }

    /// Granted to a differently signed copy of the app and not granted now: macOS matches these two permissions to
    /// the code signature, so the old entry in System Settings still shows on but doesn't cover this build.
    nonisolated static func isStale(grantedTo: String?, current: String?) -> Bool {
        guard let grantedTo, let current else { return false }
        return grantedTo != current
    }

    /// What macOS matches these grants against: the app's designated requirement (for our builds
    /// `identifier "dev.kumoro.app"`, stable across rebuilds; older builds used their code hash, and a renamed app has a
    /// new identifier). nil when unsigned (running from `swift run`).
    static let codeIdentity: String? = {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        var req: SecRequirement?
        guard SecCodeCopyDesignatedRequirement(staticCode, [], &req) == errSecSuccess, let req else { return nil }
        var text: CFString?
        guard SecRequirementCopyString(req, [], &text) == errSecSuccess, let text else { return nil }
        return text as String
    }()

    /// One click from the health strip: ask if never asked, otherwise clear a stale entry and ask again, then show
    /// the right pane in System Settings.
    func fix(_ k: PermissionKind) async {
        refresh()
        switch state(k) {
        case .allowed where !stale.contains(k): return
        case .notRequested:
            await request(k)
        case .denied where k == .microphone || k == .speechRecognition:
            openSettings(k)   // macOS won't ask twice; the switch is in System Settings
        default:
            // Screen Recording / Accessibility that should work but don't: remove the entry macOS is holding (an old
            // build's, or a switch that's off) so the prompt adds this build fresh.
            Self.resetEntry(k)
            await request(k)
            openSettings(k)
        }
        refresh()
    }

    /// `tccutil reset <service> <bundle id>`: removes only Kumoro's entry for one permission.
    nonisolated static func resetEntry(_ k: PermissionKind) {
        guard let id = Bundle.main.bundleIdentifier else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        p.arguments = ["reset", k.tccService, id]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
        p.waitUntilExit()
    }

    /// Shows a plain-language explanation first, then the system prompt. Returns whether access is granted.
    @discardableResult
    func ensure(_ k: PermissionKind) async -> Bool {
        refresh()
        switch state(k) {
        case .allowed: return true
        case .notUsed: return false
        case .denied, .needsRecheck:
            explainBlocked(k)
            return false
        case .notRequested:
            guard explainBeforeAsking(k) else { return false }
            await request(k)
            refresh()
            return state(k) == .allowed
        }
    }

    func request(_ k: PermissionKind) async {
        switch k {
        case .microphone:
            _ = await AVCaptureDevice.requestAccess(for: .audio)
        case .speechRecognition:
            await withCheckedContinuation { c in SFSpeechRecognizer.requestAuthorization { _ in c.resume() } }
        case .screenRecording:
            UserDefaults.standard.set(true, forKey: "requested.screen")
            _ = CGRequestScreenCaptureAccess()
        case .accessibility:
            UserDefaults.standard.set(true, forKey: "requested.ax")
            let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(opts)
        case .systemAudio:   // captured through ScreenCaptureKit, which asks for Screen Recording
            UserDefaults.standard.set(true, forKey: "requested.screen")
            _ = CGRequestScreenCaptureAccess()
        }
        refresh()
        // macOS's own prompt for these has an Open System Settings button; the guide waits for the user to get there.
        KumoroPermissionGuide.shared.begin(k, permissions: self)
    }

    /// Setup's Allow button. The row already says what it's for, so there is no second explanation. The two that macOS
    /// keeps in a list go straight to that list, with the guide beside it, instead of a prompt that only points there.
    func allowDuringSetup(_ k: PermissionKind) async {
        refresh()
        switch k {
        case .microphone, .speechRecognition:
            if state(k) == .notRequested { await request(k) } else { openSettings(k) }
        case .screenRecording, .systemAudio, .accessibility:
            if stale.contains(k) { Self.resetEntry(k) }
            UserDefaults.standard.set(true, forKey: k == .accessibility ? "requested.ax" : "requested.screen")
            openSettings(k)
            refresh()
        }
    }

    func openSettings(_ k: PermissionKind) {
        if let url = k.settingsURL { NSWorkspace.shared.open(url) }
        KumoroPermissionGuide.shared.begin(k, permissions: self)
    }

    private func explainBeforeAsking(_ k: PermissionKind) -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Allow \(k.title)?"
        alert.informativeText = k.explanation + "\n\nYou can change this any time in System Settings › Privacy & Security."
        alert.addButton(withTitle: "Continue")
        alert.addButton(withTitle: "Not Now")
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func explainBlocked(_ k: PermissionKind) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "\(k.title) isn’t available"
        var info = k.explanation + "\n\nTurn it on for Kumoro in System Settings › Privacy & Security."
        if k == .screenRecording || k == .accessibility {
            info += " If Kumoro already shows as on there, macOS is holding an old copy: select it, remove it with –, and add it again."
        }
        alert.informativeText = info + " Text chat keeps working without it."
        alert.addButton(withTitle: "Open System Settings")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn { openSettings(k) }
    }
}
