import AppKit
import SwiftUI

// MARK: - Markdown rendering

struct MarkdownText: View {
    let text: String

    private enum Kind { case prose, code, table }
    private struct Block: Identifiable { let id: Int; let kind: Kind; let text: String }

    private var blocks: [Block] {
        var out: [Block] = []
        for (i, part) in text.components(separatedBy: "```").enumerated() {
            if i % 2 == 1 {
                var lines = part.components(separatedBy: "\n")
                if let first = lines.first, !first.contains(" "), first.count < 20 { lines.removeFirst() }  // language tag
                out.append(Block(id: out.count, kind: .code, text: lines.joined(separator: "\n").trimmingCharacters(in: .newlines)))
                continue
            }
            // Split prose into runs of table lines ("| a | b |") and other text.
            var run: [String] = []
            var runIsTable = false
            func flush() {
                let t = run.joined(separator: "\n").trimmingCharacters(in: .newlines)
                if !t.isEmpty { out.append(Block(id: out.count, kind: runIsTable ? .table : .prose, text: t)) }
                run = []
            }
            for line in part.components(separatedBy: "\n") {
                let isTable = line.trimmingCharacters(in: .whitespaces).hasPrefix("|")
                if isTable != runIsTable { flush(); runIsTable = isTable }
                run.append(line)
            }
            flush()
        }
        return out
    }

    private static func cells(_ line: String) -> [String] {
        var t = line.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("|") { t.removeFirst() }
        if t.hasSuffix("|") { t.removeLast() }
        return t.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "<br>", with: "\n") }
    }

    private func table(_ text: String) -> some View {
        let rows = text.components(separatedBy: "\n").map(Self.cells)
            .filter { !$0.allSatisfy { $0.allSatisfy { "-: ".contains($0) } } }  // drop the |---| separator
        let width = rows.map(\.count).max() ?? 0
        return VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(rows.enumerated()), id: \.offset) { r, row in
                HStack(alignment: .top, spacing: 14) {
                    ForEach(0..<width, id: \.self) { c in
                        Text(Self.attributed(c < row.count ? row[c] : ""))
                            .fontWeight(r == 0 ? .semibold : .regular)
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if r == 0 { Divider() }
            }
        }
        .padding(10)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(blocks) { b in
                if b.kind == .table {
                    table(b.text)
                } else if b.kind == .code {
                    ScrollView(.horizontal, showsIndicators: false) {
                        Text(b.text).font(.system(.callout, design: .monospaced)).padding(10)
                    }
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                } else {
                    Text(Self.attributed(b.text))
                }
            }
        }
        .textSelection(.enabled)
    }

    static func attributed(_ s: String) -> AttributedString {
        let lines = s.components(separatedBy: "\n").map { line -> String in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("#") {
                return "**" + trimmed.drop(while: { $0 == "#" }).trimmingCharacters(in: .whitespaces) + "**"
            }
            if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                let indent = String(line.prefix(while: { $0 == " " }))
                return indent + "• " + trimmed.dropFirst(2)
            }
            return line
        }
        let joined = lines.joined(separator: "\n")
        return (try? AttributedString(markdown: joined, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(joined)
    }
}

// MARK: - Badges

struct RouteBadge: View {
    let route: RouteRecord
    @State private var showDetail = false

    var body: some View {
        Button { showDetail.toggle() } label: {
            HStack(spacing: 4) {
                Image(systemName: route.kind.symbol)
                Text(route.model.isEmpty ? route.kind.title : route.model).lineLimit(1)
                Text("·")
                Image(systemName: route.isLocal ? "laptopcomputer" : "network")
                Text(route.isLocal ? "Local" : "External: \(route.endpointHost)")
            }
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(route.isLocal ? Color.secondary.opacity(0.12) : Color.orange.opacity(0.2), in: Capsule())
        }
        .buttonStyle(.plain)
        .help("Why this route?")
        .accessibilityLabel("Route: \(route.kind.title), model \(route.model), \(route.isLocal ? "processed locally" : "sent to external provider \(route.endpointHost)"). Show why.")
        .popover(isPresented: $showDetail, arrowEdge: .bottom) { RouteDetail(route: route).padding().frame(width: 360) }
    }
}

struct RouteDetail: View {
    let route: RouteRecord
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Why this route?").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                GridRow { Text("Route").foregroundStyle(.secondary); Label(route.kind.title, systemImage: route.kind.symbol) }
                if let w = route.workerName { GridRow { Text("Worker").foregroundStyle(.secondary); Text(w) } }
                GridRow { Text("Decided by").foregroundStyle(.secondary); Text(route.decidedBy.capitalized) }
                GridRow { Text("Model").foregroundStyle(.secondary); Text(route.model.isEmpty ? "—" : route.model).textSelection(.enabled) }
                GridRow { Text("Provider").foregroundStyle(.secondary); Text("\(route.providerName) (\(route.endpointHost))") }
                GridRow {
                    Text("Left this Mac?").foregroundStyle(.secondary)
                    Text(route.isLocal ? "No — local endpoint" : "Yes — sent to \(route.endpointHost)")
                        .foregroundStyle(route.isLocal ? Color.primary : Color.orange)
                }
            }
            .font(.callout)
            Text(route.reason).font(.callout).fixedSize(horizontal: false, vertical: true)
            if !route.contextSources.isEmpty {
                Divider()
                Text("Context included").font(.subheadline.weight(.semibold))
                ForEach(route.contextSources, id: \.self) { s in
                    Label(s, systemImage: "doc.text").font(.caption).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

struct VoiceStatusView: View {
    let state: VoiceState
    let app = AppState.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: state.symbol)
                .symbolEffect(.variableColor.iterative, isActive: (state == .listening || state == .speaking) && !reduceMotion)
                .foregroundStyle(state == .listening ? .red : (state == .error ? .orange : .accentColor))
            Text(state.rawValue).font(.callout.weight(.semibold))
            if state == .listening {
                Text(app.speech.liveTranscript.isEmpty ? "Recording — release to stop" : app.speech.liveTranscript)
                    .font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
            } else if state == .error, let e = app.speech.lastError {
                Text(e).font(.callout).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer()
            switch state {
            case .listening:
                Button("Stop") { app.speech.endListening() }
                Button("Cancel") { app.speech.cancelListening() }
            case .speaking:
                Button("Pause") { app.speech.pauseSpeaking() }
                Button("Stop") { app.speech.stopSpeaking() }.keyboardShortcut(".", modifiers: .command)
            case .paused:
                Button("Resume") { app.speech.resumeSpeaking() }
                Button("Stop") { app.speech.stopSpeaking() }
            case .thinking:
                Button("Stop") { app.stopCurrent() }
            case .error:
                Button("Dismiss") { app.speech.clearError() }
            default: EmptyView()
            }
        }
        .controlSize(.small)
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Voice: \(state.rawValue)")
    }
}

// MARK: - Attachments

struct AttachmentChip: View {
    let attachment: ContextAttachment
    var onRemove: (() -> Void)?
    @State private var preview = false

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: attachment.symbol)
            Text(attachment.label).lineLimit(1).frame(maxWidth: 220, alignment: .leading)
            if onRemove != nil {
                Text("not sent").font(.caption2).foregroundStyle(.secondary)
                Button { preview.toggle() } label: { Image(systemName: "eye") }
                    .buttonStyle(.plain).help("Review what will be sent")
                    .accessibilityLabel("Review \(attachment.label)")
                    .popover(isPresented: $preview) { AttachmentPreview(id: attachment.id) }
                Button { onRemove?() } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).help("Remove before sending")
                    .accessibilityLabel("Remove \(attachment.label)")
            } else if !attachment.hasContent {
                Text("discarded after use").font(.caption2).foregroundStyle(.secondary)
            }
        }
        .font(.caption)
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(Color.secondary.opacity(0.12), in: Capsule())
    }
}

struct AttachmentPreview: View {
    let id: UUID
    @Bindable var app = AppState.shared

    var body: some View {
        if let i = app.draftAttachments.firstIndex(where: { $0.id == id }) {
            let a = app.draftAttachments[i]
            VStack(alignment: .leading, spacing: 10) {
                Text(a.label).font(.headline)
                if let png = a.imagePNG, let img = NSImage(data: png) {
                    Image(nsImage: img).resizable().scaledToFit().frame(maxHeight: 220)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .accessibilityLabel("Captured image")
                    Toggle("Send image (vision models only)", isOn: $app.draftAttachments[i].includeImage)
                    Text(visionNote).font(.caption).foregroundStyle(.secondary)
                }
                Text("Recognized text (\(a.text.count) characters)").font(.subheadline.weight(.semibold))
                ScrollView {
                    Text(a.text.isEmpty ? "No text recognized." : a.text).font(.caption.monospaced())
                        .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                }
                .frame(height: 140)
                Text("Kept in memory only and discarded after use. Screen text is treated as untrusted content.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button("Remove", role: .destructive) { app.draftAttachments.remove(at: i) }
                }
            }
            .padding()
            .frame(width: 400)
        }
    }

    private var visionNote: String {
        guard let t = app.settings.quickTarget, let info = app.modelInfo(t) else { return "Vision support of the current model is unknown; recognized text is always sent." }
        return info.supportsVision == true ? "\(t.model) can read images." : "\(t.model) can’t read images, so only the recognized text is sent."
    }
}

// MARK: - Messages

struct MessageRow: View {
    let message: Message
    let conversationID: UUID
    var compact = false
    let app = AppState.shared
    @State private var hovering = false
    @State private var copied = false

    private func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(message.text, forType: .string)
        copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
    }

    var body: some View {
        do {
            VStack(alignment: .leading, spacing: 6) {
                header
                if message.text.isEmpty && message.status == .streaming {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text(message.isReasoning ? (message.error ?? "Reasoning…") : "Thinking…").foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                } else if !message.text.isEmpty {
                    MarkdownText(text: message.text)
                        .font(compact ? .callout : .body)
                        .lineLimit(compact ? 12 : nil)
                }
                if !message.attachments.isEmpty {
                    FlowRow { ForEach(message.attachments) { AttachmentChip(attachment: $0) } }
                }
                statusFooter
            }
            .padding(compact ? 8 : 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(background, in: RoundedRectangle(cornerRadius: 10))
            .onHover { hovering = $0 }
            // "Undo" / "Redo" links in a coding reply are kumoro:// links; everything else opens normally.
            .environment(\.openURL, OpenURLAction { url in app.handleKumoroLink(url) ? .handled : .systemAction })
            // Click a message, then ⌘C copies all of it.
            .focusable(!message.text.isEmpty)
            .onCopyCommand { copy(); return [NSItemProvider(object: message.text as NSString)] }
            .accessibilityElement(children: .contain)
            .accessibilityAction(named: "Copy") { copy() }
        }
    }

    private var background: Color {
        switch message.role {
        case .user: Color.accentColor.opacity(0.10)
        case .worker: Color.purple.opacity(0.08)
        default: Color.secondary.opacity(0.06)
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: icon).foregroundStyle(message.role == .user ? Color.accentColor : .secondary)
            Text(message.authorName).font(.caption.weight(.semibold))
            if message.role == .worker { Text("worker").font(.caption2).foregroundStyle(.secondary) }
            if let r = message.route { RouteBadge(route: r) }
            Spacer()
            if (hovering || copied) && !message.text.isEmpty && message.status != .streaming {
                Button { copy() } label: {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc").foregroundStyle(copied ? Color.green : .primary)
                        .contentTransition(.symbolEffect(.replace))
                }.buttonStyle(.plain).help("Copy (⌘C)").accessibilityLabel(copied ? "Copied" : "Copy message")
                if message.role != .user {
                    Button { app.speech.speak(AppState.speakable(message.text), voiceIdentifier: app.settings.voiceIdentifier) } label: {
                        Image(systemName: "speaker.wave.2")
                    }.buttonStyle(.plain).help("Read aloud").accessibilityLabel("Read message aloud")
                }
            }
            if message.status == .streaming {
                Button("Stop") { app.stop(message.id) }.controlSize(.small).accessibilityLabel("Stop generating")
            }
            if !compact {
                Text(message.createdAt, style: .time).font(.caption2).foregroundStyle(.tertiary)
            }
        }
    }

    private var icon: String {
        switch message.role {
        case .user: "person.crop.circle"
        case .coordinator: "circle.hexagongrid"
        case .worker: "person.2"
        case .notice: "info.circle"
        }
    }

    @ViewBuilder private var statusFooter: some View {
        switch message.status {
        case .cancelled:
            Label(message.error ?? "Stopped.", systemImage: "stop.circle").font(.caption).foregroundStyle(.secondary)
        case .failed:
            VStack(alignment: .leading, spacing: 6) {
                Label(message.error ?? "Failed.", systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                if message.role == .coordinator {
                    HStack {
                        Button("Retry") { app.retry(convID: conversationID, msgID: message.id) }
                        let alts = app.allTargets.filter { $0.model != message.route?.model }
                        if !alts.isEmpty {
                            Menu("Use another model") {
                                ForEach(alts, id: \.self) { t in
                                    Button(app.label(t)) { app.retry(convID: conversationID, msgID: message.id, with: t) }
                                }
                            }
                            .fixedSize()
                        }
                    }
                    .controlSize(.small)
                }
            }
        default:
            EmptyView()
        }
    }
}

/// Simple wrapping row layout.
struct FlowRow: Layout {
    var spacing: CGFloat = 6
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 400
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, maxX: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > width { x = 0; y += rowH + spacing; rowH = 0 }
            x += size.width + spacing
            maxX = max(maxX, x)
            rowH = max(rowH, size.height)
        }
        return CGSize(width: min(maxX, width), height: y + rowH)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowH: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX { x = bounds.minX; y += rowH + spacing; rowH = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowH = max(rowH, size.height)
        }
    }
}


// MARK: - Tool steps and actions

