import SwiftUI

/// Which Claude model Claude Code runs for Kumoro, and the exact version it really ran.
struct KumoroClaudeModelPicker: View {
    @Bindable var session: KumoroSession

    var body: some View {
        Picker("Claude model", selection: $session.claudeChoice) {
            Section("Claude Code decides the version") {
                ForEach(KumoroSpeed.allCases) { s in
                    Text(KumoroClaudeModels.title(s, versions: session.claudeVersions)).tag(s.modelAlias)
                }
            }
            Section("Always this version") {
                ForEach(KumoroClaudeModels.exact, id: \.self) { Text(KumoroClaudeModels.name($0)).tag($0) }
            }
        }
        LabeledContent("Version") { Text(inUse).foregroundStyle(.secondary) }
    }

    private var inUse: String {
        if let id = session.resolvedModel ?? (session.claudeModel.isEmpty ? session.claudeVersions[session.speed.modelAlias] : session.claudeModel) {
            return KumoroClaudeModels.name(id)
        }
        return "Shown after your next request"
    }
}
