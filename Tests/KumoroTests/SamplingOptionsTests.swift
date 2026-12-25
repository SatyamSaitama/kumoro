import Testing
@testable import Kumoro

@Suite struct SamplingOptionsTests {
    @Test func zeroIsSentForDeterministicScreenActions() {
        var body: [String: Any] = [:]
        ModelGateway.applyTemperature(0, kind: .openAICompatible, body: &body)
        #expect(body["temperature"] as? Double == 0)
    }

    @Test func ollamaSamplingPreservesItsPredictionLimit() {
        var body: [String: Any] = ["options": ["num_predict": 512]]
        ModelGateway.applyTemperature(0, kind: .ollama, body: &body)
        let options = body["options"] as? [String: Any]
        #expect(options?["temperature"] as? Double == 0)
        #expect(options?["num_predict"] as? Int == 512)
        #expect(body["temperature"] == nil)
    }

    @Test func ordinaryChatRetainsTheServersSamplingDefault() {
        var body: [String: Any] = [:]
        ModelGateway.applyTemperature(nil, kind: .openAICompatible, body: &body)
        #expect(body.isEmpty)
    }

    @Test func boundedStreamingGenerationPreservesOllamaSampling() {
        var body: [String: Any] = [:]
        ModelGateway.applyTemperature(0, kind: .ollama, body: &body)
        ModelGateway.applyOutputLimit(768, kind: .ollama, body: &body)
        let options = body["options"] as? [String: Any]
        #expect(options?["temperature"] as? Double == 0)
        #expect(options?["num_predict"] as? Int == 768)
        ModelGateway.applyOutputLimit(768, kind: .openAICompatible, body: &body)
        #expect(body["max_tokens"] as? Int == 768)
    }
}
