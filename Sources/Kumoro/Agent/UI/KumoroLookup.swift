import AppKit

/// A selection is evidence for one read-only answer. It never enters the action executor.
enum KumoroLookup {
    static let title = "Circle to Search"

    static func webURL(_ text: String) -> URL? {
        guard let first = text.split(whereSeparator: \.isNewline).first else { return nil }
        return KumoroWebSearchCommand.parse("search the web for " + first)?.url
    }
}

@MainActor
final class KumoroSelection {
    let capture: Task<(CGImage?, String), Error>
    let permitted: () -> Bool

    init(screen: NSScreen, crop: CGRect, permitted: @escaping () -> Bool) {
        self.permitted = permitted
        let pictures = KumoroSession.shared.sendPictures
        capture = Task {
            try Task.checkCancellation()
            guard permitted() else { throw CaptureError.failed(ScreenPrivacy.notice) }
            let image = try await ScreenContextService.shared.captureDisplay(screen, cropTopLeft: crop)
            try Task.checkCancellation()
            let text = await ScreenContextService.recognizeText(image)
            guard permitted(), !text.components(separatedBy: .newlines).contains(where: KumoroGate.looksLikeSecret) else {
                throw CaptureError.failed("This selection may contain private information.")
            }
            return (pictures ? image : nil, text)
        }
    }
}

extension KumoroLauncherController {
    func searchCircle(_ screen: NSScreen, crop: CGRect) {
        state.cancelCircle()
        state.resetForDismissal()
        state.localResult = (KumoroLookup.title, "Looking up selection…")
        let session = KumoroSession.shared
        let policy = ScreenPrivacy.exclusions
        let frame = screen.frame
        let permitted = {
            guard !ScreenPrivacy.paused, ScreenPrivacy.exclusions == policy,
                  screen.frame == frame, session.phase != .paused else { return false }
            if session.isActive, case .window = session.scope { return false }
            return true
        }
        // Check privacy before activating our own window changes the frontmost app.
        guard permitted() else {
            state.localResult = (KumoroLookup.title, "Search is unavailable in a private app, paused session or window-only session.")
            show()
            return
        }
        state.selection = KumoroSelection(screen: screen, crop: crop, permitted: permitted)
        if session.isActive {
            session.circleQuestion = { [weak self] question in self?.answerCircle(question) }
        }
        show()
        answerCircle(nil)
    }

    /// A live session already has a microphone. Otherwise take exactly one utterance.
    func listenForCircle() -> Bool {
        guard isVisible, let selection = state.selection, !KumoroSession.shared.isActive else { return false }
        if state.circleVoice != nil { state.stopCircleVoice(); return true }
        let app = AppState.shared
        guard selection.permitted(), !KumoroNav.shared.dictating, !app.meetingNotesActive,
              !app.conversationActive, app.call == nil, app.speech.state == .idle else {
            state.localResult = (KumoroLookup.title, "Voice input is unavailable right now.")
            return true
        }
        let mic = KumoroVoice()
        state.circleVoice = mic
        app.wakeWord.stop()
        mic.onFinal = { [weak self, weak mic] question, _ in
            guard let self, let mic, state.circleVoice === mic else { return }
            state.stopCircleVoice()
            if ["stop", "cancel", "stop listening"].contains(KumoroGate.normalized(question)) { return }
            answerCircle(question)
        }
        mic.onError = { [weak self, weak mic] error in
            guard let self, let mic, state.circleVoice === mic else { return }
            state.stopCircleVoice()
            state.localResult = (KumoroLookup.title, error)
        }
        state.circleTimeout = Task { [weak self] in
            guard let self else { return }
            for permission in KumoroVoice.permissions where app.permissions.state(permission) != .allowed {
                guard !Task.isCancelled else { return }
                guard await app.permissions.ensure(permission) else {
                    mic.onError("Allow microphone and speech access to ask aloud.")
                    return
                }
            }
            guard !Task.isCancelled, state.circleVoice === mic else { return }
            guard selection.permitted(), !KumoroSession.shared.isActive, app.call == nil,
                  !app.meetingNotesActive, app.speech.state == .idle else { state.stopCircleVoice(); return }
            do { try mic.start() } catch { mic.onError(error.localizedDescription); return }
            UISound.listenStart.play()
            try? await Task.sleep(for: .seconds(30))
            if !Task.isCancelled { state.stopCircleVoice() }
        }
        return true
    }

    private func answerCircle(_ question: String?) {
        guard let selection = state.selection else { return }
        let session = KumoroSession.shared
        let permitted = selection.permitted
        state.cancelAnswer()
        if let question { state.localResult = (KumoroLookup.title, question + "…") }
        state.circleTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if !Task.isCancelled {
                    state.circlePlanner?.cancel()
                    state.circlePlanner = nil
                    state.circleTask = nil
                }
            }
            @MainActor func display(_ text: String, searchable: Bool = false) {
                guard !Task.isCancelled else { return }
                state.localResult = (KumoroLookup.title, text)
                state.circleURL = searchable ? KumoroLookup.webURL(text) : nil
                if searchable, state.circleVoice == nil { UISound.message.play() }
            }
            do {
                guard permitted(), !Task.isCancelled else { display("Selection sharing stopped."); return }
                let (image, text) = try await selection.capture.value
                try Task.checkCancellation()
                guard permitted() else { display("Selection sharing stopped."); return }
                guard let planner = session.buildPlanner(.lookup) else {
                    if text.isEmpty { display("Select a vision model to identify this image.") }
                    else { display(text, searchable: true) }
                    return
                }
                let pictures = image != nil && session.sendPictures && planner.acceptsPictures
                guard pictures || !text.isEmpty else {
                    display("No text found. Image lookup needs Include screenshots and a vision model.")
                    return
                }
                guard session.reserveLookup() else { display("Session model call limit reached."); return }
                state.circlePlanner = planner
                await planner.begin(goal: KumoroLookup.title)
                try Task.checkCancellation()
                guard permitted(), !pictures || session.sendPictures else { display("Selection sharing stopped."); return }
                let jpeg = pictures ? image.flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .jpeg, properties: [.compressionFactor: 0.82]) } : nil
                let prompt = (question.map { "User question about this selection: " + $0 } ?? "Identify and explain the selected subject.") + "\nSelected text follows.\n" + text.prefix(3000)
                let turn = KumoroTurn(goal: KumoroLookup.title, revision: 0, screenText: "", picture: jpeg,
                                       pictureSize: jpeg == nil ? nil : image.map { CGSize(width: $0.width, height: $0.height) },
                                       recent: [], results: [], steer: nil, rawPrompt: prompt)
                let answer = try await planner.next(turn) { _ in }.trimmingCharacters(in: .whitespacesAndNewlines)
                guard permitted() else { display("Selection sharing stopped."); return }
                if answer.isEmpty { display("No match found.") }
                else { display(answer, searchable: true) }
            } catch {
                display(error.localizedDescription)
            }
        }
    }
}
