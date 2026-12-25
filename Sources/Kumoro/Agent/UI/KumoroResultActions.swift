import AppKit
import SwiftUI

struct KumoroResultActions: View {
    @Bindable var session: KumoroSession
    @State private var selected: UUID?
    @State private var value = ""
    @State private var edits: [String: String] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if session.hasScreenshot {
                HStack {
                    Button("Save PNG…") { session.saveScreenshot(copy: false) }
                    Button("Save & copy…") { session.saveScreenshot(copy: true) }
                    if session.receiptDraft == nil {
                        Button(session.readingReceipt ? "Reading…" : "Review receipt") {
                            edits = [:]
                            Task { await session.reviewReceipt() }
                        }.disabled(session.readingReceipt)
                    }
                    if let url = session.savedScreenshot {
                        Button("Reveal") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    }
                }
            }
            if let draft = session.receiptDraft {
                HStack {
                    Text("Receipt · review each value").font(.headline)
                    Spacer()
                    Button("Close") { edits = [:]; session.closeReceipt() }
                }
                Text(draft.fields.isEmpty ? "No uniquely labeled fields found." :
                     draft.totalsValid() ? "Source totals match" : "Check totals and currency before entering.")
                ScrollView {
                    ForEach(draft.fields, id: \.id) { field in
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(field.id.capitalized) · \(field.rawText)" + (field.ambiguous ? " · Check date order" : ""))
                                .lineLimit(2)
                            if field.filledInDraft || field.skippedByUser {
                                Label(field.filledInDraft ? "Verified" : "Skipped",
                                      systemImage: field.filledInDraft ? "checkmark.circle" : "minus.circle")
                            } else {
                                HStack {
                                    TextField(field.id, text: Binding(get: { edits[field.id] ?? field.rawText },
                                                                     set: { edits[field.id] = $0 }))
                                    Button("Review edit") { session.enterReceiptField(field.id, value: edits[field.id] ?? field.rawText) }
                                    Button("Skip") { session.skipReceiptField(field.id) }
                                }
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                }.frame(height: min(200, CGFloat(draft.fields.count) * 60))
            }
            if !session.marks.isEmpty {
                Menu("Annotations") {
                    ForEach(session.marks) { mark in
                        Menu(mark.text ?? "Mark") {
                            Button("Move left") { session.moveMark(mark.id, dx: -20, dy: 0) }
                            Button("Move right") { session.moveMark(mark.id, dx: 20, dy: 0) }
                            Button("Move up") { session.moveMark(mark.id, dx: 0, dy: -20) }
                            Button("Move down") { session.moveMark(mark.id, dx: 0, dy: 20) }
                            Button("Erase") { session.eraseMark(mark.id) }
                        }
                    }
                    Button("Clear all") { session.clearMarks() }
                }.fixedSize()
            }
            if let field = session.routineOffer {
                Button("Save “Set \(field)” for this session") { session.saveFieldRoutine() }
            }
            if !session.routines.routines.isEmpty {
                Menu("Saved field edits") {
                    ForEach(session.routines.routines) { item in
                        Button("Set \(item.name)…") { selected = item.id; value = "" }
                    }
                }.fixedSize()
                if let item = session.routines.routines.first(where: { $0.id == selected }) {
                    TextField("New value for \(item.name)", text: $value)
                    Text("Set \(item.name) to \(value) without submitting").lineLimit(2)
                    HStack {
                        Button("Review") {
                            session.runRoutine(item, value: value)
                            selected = nil
                            value = ""
                        }.disabled(value.isEmpty)
                        Button("Cancel") { selected = nil; value = "" }
                        Button("Delete", role: .destructive) { session.removeRoutine(item.id); value = "" }
                    }
                }
            }
        }
        .controlSize(.small)
    }
}
