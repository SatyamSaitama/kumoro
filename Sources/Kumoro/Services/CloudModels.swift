import Foundation

/// What hosted (non-local) chat APIs need that local runtimes don't. LM Studio and Ollama report a model's type and
/// accept extra knobs (`reasoning_effort: "none"`, `repeat_penalty`); hosted APIs report neither and reject unknown
/// or unsupported parameters with a 400. Local providers never go through here.
enum CloudModels {
    /// Hosted catalogs list image, audio, embedding and moderation models too — and some the chat API refuses
    /// (Responses-only “-pro” and codex models, deprecated previews). The pickers want models that really chat here.
    /// Rules from probing OpenAI's list (Sep 2026); anything that still fails is remembered by `markUnsupported`.
    static func isChat(_ id: String) -> Bool {
        let s = id.lowercased()
        guard !unsupported.contains(s) else { return false }
        let family = ["gpt-", "chatgpt-", "chat-latest", "o1", "o3", "o4", "claude-"].contains { s.hasPrefix($0) }
        let notChat = ["embed", "whisper", "tts", "dall-e", "image", "audio", "realtime", "transcribe", "moderation",
                       "instruct", "davinci", "babbage", "sora",
                       // Answer only on OpenAI's Responses API, or deprecated though still listed:
                       "-pro", "codex", "deep-research", "computer-use", "search-preview", "-chat-latest", "gpt-live"].contains { s.contains($0) }
        return family && !notChat
    }

    /// Models a provider refused as not usable here (“only supported in v1/responses”, “deprecated”, “not a chat
    /// model”): hidden from the pickers from then on. Kept across launches.
    nonisolated(unsafe) private static var unsupportedCache: Set<String>?
    static var unsupported: Set<String> {
        if let c = unsupportedCache { return c }
        let c = Set(UserDefaults.standard.stringArray(forKey: "cloud.unsupportedModels") ?? [])
        unsupportedCache = c
        return c
    }

    /// True when an error means the model itself can't be used on this API (not a passing outage).
    static func isUnusableModelError(_ message: String) -> Bool {
        let m = message.lowercased()
        return ["only supported in v1/responses", "not supported in the v1/chat/completions", "not a chat model",
                "has been deprecated", "does not exist", "model_not_found", "does not support this model"].contains { m.contains($0) }
    }

    /// Give models matching `prefix` another chance (e.g. after updating the CLI that refused them).
    static func forgetUnsupported(prefix: String) {
        var c = unsupported
        c = c.filter { !$0.hasPrefix(prefix) }
        unsupportedCache = c
        UserDefaults.standard.set(Array(c).sorted(), forKey: "cloud.unsupportedModels")
    }

    static func markUnsupported(_ id: String) {
        var c = unsupported
        guard c.insert(id.lowercased()).inserted else { return }
        unsupportedCache = c
        UserDefaults.standard.set(Array(c).sorted(), forKey: "cloud.unsupportedModels")
    }

    /// Hosted APIs don't say which models accept images, so it comes from the model family. nil = unknown.
    static func vision(_ id: String) -> Bool? {
        let s = id.lowercased()
        if s.hasPrefix("gpt-3.5") || s.hasPrefix("o1-mini") || s.hasPrefix("o3-mini") { return false }
        if s.contains("search-api") { return false }
        if ["gpt-4o", "chatgpt-4o", "gpt-4.1", "gpt-4-turbo", "gpt-5", "gpt-6", "chat-latest", "o1", "o3", "o4", "claude-"].contains(where: { s.hasPrefix($0) }) { return true }
        return nil
    }

    /// Reasoning families accept `reasoning_effort`; others reject the parameter outright.
    static func isReasoning(_ id: String) -> Bool {
        let s = id.lowercased()
        return ["o1", "o3", "o4", "gpt-5"].contains { s.hasPrefix($0) }
    }

    /// Reshapes a chat/completions body built for local runtimes into one hosted APIs accept.
    static func adapt(_ body: inout [String: Any], provider p: ProviderConfig, model: String, jsonMode: Bool) {
        body["repeat_penalty"] = nil   // llama.cpp / LM Studio only
        if !isReasoning(model) {
            body["reasoning_effort"] = nil
        } else if body["reasoning_effort"] as? String == "none" {
            body["reasoning_effort"] = "low"   // the lowest level every reasoning family accepts
        }
        if let max = body.removeValue(forKey: "max_tokens") { body["max_completion_tokens"] = max }   // newer OpenAI models reject max_tokens
        if jsonMode { body["response_format"] = ["type": "json_object"] }
    }

    /// A 400 that names a parameter the model doesn't take ("Unsupported parameter: 'temperature'"): drop that
    /// parameter so the request can be retried. Future models change what they accept; this keeps the app working.
    /// Returns false when the error isn't about a parameter we can drop.
    static func dropRejected(_ body: inout [String: Any], error: String) -> Bool {
        let optional = ["reasoning_effort", "response_format", "temperature", "frequency_penalty", "presence_penalty",
                        "max_completion_tokens", "max_tokens", "repeat_penalty", "top_p"]
        let e = error.lowercased()
        guard let key = optional.first(where: { body[$0] != nil && e.contains($0) }) else { return false }
        let value = body.removeValue(forKey: key)
        // The pair swaps rather than vanishes: some servers only know the older name.
        if key == "max_completion_tokens", !e.contains("max_tokens") { body["max_tokens"] = value }
        return true
    }
}
