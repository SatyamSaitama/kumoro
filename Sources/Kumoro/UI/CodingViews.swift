import AppKit
import SwiftUI

/// A coding agent's mark in the notch ear, with a ring that spins while it works.
struct CodingAgentBadge: View {
    var kind: CodingAgentKind
    var working: Bool
    @State private var spin = false

    var body: some View {
        Image(systemName: kind.symbol)
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: 20, height: 20)
            .background(Circle().fill(Color.white.opacity(0.12)))
            .overlay {
                if working {
                    Circle().trim(from: 0, to: 0.3).stroke(Color.instaRed, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .rotationEffect(.degrees(spin ? 360 : 0))
                        .padding(-2)
                        .onAppear { withAnimation(.linear(duration: 1).repeatForever(autoreverses: false)) { spin = true } }
                }
            }
            .accessibilityLabel("\(kind.shortName) is working")
    }
}

/// One coding job in the peek: who, what it's doing (or how it ended), and Stop while it runs.
struct CodingJobRow: View {
    let job: CodingJob
    let app = AppState.shared

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            KumoroEye(size: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text("“\(job.request)”").lineLimit(1).foregroundStyle(.secondary)
                Text(job.state == .running ? job.activity : job.summary ?? job.activity).lineLimit(1)
                    .foregroundStyle(job.state == .failed ? Color.orange : job.state == .running ? Color.white.opacity(0.8) : Color.white)
            }
            Spacer(minLength: 4)
            if job.state == .running {
                Button("Stop") { app.cancelCodingJob(job.id) }.controlSize(.mini)
            } else {
                if job.state == .done, job.kind != .question {
                    Button { app.openCodingResult(job) } label: { Image(systemName: "eye") }
                        .buttonStyle(.plain).help("See it")
                }
                if job.canUndo {
                    Button { app.handleKumoroLink(URL(string: "kumoro://undo/\(job.id.uuidString)")!) } label: { Image(systemName: "arrow.uturn.backward") }
                        .buttonStyle(.plain).help("Undo this change")
                } else if job.canRedo {
                    Button { app.handleKumoroLink(URL(string: "kumoro://redo/\(job.id.uuidString)")!) } label: { Image(systemName: "arrow.uturn.forward") }
                        .buttonStyle(.plain).help("Put this change back")
                }
                Button { NSWorkspace.shared.open(job.folder) } label: { Image(systemName: "folder") }
                    .buttonStyle(.plain).help("Open \(job.folder.lastPathComponent)")
            }
        }
        .font(.caption)
    }
}

/// Pick the coding agent and what it may do. Used in Settings › Integrations.
struct CodingAgentPicker: View {
    @Bindable var app = AppState.shared
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(CodingAgentKind.allCases) { kind in
                let installed = CodingAgents.path(for: kind) != nil
                let chosen = app.settings.enabledCodingAgents.contains(kind)
                Button {
                    guard installed else { return }
                    // Tick as many as you use; with several on, each request asks which.
                    var on = app.settings.enabledCodingAgents
                    if chosen { on.removeAll { $0 == kind } } else { on.append(kind) }
                    app.settings.codingAgents = on
                    app.settings.codingAgent = nil
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: kind.symbol).frame(width: 22)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(kind.title).fontWeight(.medium)
                            if installed {
                                if !compact { Text(kind.blurb).font(.caption).foregroundStyle(.secondary) }
                            } else {
                                Text("Not installed — \(kind.installHint)").font(.caption.monospaced()).foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                            }
                        }
                        Spacer()
                        Image(systemName: chosen ? "checkmark.square.fill" : "square")
                            .foregroundStyle(chosen ? Color.accentColor : .secondary)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(Color.primary.opacity(chosen ? 0.1 : 0.04), in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .opacity(installed ? 1 : 0.55)
            }
            if app.settings.enabledCodingAgents.count > 1 {
                Text("Both are on: I'll ask which to use for each request, and can remember the answer per project. Say “ask Codex to…” to pick one yourself.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Toggle("Reload the page when it's done", isOn: $app.settings.codingReloadPages)
            Text("After a change, the browser tabs showing that project (your localhost page, or its HTML file) reload on their own.")
                .font(.caption).foregroundStyle(.secondary)
            if !app.settings.enabledCodingAgents.isEmpty {
                Picker("It may", selection: $app.settings.codingAgentAccess) {
                    ForEach(CodingAgentAccess.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                Text(app.settings.codingAgentAccess == .edits
                     ? "It edits files in the project. When it wants to run a command (an install, the tests, the build), it asks in Code review: Allow, Always here, or Deny — or just say it."
                     : "It runs commands in the project without asking. Serious ones (pushing, deleting broadly, deploying, sudo, writing outside the project) still ask.")
                    .font(.caption).foregroundStyle(.secondary)
                let saved = app.settings.codingAllow.values.reduce(0) { $0 + $1.count }
                if saved > 0 {
                    HStack {
                        Text("You've said “always” to \(saved) command\(saved == 1 ? "" : "s") in \(app.settings.codingAllow.count) project\(app.settings.codingAllow.count == 1 ? "" : "s").")
                            .font(.caption).foregroundStyle(.secondary)
                        Button("Forget them") { app.settings.codingAllow = [:] }.controlSize(.small)
                    }
                }
            }
        }
    }
}
