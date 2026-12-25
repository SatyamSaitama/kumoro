import AppKit
import Foundation

enum VoiceMode { case assistant, dictation, talk, call }

struct Walkthrough: Equatable {
    var goal: String
    var completed: [String] = []
    var current: String = ""
    var step: Int = 1
    /// The model's rough roadmap from step 1, adapted as the screen changes; keeps later steps on course.
    var plan: [String] = []
    /// Long enough for a real tutorial (e.g. a first Photoshop drawing); you can always press Stop.
    static let maxSteps = 60
}

/// Routines, announcements, quiet mode and the agent workspace folder.
extension AppState {
    // MARK: Announcements

    /// True while another app is using the microphone (e.g. a call) and quiet mode is on.
    var isQuiet: Bool {
        // Another app on the mic (a call): don't talk over it. (Our own wake word used to count here, muting everything.)
        settings.quietWhenMicBusy && !speech.isRecording && micTakenBy != nil
    }

    func announce(_ text: String, spoken: String? = nil) {
        guard !isQuiet else { return }
        if settings.announceBesideCursor { showBubble(text) }
        if Edition.kumoroOnly ? KumoroSession.shared.speakReplies : settings.announceSpoken, !quietHours, let spoken, speech.state == .idle, !coordinatorGenerating {
            speech.speak(spoken, voiceIdentifier: settings.voiceIdentifier)
        }
    }

    func showBubble(_ text: String, seconds: Double = 6) {
        cursorBubble = text
        bubbleClear?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.cursorBubble = nil }
        bubbleClear = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    // MARK: Workspace folder

    var workspaceURL: URL {
        URL(fileURLWithPath: (settings.workspacePath as NSString).expandingTildeInPath, isDirectory: true)
    }

    // MARK: Greeting

    var greeting: String {
        let h = Calendar.current.component(.hour, from: Date())
        let part = h < 5 ? "Up late" : h < 12 ? "Morning" : h < 17 ? "Afternoon" : "Evening"
        let first = NSFullUserName().split(separator: " ").first.map(String.init) ?? ""
        return first.isEmpty ? "\(part)." : "\(part), \(first)."
    }
}
