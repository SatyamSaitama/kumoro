import Foundation
import Testing
@testable import Kumoro

@Suite struct IndependentModelServerTests {
    @Test func olderProvidersKeepTheirLoadingBehavior() throws {
        let data = Data(#"{"id":"00000000-0000-0000-0000-000000000001","name":"LM Studio","kind":"openAICompatible","baseURL":"http://localhost:1234/v1","usesAPIKey":false}"#.utf8)
        let provider = try Store.decoder.decode(ProviderConfig.self, from: data)
        #expect(provider.usesLMStudioManagement)
        #expect(provider.loadModelsWithLMStudio == nil)
        #expect(!provider.usesConciseScreenPrompt)
    }

    @Test func independentServerRoundTripsAndBypassesTheLMStudioBudget() async throws {
        var provider = ProviderConfig(name: "Kumoro local pilot", kind: .openAICompatible, baseURL: "http://127.0.0.1:1235/v1")
        provider.loadModelsWithLMStudio = false
        let restored = try Store.decoder.decode(ProviderConfig.self, from: Store.encoder.encode(provider))
        #expect(restored.isLocal)
        #expect(!restored.usesLMStudioManagement)
        #expect(await ModelGateway.admitLocal(restored, "independent-model") == "independent-model")
    }

    @Test func hostedAndOllamaProvidersCannotUseLMStudioManagement() {
        #expect(!ProviderConfig(name: "Remote", kind: .openAICompatible, baseURL: "https://example.com/v1").usesLMStudioManagement)
        #expect(!ProviderConfig(name: "Ollama", kind: .ollama, baseURL: "http://localhost:11434").usesLMStudioManagement)
    }

    @Test @MainActor func concisePolicyIsPersistedAndOnlySelectedForLocalProviders() throws {
        var provider = ProviderConfig(name: "Local", kind: .openAICompatible, baseURL: "http://127.0.0.1:1235/v1")
        #expect(AppState.screenSystem(for: provider).contains(Constitution.computerUse))
        provider.conciseScreenPrompt = true
        let restored = try Store.decoder.decode(ProviderConfig.self, from: Store.encoder.encode(provider))
        #expect(AppState.screenSystem(for: restored) == LocalScreenPolicy.system)
        provider.baseURL = "https://example.com/v1"
        #expect(!provider.usesConciseScreenPrompt)
        #expect(AppState.screenSystem(for: provider).contains(Constitution.computerUse))
    }
}
