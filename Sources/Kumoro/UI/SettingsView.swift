import AppKit
import AVFoundation
import Speech
import SwiftUI

struct PermissionRow: View {
    let kind: PermissionKind
    let app = AppState.shared

    var body: some View {
        let state = app.permissions.state(kind)
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label(kind.title, systemImage: kind.symbol).font(.body.weight(.medium))
                Spacer()
                Label(state.rawValue, systemImage: state.symbol)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(state == .allowed ? .green : (state == .denied ? .red : .secondary))
                    .accessibilityLabel("\(kind.title): \(state.rawValue)")
            }
            Text(kind.explanation).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if state != .notUsed {
                HStack {
                    if state == .notRequested {
                        Button("Request access") { Task { await app.permissions.request(kind) } }
                    }
                    Button("Open System Settings") { app.permissions.openSettings(kind) }
                    if state == .needsRecheck {
                        Button("Quit & reopen") { relaunch() }
                            .help("macOS applies Screen Recording and Accessibility changes after the app restarts")
                    }
                }
                .controlSize(.small)
            }
        }
        .padding(.vertical, 4)
    }

    private func relaunch() {
        KumoroPermissionGuide.reopen()   // quitting saves
    }
}


struct MicrophoneSection: View {
    @Bindable var app = AppState.shared
    @State private var tester = MicTester()
    @State private var devices: [AudioInputDevice] = []

    var body: some View {
        Section("Microphone") {
            Picker("Input device", selection: $app.settings.inputDeviceUID) {
                Text("This Mac's microphone (keeps headphones in music mode)").tag(String?.none)
                ForEach(devices) { d in Text(d.name).tag(Optional(d.uid)) }
                if let uid = app.settings.inputDeviceUID, !devices.contains(where: { $0.uid == uid }) {
                    Text("Unavailable device").tag(Optional(uid))
                }
            }
            HStack(spacing: 12) {
                Button(tester.running ? "Stop test" : "Test microphone") {
                    if tester.running { tester.stop() } else {
                        Task {
                            if await app.permissions.ensure(.microphone) { tester.start(uid: app.settings.inputDeviceUID) }
                        }
                    }
                }
                LevelMeter(level: tester.level)
                    .accessibilityLabel("Input level")
                    .accessibilityValue("\(Int(tester.level * 100)) percent")
            }
            if let e = tester.error { Text(e).font(.caption).foregroundStyle(.orange) }
            Text("Speak normally; the bars should move. The test records nothing and stops after 8 seconds.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .onAppear { devices = AudioDevices.inputs() }
        .onDisappear { tester.stop() }
    }
}

struct LevelMeter: View {
    let level: Float
    var body: some View {
        HStack(spacing: 2) {
            ForEach(0..<24, id: \.self) { i in
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(Float(i) / 24 < level ? (i > 19 ? Color.orange : Color.green) : Color.secondary.opacity(0.25))
                    .frame(width: 5, height: 14)
            }
        }
    }
}


/// VibeVoice / faster-whisper engines from the PersonalAI project, run as a local sidecar.
struct LocalVoiceSection: View {
    @Bindable var app = AppState.shared
    let server = VoiceServer.shared
    private let columns = [GridItem(.adaptive(minimum: 104), spacing: 8)]

    var body: some View {
        Section {
            Picker("Speech output", selection: $app.settings.ttsEngine) {
                Text("macOS voices").tag(VoiceEngineKind.system)
                Text(VoiceServer.shared.usesKokoro ? "Kokoro (local, fast, 28 voices)" : "VibeVoice (local, expressive)").tag(VoiceEngineKind.local)
            }
            if server.isNeeded {
                HStack(spacing: 8) {
                    switch server.status {
                    case .ready: Label("Local voice engine ready", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    case .starting(let m): ProgressView().controlSize(.small); Text(m).foregroundStyle(.secondary)
                    case .failed(let m): Label(m, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    case .stopped: Label("Not running", systemImage: "pause.circle").foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(server.status == .ready ? "Restart" : "Start") { server.start(force: true) }.controlSize(.small)
                }
                .font(.caption)
            }
            if app.settings.ttsEngine == .local && !server.voices.isEmpty {
                LazyVGrid(columns: columns, spacing: 8) {
                    ForEach(server.voices, id: \.self) { v in
                        let selected = app.settings.vibeVoice == v
                        Button {
                            app.settings.vibeVoice = v
                            app.speech.previewLocal("Hi, I’m \(v). This is how I’ll sound.", voice: v)
                        } label: {
                            VStack(spacing: 3) {
                                Image(systemName: "waveform.circle.fill").font(.title3)
                                Text(v).font(.callout.weight(.semibold))
                            }
                            .frame(maxWidth: .infinity, minHeight: 56)
                            .background(selected ? Color.accentColor.opacity(0.2) : Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
                            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 2))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Voice \(v)")
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
            }
            if app.settings.ttsEngine == .local && !VoiceServer.shared.usesKokoro {
                Picker("VibeVoice quality", selection: $app.settings.vibeSteps) {
                    Text("Fastest").tag(2)
                    Text("Balanced (recommended)").tag(3)
                    Text("Best — can stall").tag(5)
                }
            }
            LabeledContent("PersonalAI folder") {
                TextField("", text: $app.settings.personalAIPath).textFieldStyle(.roundedBorder).frame(maxWidth: 260)
            }
        } header: { Text("Voice engines") } footer: {
            Text("Local engines reuse Microsoft VibeVoice-Realtime and faster-whisper from your PersonalAI project. They run on this Mac through a private localhost server started by the app; nothing leaves your Mac. VibeVoice speaks English only, and the app falls back to macOS voices if it isn’t ready.")
        }
    }
}

/// Named commands the assistant can run on request ("run backup photos"), added here or by an agent with your OK.
struct SavedFunctionsSection: View {
    @Bindable var app = AppState.shared
    @State private var name = ""
    @State private var command = ""
    @State private var summary = ""

    var body: some View {
        Section("Saved commands") {
            if app.settings.savedFunctions.isEmpty {
                Text("Save a terminal command under a name and just ask for it later (“run saved backup photos”).")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(app.settings.savedFunctions) { f in
                HStack {
                    VStack(alignment: .leading) {
                        Text(f.name)
                        Text(f.command).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(2)
                        if !f.description.isEmpty { Text(f.description).font(.caption2).foregroundStyle(.secondary) }
                    }
                    Spacer()
                    Button("Remove") { app.settings.savedFunctions.removeAll { $0.id == f.id } }.controlSize(.small)
                }
            }
            TextField("Name", text: $name)
            TextField("Command (zsh)", text: $command).font(.callout.monospaced())
            TextField("What it does (optional)", text: $summary)
            Button("Save command") {
                let n = name.trimmingCharacters(in: .whitespaces)
                app.settings.savedFunctions.removeAll { $0.name.lowercased() == n.lowercased() }
                app.settings.savedFunctions.append(SavedFunction(name: n, description: summary, command: command))
                name = ""; command = ""; summary = ""
            }
            .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || command.trimmingCharacters(in: .whitespaces).isEmpty)
            Text("Kumoro always asks before running one.").font(.caption).foregroundStyle(.secondary)
        }
    }
}

enum RecognitionLocales {
    static let all: [Locale] = SFSpeechRecognizer.supportedLocales()
        .sorted { (Locale.current.localizedString(forIdentifier: $0.identifier) ?? "") < (Locale.current.localizedString(forIdentifier: $1.identifier) ?? "") }
}

struct VocabularyEditor: View {
    @Bindable var app = AppState.shared
    @State private var word = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Words to spell right").font(.callout)
            FlowRow {
                ForEach(app.settings.vocabulary, id: \.self) { w in
                    HStack(spacing: 4) {
                        Text(w)
                        Button { app.settings.vocabulary.removeAll { $0 == w } } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).accessibilityLabel("Remove \(w)")
                    }
                    .font(.caption)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Color.secondary.opacity(0.15), in: Capsule())
                }
            }
            HStack {
                TextField("Name, product, jargon…", text: $word).onSubmit(add)
                Button("Add", action: add).disabled(word.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            Text("Helps recognition with names and terms. Stays on this Mac.").font(.caption).foregroundStyle(.secondary)
        }
    }
    private func add() {
        let w = word.trimmingCharacters(in: .whitespaces)
        guard !w.isEmpty, !app.settings.vocabulary.contains(w) else { return }
        app.settings.vocabulary.append(w)
        word = ""
    }
}
