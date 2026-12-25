import AppKit
import SwiftUI

struct ComposerView: View {
    var compact = false
    var focusTrigger = 0
    @Bindable var app = AppState.shared
    @FocusState private var focused: Bool
    @State private var windows: [WindowChoice] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let b = app.banner {
                HStack(alignment: .top) {
                    Image(systemName: "info.circle.fill").foregroundStyle(.orange)
                    Text(b).font(.callout).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button { app.banner = nil } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain).accessibilityLabel("Dismiss notice")
                }
                .padding(8)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            }
            if app.voiceState != .idle { VoiceStatusView(state: app.voiceState) }
            if app.editMode {
                HStack(spacing: 6) {
                    Image(systemName: "cursorarrow.rays").foregroundStyle(.orange)
                    Text("Edit mode").font(.caption.weight(.semibold))
                    Text("The assistant sees your screen and uses the mouse and keyboard. Esc stops an action.").font(.caption).lineLimit(1)
                    Spacer()
                    Button("Exit") { app.setEditMode(false) }.controlSize(.small)
                }
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(Color.orange.opacity(0.14), in: Capsule())
                .help("The assistant acts on screen without asking at each step until you exit. Esc stops an action.")
            }
            if !app.draftAttachments.isEmpty {
                FlowRow {
                    ForEach(app.draftAttachments) { a in
                        AttachmentChip(attachment: a) { app.draftAttachments.removeAll { $0.id == a.id } }
                    }
                }
            }
            HStack(alignment: .bottom, spacing: 8) {
                attachMenu
                TextField(placeholder, text: $app.draft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...(compact ? 5 : 10))
                    .focused($focused)
                    .onSubmit { if app.settings.sendShortcut == .returnKey { app.submitDraft() } }
                    .padding(.vertical, 6)
                    .accessibilityLabel(placeholder)
                micButton
                sendOrStop
            }
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .textBackgroundColor).opacity(0.6)))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(focused ? Color.accentColor.opacity(0.6) : Color.secondary.opacity(0.25)))
            HStack(spacing: 8) {
                routeIndicator
                Spacer()
                Text(app.settings.sendShortcut.hint).font(.caption2).foregroundStyle(.secondary)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            for p in providers {
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    if let url { Task { @MainActor in AppState.shared.attachFile(url) } }
                }
            }
            return true
        }
        .onPasteCommand(of: [.fileURL]) { providers in
            for p in providers {
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    if let url { Task { @MainActor in AppState.shared.attachFile(url) } }
                }
            }
        }
        .onAppear { focused = true }
        .onChange(of: focusTrigger) { focused = true }
    }

    private var placeholder: String {
        return compact ? "Ask anything…" : "Ask anything…"
    }

    private var attachMenu: some View {
        Menu {
            Section("Ask about screen") {
                Button("Front window (\(ScreenContextService.shared.lastExternalApp?.localizedName ?? "app"))") { Task { await app.attachFrontWindow() } }
                Button("Select a region…") { Task { await app.attachRegion() } }
                Button("Entire display") { Task { await app.attachDisplay() } }
                Menu("Choose a window") {
                    if windows.isEmpty { Text("Open this menu again after granting Screen Recording") }
                    ForEach(windows) { w in Button(w.label) { Task { await app.attachWindow(w) } } }
                }
            }
            Section("Files") {
                Button("Attach a file…") {
                    let panel = NSOpenPanel()
                    panel.allowsMultipleSelection = true
                    NSApp.activate(ignoringOtherApps: true)
                    if panel.runModal() == .OK { panel.urls.forEach { app.attachFile($0) } }
                }
            }
            Section("Other context") {
                Button("Selected text in front app") { Task { await app.attachSelectedText() } }
                if app.settings.overlayEnabled { Button("Annotate screen…") { Router.shared.showOverlay() } }
            }
        } label: {
            Image(systemName: app.capturing ? "record.circle" : "plus.viewfinder")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Attach screen or selected text (you review it before sending)")
        .accessibilityLabel("Attach context")
        .task {
            if CGPreflightScreenCaptureAccess() { windows = (try? await ScreenContextService.shared.windows()) ?? [] }
        }
    }

    private var micButton: some View {
        Button { app.toggleVoice() } label: {
            Image(systemName: app.speech.isRecording ? "stop.circle.fill" : "mic")
                .foregroundStyle(app.speech.isRecording ? .red : .secondary)
        }
        .buttonStyle(.plain)
        .padding(.bottom, 6)
        .disabled(!app.settings.pushToTalkEnabled)
        .help(app.speech.isRecording ? "Stop recording" : "Click to talk, or hold \(app.settings.hotkeyPushToTalk.display)")
        .accessibilityLabel(app.speech.isRecording ? "Stop recording" : "Start voice input")
    }

    @ViewBuilder private var sendOrStop: some View {
        if app.coordinatorGenerating {
            Button { app.stopCurrent() } label: { Image(systemName: "stop.fill") }
            .buttonStyle(.borderedProminent).tint(.red).controlSize(.small).padding(.bottom, 4)
            .keyboardShortcut(".", modifiers: .command)
            .help("Stop (⌘.)")
            .accessibilityLabel("Stop")
        } else {
            let send = Button { app.submitDraft() } label: { Image(systemName: "arrow.up") }
                .buttonStyle(.borderedProminent).controlSize(.small).padding(.bottom, 4)
                .disabled(app.draft.trimmingCharacters(in: .whitespaces).isEmpty && app.draftAttachments.isEmpty)
                .help("Send (\(app.settings.sendShortcut.hint))")
                .accessibilityLabel("Send")
            if app.settings.sendShortcut == .commandReturn { send.keyboardShortcut(.return, modifiers: .command) } else { send }
        }
    }

    /// Shows where the next request will go, with an override menu.
    private var routeIndicator: some View {
        Menu {
            Button { app.routeOverride = nil } label: {
                Label("Automatic (\(app.settings.routingMode == .manual ? "manual: \(app.settings.manualRoute.title)" : "quick or deep"))",
                      systemImage: app.routeOverride == nil ? "checkmark" : "")
            }
            ForEach(RouteKind.allCases.filter { $0 != .background }) { k in
                Button { app.routeOverride = k } label: { Label(k.title, systemImage: app.routeOverride == k ? "checkmark" : k.symbol) }
            }
            ModelMenus()
            Section("Edit mode") {
                Button(app.editMode ? "Exit edit mode" : "Edit mode — let the assistant use your screen") { app.setEditMode(!app.editMode) }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: routeSymbol)
                Text(routeText).lineLimit(1)
            }
            .font(.caption)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Where your next message goes. Click to override.")
        .accessibilityLabel("Next request route: \(routeText). Change route")
    }

    private var routeSymbol: String {
        return (app.routeOverride ?? (app.settings.routingMode == .manual ? app.settings.manualRoute : nil))?.symbol ?? "arrow.triangle.branch"
    }

    private var routeText: String {
        let kind = app.routeOverride ?? (app.settings.routingMode == .manual ? app.settings.manualRoute : nil)
        switch kind {
        case .background?:
            return "→ Auto · quick: \(targetText(.quick))"
        case let k?:
            return "→ \(k.title) · \(targetText(k))"
        case nil:
            return "→ Auto · quick: \(targetText(.quick))"
        }
    }

    private func targetText(_ k: RouteKind) -> String {
        switch app.resolve(k) {
        case .success(let (p, model, _)): return "\(model) · \(p.isLocal ? "local" : "EXTERNAL \(p.host)")"
        case .failure: return "no model set"
        }
    }
}

/// Every model you have, right in the chat box's menu: one for everything, and optionally one for clicking and typing.
struct ModelMenus: View {
    let app = AppState.shared

    var body: some View {
        Section("Model — \(app.currentModel?.model ?? "none")") {
            Menu("Model for everything") {
                ForEach(app.modelChoices, id: \.provider.id) { choice in
                    Section(choice.provider.name + (choice.provider.isLocal ? "" : " (external)")) {
                        ForEach(choice.models) { m in
                            let t = ModelTarget(providerID: choice.provider.id, model: m.id)
                            Button { app.useForEverything(t) } label: {
                                Label(m.id + (m.supportsVision == true ? "  👁" : ""), systemImage: app.currentModel == t ? "checkmark" : "")
                            }
                        }
                    }
                }
                extras
            }
            Menu("Clicking & typing — \(app.settings.computerUseTarget?.model ?? "same as main")") {
                Button { app.useForComputer(nil) } label: {
                    Label("Same as main model", systemImage: app.settings.computerUseTarget == nil ? "checkmark" : "")
                }
                ForEach(app.modelChoices, id: \.provider.id) { choice in
                    Section(choice.provider.name + (choice.provider.isLocal ? "" : " (external)")) {
                        ForEach(choice.models.filter { $0.supportsVision == true }) { m in
                            let t = ModelTarget(providerID: choice.provider.id, model: m.id)
                            Button { app.useForComputer(t) } label: {
                                Label(m.id + "  👁", systemImage: app.settings.computerUseTarget == t ? "checkmark" : "")
                            }
                        }
                    }
                }
                extras
            }
        }
    }

    @ViewBuilder private var extras: some View {
        Divider()
        if let p = app.hiddenExternalProvider {
            Button("Show \(p.name) models (allows external providers)") {
                app.settings.allowExternalProviders = true
                Task { await app.refreshModels() }
            }
        }
        Button("Refresh model list") { Task { await app.refreshModels() } }
    }
}
