import SwiftUI

struct LocalRoutinesView: View {
    @Bindable var app = AppState.shared
    @State private var name = ""
    @State private var bodyText = ""

    var body: some View {
        let saved = app.settings.localRoutines ?? []
        let lines = bodyText.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        let routine = LocalRoutine(name: name.trimmingCharacters(in: .whitespaces), lines: lines)
        let key = LocalRoutine.key(name)
        Section("Local routines") {
            Text("Say “run routine” followed by its name. Kumoro checks each step before continuing. Esc stops the routine and leaves completed changes in place.")
                .font(.caption).foregroundStyle(.secondary)
            ForEach(saved) { item in
                HStack {
                    VStack(alignment: .leading) {
                        Text(item.name)
                        Text(item.lines.joined(separator: " → ")).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Run") { app.runRoutine("run routine " + item.name, voice: false) }
                        .disabled(app.routineRunning)
                    Button("Delete", role: .destructive) { app.settings.localRoutines?.removeAll { $0.id == item.id } }
                }
            }
            TextField("Routine name", text: $name, prompt: Text("Focus"))
            TextField("One step per line", text: $bodyText, prompt: Text("mute\ndark mode"), axis: .vertical)
                .lineLimit(2...12)
            Text("Use up to 12 steps. Supported commands include mute, unmute, volume 30, dark mode, light mode and select tab General in Safari. Tab selection needs Accessibility and a native tab in an open window.")
                .font(.caption).foregroundStyle(.secondary)
            if let index = lines.firstIndex(where: { LocalRoutine.Step($0) == nil }) {
                Text("Unsupported step on line \(index + 1)").foregroundStyle(.orange)
            } else if saved.contains(where: { LocalRoutine.key($0.name) == key }) {
                Text("Choose a unique name.").foregroundStyle(.orange)
            }
            Button("Save routine") {
                app.settings.localRoutines = saved + [routine]
                name = ""
                bodyText = ""
            }
            .disabled(key.isEmpty || routine.steps == nil || saved.contains { LocalRoutine.key($0.name) == key })
        }
    }
}
