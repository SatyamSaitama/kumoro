import AppKit
import Foundation
import UserNotifications

/// A question the notch puts to you while it works: "Run `npm install`?" with buttons, or a short question from the coding
/// agent. Answer by clicking, by saying "yes" / "always" / "no", or by typing.
struct NotchQuestion: Identifiable, Equatable {
    struct Option: Equatable, Identifiable {
        enum Style { case primary, plain, destructive }
        var id: String
        var label: String
        var style: Style = .plain
    }
    let id = UUID()
    var jobID: UUID?
    var title: String
    /// The command or file, shown in code type.
    var detail = ""
    /// Shown in orange when what it wants is serious.
    var warning: String?
    var options: [Option]
    /// Anything said or typed that matches no button is taken as the answer (for open questions).
    var freeText = false

    /// An approval: a yes/no to something the agent wants to do.
    var isApproval: Bool { options.contains { $0.id == "allow" } && options.contains { $0.id == "deny" } }
}

extension AppState {
    /// Puts `q` in the notch and waits. Returns the option's id, the free-text answer, or nil when nobody answered in time
    /// (or the job was stopped).
    func askUser(_ q: NotchQuestion, timeout: TimeInterval = 180) async -> String? {
        await withCheckedContinuation { (cont: CheckedContinuation<String?, Never>) in
            questionWaiters[q.id] = cont
            if pendingQuestion == nil { present(q) } else { questionQueue.append(q) }
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in self?.answerQuestion(q.id, nil) }
        }
    }

    private func present(_ q: NotchQuestion) {
        pendingQuestion = q
        record("question.asked", q.isApproval ? "approval" : "ask")
        glanceUntil = Date().addingTimeInterval(2)
        if !isQuiet { UISound.message.play() }
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        Router.shared.showNotchMessage()
        // Away from the screen: a notification too, so it doesn't just sit there.
        if Self.canNotify, !persistenceDisabled, !NSApp.isActive {
            let content = UNMutableNotificationContent()
            content.title = "Kumoro needs your OK"
            content.body = q.detail.isEmpty ? q.title : "\(q.title) \(q.detail.prefix(120))"
            content.sound = .default
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "question.\(q.id)", content: content, trigger: nil))
        }
    }

    /// `answer` nil = no answer (timed out or cancelled). Ignored if it was already answered.
    func answerQuestion(_ id: UUID, _ answer: String?) {
        guard let cont = questionWaiters.removeValue(forKey: id) else { return }
        questionQueue.removeAll { $0.id == id }
        cont.resume(returning: answer)
        record("question.answered", answer == nil ? "none" : "yes")
        guard pendingQuestion?.id == id else { return }
        pendingQuestion = nil
        if let next = questionQueue.first { questionQueue.removeFirst(); present(next) } else { Router.shared.tuckNotchMessage() }
    }

    /// The mode menu on an approval card: applies to this job at once and to later ones. Switching to "run freely" also lets
    /// the command in front of you through, unless it is a serious one.
    func setCodingAccess(_ access: CodingAgentAccess, answering q: NotchQuestion) {
        settings.codingAgentAccess = access
        record("question.mode", access.rawValue)
        if access == .editsAndCommands, q.warning == nil, q.options.contains(where: { $0.id == "allow" }) { answerQuestion(q.id, "allow") }
    }

    /// A job was stopped or ended: its questions go away.
    func dismissQuestions(forJob id: UUID) {
        let ids = ([pendingQuestion].compactMap { $0 } + questionQueue).filter { $0.jobID == id }.map(\.id)
        for q in ids { answerQuestion(q, nil) }
    }

    /// What you said or typed, as an answer to the question in the notch. True when it was one (and so isn't a new request).
    @discardableResult
    func answerPendingQuestion(byText text: String) -> Bool {
        guard let q = pendingQuestion else { return false }
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return false }
        if q.isApproval {
            // A short yes / always / no only: a longer sentence is a new request, not an answer.
            guard clean.split(separator: " ").count <= 4, let c = CodingApprovals.choice(from: clean) else { return false }
            let wanted = c == .always ? (q.options.contains { $0.id == "always" } ? "always" : "allow") : c == .allow ? "allow" : "deny"
            answerQuestion(q.id, wanted)
            return true
        }
        let t = clean.lowercased()
        if let o = q.options.first(where: { $0.label.lowercased() == t || t.contains($0.label.lowercased()) }) { answerQuestion(q.id, o.id); return true }
        if q.freeText { answerQuestion(q.id, clean); return true }
        return false
    }
}
