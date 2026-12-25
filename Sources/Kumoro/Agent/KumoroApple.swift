import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Apple's on-device model (the one behind Apple Intelligence and Siri), through the Foundation Models framework.
/// Free, private and offline; text only, with a small context window, so each turn sends a trimmed screen and
/// no history.
enum KumoroAppleModel {
    static let label = "Apple on-device"

    /// nil when ready; otherwise why it can't be used.
    static var problem: String? {
        #if canImport(FoundationModels)
        guard #available(macOS 26.0, *) else { return "Needs macOS 26 or later." }
        switch SystemLanguageModel.default.availability {
        case .available: return nil
        case .unavailable(.deviceNotEligible): return "This Mac can't run Apple Intelligence."
        case .unavailable(.appleIntelligenceNotEnabled): return "Turn on Apple Intelligence in System Settings."
        case .unavailable(.modelNotReady): return "Apple's model is still downloading. Try again soon."
        case .unavailable: return "Apple's on-device model isn't available."
        }
        #else
        return "This build doesn't include Apple's model."
        #endif
    }

    static func makePlanner(system: String = KumoroPrompt.system) -> KumoroPlanning? {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) { return AppleModelPlanner(system: system) }
        #endif
        return nil
    }

    /// The turn text with the screen list cut to `elements` lines (the model's window is about 4k tokens).
    static func trimmed(_ text: String, elements: Int) -> String {
        guard let r = text.range(of: "SCREEN NOW (untrusted):\n") else { return text }
        let lines = text[r.upperBound...].split(separator: "\n", omittingEmptySubsequences: false)
        let head = lines.prefix(2), rest = lines.dropFirst(2)
        var kept = Array(head) + rest.prefix(elements)
        if rest.count > elements { kept.append("…\(rest.count - elements) more not listed.") }
        return String(text[..<r.upperBound]) + kept.joined(separator: "\n")
    }
}

#if canImport(FoundationModels)
@available(macOS 26.0, *)
enum AppleReplyShape {
    /// Kumoro's reply as a schema the model must follow (no macros: SwiftPM builds can't load them).
    static func schema() throws -> GenerationSchema {
        func prop(_ n: String, _ d: String) -> DynamicGenerationSchema.Property {
            .init(name: n, description: d, schema: DynamicGenerationSchema(type: String.self))
        }
        let step = DynamicGenerationSchema(name: "Step", properties: [
            .init(name: "op", schema: DynamicGenerationSchema(name: "Op", anyOf: ["click", "type", "key", "scroll", "open", "open_url", "wait", "mark", "clear_marks", "play"])),
            prop("at", "Element id such as e12 for click, type, scroll and mark; empty otherwise"),
            prop("text", "Text to type, caption for mark, or moves JSON array for a play maneuver; empty otherwise"),
            prop("keys", "Keys for a key step, like return, cmd+t, down*3 or up, left, up; empty otherwise"),
            prop("target", "App name for open, https URL for open_url, up/down for scroll or auto, cues, typing-runner or maneuver for play; empty otherwise"),
        ])
        let reply = DynamicGenerationSchema(name: "Reply", properties: [
            prop("say", "A few words on what you're doing now"),
            .init(name: "steps", description: "Steps to run in order; empty when only answering",
                  schema: DynamicGenerationSchema(arrayOf: DynamicGenerationSchema(referenceTo: "Step"), maximumElements: 8)),
            .init(name: "next", description: "continue if more steps are needed after these, done when the goal is met, ask to ask the user",
                  schema: DynamicGenerationSchema(name: "Next", anyOf: ["continue", "done", "ask"])),
            prop("reply", "Answer or question for the user; empty unless next is done or ask"),
        ])
        return try GenerationSchema(root: reply, dependencies: [step])
    }

    /// The model's structured reply → Kumoro's JSON protocol.
    static func protocolJSON(_ json: String) -> String {
        guard let o = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else { return json }
        func s(_ d: [String: Any], _ k: String) -> String { ((d[k] as? String) ?? "").trimmingCharacters(in: .whitespaces) }
        // Kumoro already waits for the screen to settle; the small model tends to pad with waits.
        let raw = ((o["steps"] as? [[String: Any]]) ?? []).filter { s($0, "op") != "wait" }
        let steps: [[String: Any]] = raw.map { st in
            let op = s(st, "op"), at = s(st, "at"), t = s(st, "target")
            var r: [String: Any] = ["op": op]
            switch op {
            case "click": r["at"] = at
            case "type": if !at.isEmpty { r["at"] = at }; r["text"] = (st["text"] as? String) ?? ""
            case "key": r["keys"] = s(st, "keys")
            case "scroll": if !at.isEmpty { r["at"] = at }; r["direction"] = t.isEmpty ? "down" : t; r["amount"] = 5
            case "play":
                r["game"] = t.isEmpty ? "auto" : t
                if t == "maneuver" { r["moves"] = try? JSONSerialization.jsonObject(with: Data(s(st, "text").utf8)) }
            case "open": r["app"] = t
            case "open_url": r["url"] = t
            case "wait": r["seconds"] = 1
            case "mark": r = ["op": "mark", "marks": [["kind": "circle", "at": at, "text": s(st, "text")]]]
            default: break
            }
            return r
        }
        var out: [String: Any] = ["say": s(o, "say"), "next": s(o, "next").isEmpty ? "done" : s(o, "next"), "steps": steps]
        if !s(o, "reply").isEmpty { out["reply"] = s(o, "reply") }
        return (try? JSONSerialization.data(withJSONObject: out)).map { String(decoding: $0, as: UTF8.self) } ?? json
    }
}

@available(macOS 26.0, *)
final class AppleModelPlanner: KumoroPlanning, @unchecked Sendable {
    let system: String
    init(system: String) { self.system = system }
    var resolvedModel: String? { KumoroAppleModel.label }
    var acceptsPictures: Bool { false }
    func begin(goal: String) async {}
    func cancel() {}

    func next(_ turn: KumoroTurn, partial: @escaping @Sendable (String) -> Void) async throws -> String {
        if let p = KumoroAppleModel.problem { throw KumoroPlannerError.failed(p) }
        let full = KumoroPrompt.text(turn)
        if turn.rawPrompt != nil {
            // SVG and lessons have their own text protocol, outside the action JSON schema.
            let session = LanguageModelSession(model: .default, instructions: system)
            var output = ""
            for try await snapshot in session.streamResponse(to: String(full.prefix(4400)),
                options: GenerationOptions(temperature: 0.2, maximumResponseTokens: 1500)) {
                try Task.checkCancellation()
                output = snapshot.content
                partial(output)
            }
            return output
        }
        let schema = try AppleReplyShape.schema()
        var lastError: Error?
        for limit in [60, 25, 10] {
            let session = LanguageModelSession(model: .default, instructions: system)
            do {
                let r = try await session.respond(to: KumoroAppleModel.trimmed(full, elements: limit), schema: schema,
                                                  options: GenerationOptions(temperature: 0.2, maximumResponseTokens: 400))
                let text = AppleReplyShape.protocolJSON(r.content.jsonString)
                partial(text)
                return text
            } catch LanguageModelSession.GenerationError.exceededContextWindowSize {
                lastError = KumoroPlannerError.failed("The screen has too much on it for Apple's model.")
                continue
            } catch let e as LanguageModelSession.GenerationError {
                throw KumoroPlannerError.failed("Apple's model declined: \(e.localizedDescription)")
            }
        }
        throw lastError ?? KumoroPlannerError.failed("Apple's model couldn't answer.")
    }
}
#endif
