import AppKit
import Foundation

/// "Show me on screen": capture → OCR → model → marks drawn on the display.
extension AppState {
    func clearGuide() {
        Router.shared.stopTour()   // a click ends a find-all tour along with its marks
        pointerTour?.cancel(); pointerTour = nil
        Router.shared.clearGuide()
    }

    /// Explicit setting, else the smallest vision-capable local model, else the deep model (text-only guidance).
    var guideTarget: ModelTarget? {
        if settings.memoryProfile.isLight, let s = smallTarget { return s }
        if let t = settings.guideTarget { return t }
        let vision = allLocalTargets.filter { modelInfo($0)?.supportsVision == true }
            .sorted { (modelInfo($0)?.paramsBillions ?? 99) < (modelInfo($1)?.paramsBillions ?? 99) }
        return vision.first(where: { (modelInfo($0)?.paramsBillions ?? 0) >= 7 }) ?? vision.first ?? settings.deepTarget ?? settings.quickTarget
    }

    func runGuide(query: String, convID: UUID, reason: String, decidedBy: String, fromVoice: Bool) async {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { banner = "Tell me what to find on screen."; return }
        guard await permissions.ensure(.screenRecording) else { return }
        guard case .success(let (provider, model, note)) = resolve(.screen) else {
            if case .failure(.message(let m)) = resolve(.screen) { banner = m }
            return
        }
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main!
        let vision = modelInfo(ModelTarget(providerID: provider.id, model: model))?.supportsVision == true

        Router.shared.hideHomeForCapture()
        try? await Task.sleep(for: .milliseconds(220))  // let the panel animate away
        capturing = true
        CaptureIndicator.show()
        let image: CGImage
        do {
            image = try await ScreenContextService.shared.captureDisplay(screen)
        } catch {
            CaptureIndicator.hide(); capturing = false
            banner = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            return
        }
        let elements = await ScreenGuide.elements(from: image)
        let png = vision ? ScreenContextService.png(image, maxSide: 1400) : nil
        CaptureIndicator.hide()
        capturing = false

        var sources = ["Text found on \(screen.localizedName) (\(elements.count) items, on-device OCR)"]
        if vision { sources.append("Screenshot of \(screen.localizedName) (image)") }
        else { sources.append("No screenshot sent: \(model) can’t read images, so only on-screen text was used") }
        let route = RouteRecord(kind: .screen, providerName: provider.name, endpointHost: provider.host, model: model,
                                isLocal: provider.isLocal, reason: "\(reason) \(note).", decidedBy: decidedBy, contextSources: sources)
        let user = Message(role: .user, authorName: "You", text: q,
                           attachments: [ContextAttachment(kind: .display, label: "Screen: \(screen.localizedName) (discarded after use)")])
        var reply = Message(role: .coordinator, authorName: "Coordinator", text: "", status: .streaming, route: route)
        reply.isReasoning = true
        mutateConversation(convID) { c in
            c.messages.append(user); c.messages.append(reply)
            if c.title == "New conversation" { c.title = String(q.prefix(60)) }
        }
        showBubble("Looking at your screen…", seconds: 30)
        record("guide.start", "provider=\(provider.host) model=\(model) elements=\(elements.count) image=\(vision)")

        let messages: [[String: Any]] = [
            ModelGateway.message(provider.kind, role: "system", content: instructionsFirst + ScreenGuide.system),
            ModelGateway.message(provider.kind, role: "user",
                                 content: ScreenGuide.userPrompt(query: q, elements: elements, screenName: screen.localizedName, hasImage: vision),
                                 images: png.map { [$0] } ?? []),
        ]
        let msgID = reply.id
        let task = Task { [weak self] in
            guard let self else { return }
            do {
                let c = try await ModelGateway.complete(provider, model: model, messages: messages, jsonMode: true, reasoningEffort: "none", temperature: 0)
                guard let result = ScreenGuide.parse(c.content, elements: elements) else {
                    self.mutateMessage(convID, msgID) {
                        $0.status = .failed; $0.isReasoning = false
                        $0.error = "The model’s answer couldn’t be turned into marks. Try rephrasing, or pick a different screen guide model in Settings › Models."
                    }
                    self.cursorBubble = nil
                    return
                }
                let tail = result.marks.isEmpty ? "" : "\n\n_Marked \(result.marks.count) place\(result.marks.count == 1 ? "" : "s") on \(screen.localizedName). Click anywhere to clear._"
                self.mutateMessage(convID, msgID) { $0.text = result.say + tail; $0.status = .complete; $0.isReasoning = false }
                self.cursorBubble = nil
                Router.shared.showGuide(screen, result)
                if fromVoice || self.settings.speakResponses || !self.settings.cursorEnabled {
                    self.speech.speak(result.say, voiceIdentifier: self.settings.voiceIdentifier)
                }
                self.record("guide.complete", "marks=\(result.marks.count)")
            } catch is CancellationError {
                self.mutateMessage(convID, msgID) { $0.status = .cancelled; $0.isReasoning = false }
                self.cursorBubble = nil
            } catch {
                self.mutateMessage(convID, msgID) { $0.status = .failed; $0.isReasoning = false; $0.error = error.localizedDescription }
                self.cursorBubble = nil
                self.record("guide.failed", "model=\(model)")
            }
            self.generations[msgID] = nil
            self.scheduleSave()
        }
        generations[msgID] = task
    }
}
