import AppKit
import Foundation

/// Something you turned on that can't run right now, in one plain line with one fix. Shown as an amber dot on the
/// notch and a line in the peek.
struct HealthIssue: Identifiable, Equatable {
    enum Fix: Equatable {
        case permission(PermissionKind)
        case startModelServer
        case restartVoice
        case settings(KumoroPrefsSection)
        case showReport(URL?)
    }
    var id: String
    var text: String
    var fix: Fix
    var fixTitle = "Fix"
    /// Notes about the past (a crash last time) can be closed; live problems stay until they're fixed.
    var dismissible = false
}

extension AppState {
    /// Everything the user turned on that can't run right now. Cheap: reads cached permission states, never asks macOS.
    var healthIssues: [HealthIssue] {
        var out: [HealthIssue] = []
        let perms = permissions
        func broken(_ k: PermissionKind) -> Bool {
            perms.stale.contains(k) || perms.state(k) == .denied || perms.state(k) == .needsRecheck
        }
        func needs(_ feature: String, _ k: PermissionKind) {
            let stale = perms.stale.contains(k)
            out.append(HealthIssue(
                id: "perm.\(k.rawValue)",
                text: stale ? "\(feature) needs \(k.title). macOS is holding an old copy of Kumoro there: remove it from the list and add it again."
                            : "\(feature) needs \(k.title).",
                fix: .permission(k),
                fixTitle: stale ? "Re-add" : perms.state(k) == .notRequested ? "Allow" : "Fix"))
        }
        var flagged = Set<PermissionKind>()
        func need(_ feature: String, _ k: PermissionKind) { if flagged.insert(k).inserted { needs(feature, k) } }

        // The wake word listens in the background, so it can't ask: any missing permission stops it.
        if settings.wakeWordEnabled {
            if perms.state(.microphone) != .allowed || perms.stale.contains(.microphone) { need("Wake word", .microphone) }
            else if perms.state(.speechRecognition) != .allowed { need("Wake word", .speechRecognition) }
            else if !wakeWord.running, let p = lastWakeProblem {
                out.append(HealthIssue(id: "wake", text: "The wake word can't listen: \(p)", fix: .settings(.voice), fixTitle: "Settings"))
            }
        }
        // The rest ask when first used, so only a refusal (or a stale grant) counts.
        if settings.pushToTalkEnabled {
            if broken(.microphone) { need("Talking to me", .microphone) }
            if broken(.speechRecognition), settings.sttEngine != .local { need("Talking to me", .speechRecognition) }
        }
        if settings.pushToTalkEnabled, settings.modifierPushToTalk, broken(.accessibility) {
            need("Holding \(settings.pushToTalkChord.title) to talk", .accessibility)
        }
        if broken(.screenRecording) { need("Seeing your screen", .screenRecording) }

        if let p = modelServerDown {
            out.append(HealthIssue(id: "model.down", text: "\(p.name) isn't running, so I can't answer.", fix: .startModelServer, fixTitle: "Start"))
        }
        let voice = VoiceServer.shared
        if voice.isNeeded, case .failed(let why) = voice.status {
            // Missing files won't fix themselves with a restart: send them to the path setting instead.
            if why.hasPrefix("Couldn’t find") || why.contains("missing") {
                out.append(HealthIssue(id: "voice", text: "My local voice can't start, so I'm using the Mac voice. \(why)", fix: .settings(.voice), fixTitle: "Settings"))
            } else {
                out.append(HealthIssue(id: "voice", text: "My local voice stopped, so I'm using the Mac voice for now.", fix: .restartVoice, fixTitle: "Restart"))
            }
        }
        if let last = lastRunProblem {
            out.append(HealthIssue(id: "lastRun", text: last.text, fix: .showReport(last.report),
                                   fixTitle: last.report == nil ? "OK" : "Show report", dismissible: true))
        }
        return out.filter { !dismissedHealth.contains($0.id) }
    }

    func fixHealth(_ issue: HealthIssue) {
        record("health.fix", issue.id)
        switch issue.fix {
        case .permission(let k):
            Task {
                await permissions.fix(k)
                wakeRetryAt = .distantPast   // the wake word tries again on the next tick
                if k == .accessibility { Router.shared.hotkeysChanged() }
            }
        case .startModelServer:
            startModelServer()
        case .restartVoice:
            VoiceServer.shared.restartNow()
        case .settings(let tab):
            Router.shared.openSettings(tab)
        case .showReport(let url):
            if let url { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            dismissHealth(issue)
        }
    }

    func dismissHealth(_ issue: HealthIssue) {
        guard issue.dismissible else { return }
        dismissedHealth.insert(issue.id)
        if issue.id == "lastRun" { lastRunProblem = nil }
    }

    /// A permission changed while running (granted in System Settings, or revoked): pick it up without a restart.
    func permissionsChanged() {
        record("permissions.changed", PermissionKind.allCases.map { "\($0.rawValue)=\(permissions.state($0) == .allowed ? 1 : 0)" }.joined(separator: " "))
        wakeRetryAt = .distantPast
        Router.shared.hotkeysChanged()
    }

    // MARK: Model server down / back

    /// A local model server you use refused a request. Say so once, then watch for it to come back.
    func modelServerWentDown(_ p: ProviderConfig) {
        guard providerURLsInUse.contains(p.baseURL), modelServerDown?.id != p.id else { return }
        modelServerDown = p
        record("model.server_down", p.name)
        showBubble("\(p.name) isn't running — start it? Hover the notch and press Start, and I'll pick up where we left off.", seconds: 9)
        modelServerWatch?.cancel()
        modelServerWatch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled else { return }
                if (try? await ModelGateway.listModels(p, autoStart: false)) != nil {
                    self?.modelServerCameBack(p)
                    return
                }
            }
        }
    }

    func modelServerCameBack(_ p: ProviderConfig) {
        guard modelServerDown?.id == p.id else { return }
        modelServerDown = nil
        modelServerWatch = nil
        record("model.server_back", p.name)
        if let retry = pendingModelRetry, Date() < retry.until {
            pendingModelRetry = nil
            showBubble("\(p.name) is back — trying that again.", seconds: 4)
            retry.run()
        } else {
            pendingModelRetry = nil
            showBubble("\(p.name) is back.", seconds: 3)
        }
        Task { await refreshModels() }
    }

    /// The health strip's Start button: start the server (or open the app when there's no command-line tool).
    func startModelServer() {
        guard let p = modelServerDown else { return }
        showBubble("Starting \(p.name)…", seconds: 4)
        Task {
            if await ModelServerLauncher.shared.ensure(p, force: true) { modelServerCameBack(p); return }
            let app = p.kind == .ollama ? "Ollama" : "LM Studio"
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: p.kind == .ollama ? "com.electron.ollama" : "ai.elementlabs.lmstudio")
                ?? ["/Applications/\(app).app"].map(URL.init(fileURLWithPath:)).first(where: { FileManager.default.fileExists(atPath: $0.path) }) {
                NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) { _, _ in }
                showBubble("I opened \(app). Start its server (Developer tab) and I'll notice.", seconds: 8)
            } else {
                showBubble("I couldn't find \(app) on this Mac. Install it, or pick another model in Settings › Models.", seconds: 8)
            }
        }
    }
}
