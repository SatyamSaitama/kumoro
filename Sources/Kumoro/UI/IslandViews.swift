import SwiftUI

/// Instagram's red notification color.
extension Color {
    static let instaRed = Color(red: 1, green: 0.19, blue: 0.25)
}

/// The notch's "you have something new" badge: a red Instagram-style pill with an icon and a count. It bounces
/// when the count goes up.
struct InstaBadge: View {
    var count: Int
    var symbol = "bubble.left.fill"
    var small = false

    var body: some View {
        HStack(spacing: small ? 2 : 3) {
            Image(systemName: symbol).font(.system(size: small ? 7 : 9, weight: .bold))
            Text(count > 99 ? "99+" : "\(count)").font(.system(size: small ? 9 : 11, weight: .bold)).monospacedDigit()
                .contentTransition(.numericText(value: Double(count)))
        }
        .foregroundStyle(.white)
        .lineLimit(1).fixedSize()
        .padding(.horizontal, small ? 5 : 7).padding(.vertical, small ? 1 : 2)
        .background(Color.instaRed, in: Capsule())
        .keyframeAnimator(initialValue: 1.0, trigger: count) { view, scale in
            view.scaleEffect(scale)
        } keyframes: { _ in
            SpringKeyframe(1.35, duration: 0.14, spring: .snappy)
            SpringKeyframe(0.92, duration: 0.12)
            SpringKeyframe(1.0, duration: 0.25, spring: .bouncy)
        }
        .animation(.snappy, value: count)
        .transition(.scale(scale: 0.4).combined(with: .opacity))
    }
}

/// What pops out of the notch when something finishes: a red message bubble whose tail points up at the camera.
/// It springs out of the island (scale and drop with a little overshoot), its icon bounces, and it shows how many
/// more are waiting.
struct NotchMessageView: View {
    var message: NotchMessage?
    var more = 0
    @State private var popped: Bool

    init(message: NotchMessage?, more: Int = 0, popped: Bool = false) {
        self.message = message
        self.more = more
        _popped = State(initialValue: popped)   // previews: already out
    }

    var body: some View {
        if let m = message {
            HStack(spacing: 10) {
                face(m)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 4) {
                        Text(m.from).font(.caption.weight(.bold)).lineLimit(1)
                        Image(systemName: m.kind == .failed ? "exclamationmark.circle.fill" : m.kind == .needsYou ? "hand.raised.fill" : "checkmark.circle.fill")
                            .font(.caption2)
                        Spacer(minLength: 4)
                        if more > 0 { Text("+\(more) more").font(.caption2.weight(.semibold)).opacity(0.85) }
                        Text("now").font(.caption2).opacity(0.7)
                    }
                    Text(m.text).font(.caption).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(MessageBubble().fill(color(m)).shadow(color: color(m).opacity(0.45), radius: popped ? 10 : 0, y: 2))
            .scaleEffect(popped ? 1 : 0.3, anchor: .top)
            .offset(y: popped ? 0 : -18)
            .opacity(popped ? 1 : 0)
            .padding(.horizontal, 12).padding(.top, 6).padding(.bottom, 8)
            .onAppear { guard !popped else { return }; withAnimation(.spring(response: 0.42, dampingFraction: 0.58).delay(0.06)) { popped = true } }
            .onChange(of: m.id) { popped = false; withAnimation(.spring(response: 0.42, dampingFraction: 0.58)) { popped = true } }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(m.from): \(m.text)")
            .accessibilityAddTraits(.isButton)
            .help("Click to open · scroll up to dismiss")
        }
    }

    private func color(_ m: NotchMessage) -> Color { m.kind == .failed ? .orange : .instaRed }

    @ViewBuilder private func face(_ m: NotchMessage) -> some View {
        Group {
            if m.eye {
                KumoroEye(size: 18)
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(Color.black.opacity(0.35)))
            } else {
                Image(systemName: m.symbol)
                    .font(.system(size: 13, weight: .bold))
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(Color.white.opacity(0.22)))
            }
        }
        .overlay(Circle().stroke(Color.white.opacity(0.9), lineWidth: 1.5))
        .symbolEffect(.bounce, value: popped)
    }
}

/// A rounded rectangle with a small tail at the top middle, like Instagram's activity bubble.
struct MessageBubble: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path(roundedRect: rect, cornerRadius: 14)
        let tail: CGFloat = 6
        p.move(to: CGPoint(x: rect.midX - tail, y: rect.minY + 0.5))
        p.addLine(to: CGPoint(x: rect.midX, y: rect.minY - tail))
        p.addLine(to: CGPoint(x: rect.midX + tail, y: rect.minY + 0.5))
        p.closeSubpath()
        return p
    }
}

/// The question that drops out of the notch: what it wants to do, in plain words, and the buttons to answer.
struct NotchQuestionView: View {
    let question: NotchQuestion
    var answer: (String) -> Void
    /// For approvals: how freely the agent may run commands, switchable right here like Claude's mode menu.
    var mode: CodingAgentAccess? = nil
    var setMode: ((CodingAgentAccess) -> Void)? = nil
    @State private var popped = false

    var body: some View {
        let risky = question.warning != nil
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                KumoroEye(size: 18)
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(Color.black.opacity(0.35)))
                Text(question.title).font(.caption.weight(.bold)).lineLimit(2)
                Spacer(minLength: 4)
            }
            if !question.detail.isEmpty {
                Text(question.detail)
                    .font(.system(size: 11, design: .monospaced)).lineLimit(2).truncationMode(.middle)
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.black.opacity(0.28), in: RoundedRectangle(cornerRadius: 7))
            }
            if let w = question.warning {
                Label(w, systemImage: "exclamationmark.triangle.fill").font(.caption2.weight(.semibold)).foregroundStyle(.yellow).lineLimit(2)
            }
            HStack(spacing: 6) {
                ForEach(question.options) { o in
                    Button { answer(o.id) } label: {
                        Text(o.label).font(.caption.weight(.semibold)).padding(.horizontal, 10).padding(.vertical, 4)
                            .background(fill(o.style), in: Capsule())
                            .foregroundStyle(o.style == .primary ? (risky ? Color.orange : Color.instaRed) : .white)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(o.label)
                }
                Spacer(minLength: 0)
                if question.isApproval, let mode, let setMode {
                    Menu {
                        ForEach(CodingAgentAccess.allCases) { m in
                            Button { setMode(m) } label: {
                                Label(m.menuTitle, systemImage: m == mode ? "checkmark" : m.icon)
                            }
                        }
                    } label: {
                        Label(mode.shortTitle, systemImage: mode.icon).font(.system(size: 10, weight: .semibold))
                            .padding(.horizontal, 7).padding(.vertical, 4)
                            .background(Color.black.opacity(0.28), in: Capsule())
                    }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.visible).fixedSize()
                    .help("Permission mode. You can also just say yes, always or no.")
                } else {
                    Text("or just say it").font(.system(size: 9)).opacity(0.65)
                }
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(MessageBubble().fill(risky ? Color.orange : Color.instaRed).shadow(color: (risky ? Color.orange : Color.instaRed).opacity(0.45), radius: popped ? 10 : 0, y: 2))
        .scaleEffect(popped ? 1 : 0.3, anchor: .top)
        .opacity(popped ? 1 : 0)
        .padding(.horizontal, 12).padding(.top, 6).padding(.bottom, 8)
        .onAppear { withAnimation(.spring(response: 0.42, dampingFraction: 0.6)) { popped = true } }
        .onChange(of: question.id) { popped = false; withAnimation(.spring(response: 0.42, dampingFraction: 0.6)) { popped = true } }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(question.title) \(question.detail)")
    }

    private func fill(_ s: NotchQuestion.Option.Style) -> Color {
        switch s {
        case .primary: .white
        case .plain: Color.white.opacity(0.22)
        case .destructive: Color.black.opacity(0.32)
        }
    }
}
