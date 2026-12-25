import AppKit
import Foundation
import IOKit.ps

/// Small comforts: Esc always stops, a greeting once a day, quiet at night, a little celebration for long tasks,
/// and an honest word when the model is slow.
extension AppState {
    // MARK: Esc

    /// Esc (anywhere, with Accessibility; or in Kumoro's windows): stop talking, listening, answering and acting.
    /// The eye closes for a moment to show it heard. Returns whether anything was running.
    @discardableResult
    func escapeEverything() -> Bool {
        var stopped: [String] = []
        if canvas != nil || drawingTask != nil { escapePressed(); stopped.append("drawing") }
        if speech.state == .speaking || speech.state == .paused { speech.stopSpeaking(); stopped.append("speech") }
        if speech.isRecording || speech.state == .listening || speech.state == .transcribing, voiceMode != .dictation {
            speech.cancelListening(); stopped.append("listening")
        }
        if routineRunning { stopped.append("routine") }
        userStoppedAt = Date()   // a round already under way doesn't start the next one
        if isGenerating || coordinatorGenerating { stopCurrent(); stopped.append("answer") }
        if assistantLoop != nil || assistantActing {
            assistantLoop = nil
            assistantActing = false
            stopped.append("acting")
        }
        guard !stopped.isEmpty else { return false }
        record("esc.stop", stopped.joined(separator: ","))
        eyeBlinkAt = Date()
        return true
    }

    // MARK: Stop

    /// Just "stop" (or "cancel", "enough", "never mind"…), not "stop the music" or "stop the timer".
    nonisolated static func isStopCommand(_ text: String) -> Bool {
        let t = text.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " .,!?"))
            .replacingOccurrences(of: "^(hey kumoro|kumoro|okay|ok|no|please|just)[ ,]+", with: "", options: .regularExpression)
            .replacingOccurrences(of: "[ ,]+(please|now|kumoro|right now)$", with: "", options: .regularExpression)
        return ["stop", "stop it", "stop that", "stop stop", "stop everything", "stop doing that", "stop working", "cancel", "cancel it",
                "cancel that", "enough", "that's enough", "thats enough", "never mind", "nevermind", "forget it", "halt", "quit it",
                "abort", "leave it", "don't do that", "do not do that"].contains(t)
    }

    /// Everything that's running for you stops: loops and their next rounds, Operator, a drawing, speech, a walkthrough,
    /// questions it's waiting on, and conversation mode. Returns whether anything was running.
    @discardableResult
    func stopEverything() -> Bool {
        // A spoken or typed "stop" also stops code work in progress (the Esc key doesn't: a stray Esc shouldn't end a long build).
        let coding = runningCodingJobs
        for j in coding { cancelCodingJob(j.id) }
        let busy = escapeEverything() || walkthrough != nil || conversationActive || pendingConfirm != nil
            || pendingClarification != nil || talkBusy || drawingTask != nil || !coding.isEmpty
        userStoppedAt = Date()
        pendingConfirm = nil
        pendingClarification = nil
        assistantLoop = nil
        assistantActing = false
        drawingTask?.cancel()
        if walkthrough != nil { endWalkthrough() }
        if conversationActive { endConversation() }
        record("stop.everything", "busy=\(busy)")
        return busy
    }

    // MARK: Quiet hours

    /// After 10 pm and before 7 am Kumoro doesn't speak unless you asked it something.
    nonisolated static func isQuietHour(_ hour: Int) -> Bool { hour >= 22 || hour < 7 }
    var quietHours: Bool { Self.isQuietHour(Calendar.current.component(.hour, from: Date())) }

    // MARK: Greeting

    /// The first time you open Kumoro each day: a short hello by time of day (a bubble, never spoken after 10 pm).
    func greetIfFirstOpenToday(now: Date = Date()) {
        let day = Calendar.current.startOfDay(for: now)
        let d = UserDefaults.standard
        guard !persistenceDisabled, (d.object(forKey: "greeted.day") as? Date) != day else { return }
        d.set(day, forKey: "greeted.day")
        guard !OnboardingStep.inProgress else { return }   // the tour is saying hello
        showBubble(Self.dailyGreeting(hour: Calendar.current.component(.hour, from: now), name: NSFullUserName()), seconds: 4)
    }

    nonisolated static func dailyGreeting(hour: Int, name: String) -> String {
        let first = name.split(separator: " ").first.map(String.init) ?? ""
        let hi = hour < 5 ? "Up late" : hour < 12 ? "Morning" : hour < 17 ? "Afternoon" : "Evening"
        return first.isEmpty ? "\(hi)." : "\(hi), \(first)."
    }

    // MARK: Slow model

    /// Once per request that's been thinking 15 s: an honest nudge toward a smaller model.
    func slowModelHint() {
        record("model.slow_hint", currentModel?.model ?? "")
        showBubble("This is slow. A smaller model would be quicker — pick one in Settings › Models, or say “use lean mode”.", seconds: 8)
    }

    // MARK: Power

    /// The eye stops moving on battery below 20 % or in Low Power Mode (it still changes mood, just without animation).
    nonisolated static func eyesShouldRest(batteryPercent: Int?, charging: Bool, lowPowerMode: Bool) -> Bool {
        if lowPowerMode { return true }
        guard let p = batteryPercent, !charging else { return false }
        return p < 20
    }

    /// (percent, charging) for the internal battery, or nil on a desktop.
    nonisolated static func battery() -> (Int, Bool)? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for src in list {
            guard let d = IOPSGetPowerSourceDescription(info, src)?.takeUnretainedValue() as? [String: Any],
                  (d[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType,
                  let cur = d[kIOPSCurrentCapacityKey] as? Int, let max = d[kIOPSMaxCapacityKey] as? Int, max > 0 else { continue }
            let charging = (d[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue
            return (cur * 100 / max, charging)
        }
        return nil
    }

    /// From the status timer (every ~30 s).
    func updateEyeRest() {
        let b = Self.battery()
        let rest = Self.eyesShouldRest(batteryPercent: b?.0, charging: b?.1 ?? true, lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled)
        if rest != eyesResting { eyesResting = rest }
    }
}
