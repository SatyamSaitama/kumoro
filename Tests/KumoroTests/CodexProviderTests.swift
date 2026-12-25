import AppKit
import Foundation
import Testing
@testable import Kumoro

@Suite struct CodexProviderTests {
    @Test func alwaysExternalAndSettingsRoundTrip() throws {
        let p = ProviderConfig(name: "Codex headless", kind: .codex, baseURL: "http://localhost:1234/v1")
        #expect(!p.isLocal && p.kind.isHeadless)
        var s = AppSettings()
        s.providers.append(p)
        let restored = try Store.decoder.decode(AppSettings.self, from: Store.encoder.encode(s))
        #expect(restored.providers.last?.kind == .codex)
        #expect(!restored.allowExternalProviders)
        // Adding a new enum case doesn't change how existing saved providers decode.
        let old = Data(#"{"id":"00000000-0000-0000-0000-000000000001","name":"Claude","kind":"claudeCode","baseURL":"claude-code://local","usesAPIKey":false}"#.utf8)
        #expect(try Store.decoder.decode(ProviderConfig.self, from: old).kind == .claudeCode)
    }

    @Test func catalogKeepsCodexModelsAndUsesReportedVision() {
        let data = Data(#"{"models":[{"slug":"gpt-test-codex","visibility":"list","input_modalities":["text","image"]},{"slug":"gpt-text","input_modalities":["text"]},{"slug":"hidden","visibility":"hide"},{"slug":"gpt-test-codex"},{"slug":""}]}"#.utf8)
        let models = CodexRunner.catalog(data)
        #expect(models.map(\.id) == [CodexRunner.defaultModel, "gpt-test-codex", "gpt-text"])
        #expect(models[1].supportsVision == true && models[2].supportsVision == false)
        #expect(CodexRunner.catalog(nil).first?.id == CodexRunner.defaultModel)
        #expect(CodexRunner.catalog(Data("invalid".utf8)).first?.id == CodexRunner.defaultModel)
        #expect(CodexRunner.catalog(Data(#"{"models":[]}"#.utf8)).first?.id == CodexRunner.defaultModel)
    }

    @Test func conversationAndLatestImagesArePreserved() throws {
        let messages: [[String: Any]] = [
            ["role": "system", "content": "Be brief."],
            ["role": "user", "content": "hi"], ["role": "assistant", "content": "hello"],
            ModelGateway.message(.codex, role: "user", content: "what's this?", images: [Data([1, 2, 3])]),
        ]
        let request = try CodexRunner.request(messages)
        #expect(request.instructions.contains("Be brief."))
        #expect(request.prompt == "User: hi\n\nAssistant: hello\n\nUser: what's this?")
        #expect(request.images.count == 1)
        #expect(request.images[0].data == Data([1, 2, 3]) && request.images[0].extensionName == "png")
        let oldImage = ModelGateway.message(.codex, role: "user", content: "old", images: [Data([4])])
        #expect(try CodexRunner.request([oldImage, ["role": "user", "content": "new"]]).images.isEmpty)
    }

    @Test func invalidImageFailsInsteadOfSilentlyDroppingIt() {
        #expect(throws: GatewayError.self) {
            try CodexRunner.request([["role": "user", "content": [["type": "image_url", "image_url": ["url": "https://example.com/image.png"]]]]])
        }
    }

    @Test func invocationIsReadOnlyAndDefaultModelIsNotSentAsAnID() {
        let instructions = URL(fileURLWithPath: "/tmp/a folder/instructions.txt")
        let args = CodexRunner.arguments(model: CodexRunner.defaultModel, instructions: instructions, images: [])
        #expect(args.first == "exec" && args.last == "-")
        #expect(args.contains("--json") && args.contains("--ephemeral") && args.contains("--ignore-user-config"))
        #expect(args.contains("read-only") && args.contains("approval_policy=\"never\""))
        #expect(args.contains("features.shell_tool=false") && args.contains("features.apps=false"))
        #expect(!args.contains("--model") && !args.contains("--oss") && !args.contains("--dangerously-bypass-approvals-and-sandbox"))
        #expect(args.contains("model_instructions_file=\"/tmp/a folder/instructions.txt\""))
        let explicit = CodexRunner.arguments(model: "gpt-test-codex", instructions: instructions,
                                             images: [URL(fileURLWithPath: "/tmp/image.png")])
        #expect(explicit.contains("gpt-test-codex") && explicit.contains("--image"))
    }

    @Test func eventParserIgnoresToolsAndReasoningAndSurfacesFailure() {
        #expect(CodexRunner.event(#"{"type":"item.completed","item":{"type":"reasoning","text":"private"}}"#) == nil)
        #expect(CodexRunner.event(#"{"type":"item.completed","item":{"type":"command_execution","text":"output"}}"#) == nil)
        #expect(CodexRunner.event(#"{"type":"item.completed","item":{"type":"agent_message","text":"Hello"}}"#) == .text("Hello"))
        #expect(CodexRunner.event(#"{"type":"turn.failed","error":{"message":"Not logged in"}}"#) == .failure("Not logged in"))
        #expect(CodexRunner.event(#"{"type":"error","message":"{\"error\":{\"message\":\"Unsupported model\"}}"}"#) == .failure("Unsupported model"))
        #expect(CodexRunner.event(#"{"type":"turn.completed"}"#) == .completed)
    }

    private func fixture(_ body: String) throws -> (folder: URL, executable: URL) {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("kumoro-codex-fixture-\(UUID().uuidString)")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let executable = folder.appendingPathComponent("codex")
        try Data(("#!/bin/sh\n" + body).utf8).write(to: executable)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        return (folder, executable)
    }

    @Test func transportReadsPromptAndCleansPrivateAttachments() async throws {
        let (folder, executable) = try fixture(#"""
        cat > captured.txt
        test -s captured.txt || exit 2
        test -s image-0.png || exit 3
        test -s instructions.txt || exit 4
        printf '{"type":"item.completed","item":{"type":"agent_message","text":"%s"}}\n' "$PWD"
        printf '{"type":"turn.completed"}\n'
        """#)
        defer { try? FileManager.default.removeItem(at: folder) }
        var reply = ""
        let messages = [ModelGateway.message(.codex, role: "user", content: "Hello", images: [Data([1, 2, 3])])]
        for try await text in CodexRunner.stream(model: CodexRunner.defaultModel, messages: messages, executable: executable.path) { reply += text }
        #expect(reply.contains("kumoro-codex-"))
        #expect(!FileManager.default.fileExists(atPath: reply))
    }

    @Test func catalogIsDiscoveredThroughTheCLIProtocol() async throws {
        let (folder, executable) = try fixture(#"""
        IFS= read -r initialize
        printf '{"id":1,"result":{}}\n'
        IFS= read -r initialized
        IFS= read -r list
        printf '{"id":2,"result":{"data":[{"model":"account-model","inputModalities":["text","image"]}],"nextCursor":"page2"}}\n'
        IFS= read -r next
        printf '{"id":3,"result":{"data":[{"model":"text-model","inputModalities":["text"]}],"nextCursor":null}}\n'
        """#)
        defer { try? FileManager.default.removeItem(at: folder) }
        let models = await CodexRunner.listModels(executable: executable.path)
        #expect(models.map(\.id) == [CodexRunner.defaultModel, "account-model", "text-model"])
        #expect(models[1].supportsVision == true && models[2].supportsVision == false)
    }

    @Test func nonzeroExitAfterTextStillFails() async throws {
        let (folder, executable) = try fixture(#"""
        printf '{"type":"item.completed","item":{"type":"agent_message","text":"partial"}}\n'
        printf 'Login expired' >&2
        exit 1
        """#)
        defer { try? FileManager.default.removeItem(at: folder) }
        var text = "", failed = false
        do {
            for try await chunk in CodexRunner.stream(model: CodexRunner.defaultModel, messages: [], executable: executable.path) { text += chunk }
        } catch {
            failed = true
            #expect(error.localizedDescription.contains("Login expired"))
        }
        #expect(text == "partial" && failed)
    }

    @Test func missingReplyIsAnError() async throws {
        let (folder, executable) = try fixture("printf '{\"type\":\"turn.completed\"}\\n'\n")
        defer { try? FileManager.default.removeItem(at: folder) }
        var failed = false
        do {
            for try await _ in CodexRunner.stream(model: CodexRunner.defaultModel, messages: [], executable: executable.path) {}
        } catch {
            failed = true
            #expect(error.localizedDescription.contains("without a reply"))
        }
        #expect(failed)
    }

    @Test func headlessProviderRejectsAppToolsWithoutLaunchingCLI() async {
        let provider = ProviderConfig(name: "Codex headless", kind: .codex, baseURL: "codex://local")
        do {
            _ = try await ModelGateway.complete(provider, model: "test", messages: [], tools: [["type": "function"]])
            Issue.record("Expected a chat-only provider error")
        } catch {
            #expect(error.localizedDescription.contains("can't use the app's agent tools"))
        }
    }

    @Test func cancellingStopsTheProcessAndCleansItsFolder() async throws {
        let (folder, executable) = try fixture(#"""
        printf '%s' "$PWD" > "${0%/*}/cwd"
        while :; do :; done
        """#)
        defer { try? FileManager.default.removeItem(at: folder) }
        let consumer = Task {
            for try await _ in CodexRunner.stream(model: CodexRunner.defaultModel, messages: [], executable: executable.path) {}
        }
        defer { consumer.cancel() }
        let marker = folder.appendingPathComponent("cwd")
        // Wait for the fixture to actually start before testing cancellation.
        // A parallel full-suite run can delay process startup beyond two seconds.
        let startupDeadline = Date().addingTimeInterval(10)
        while !FileManager.default.fileExists(atPath: marker.path), Date() < startupDeadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        try #require(FileManager.default.fileExists(atPath: marker.path), "Codex fixture did not start")
        let cwd = try String(contentsOf: marker, encoding: .utf8)
        consumer.cancel()
        _ = await consumer.result
        for _ in 0..<40 {
            if !FileManager.default.fileExists(atPath: cwd) { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(!FileManager.default.fileExists(atPath: cwd))
    }

    // Opt-in only: ordinary tests use fixtures and never contact the user's account.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["KUMORO_CODEX_SMOKE"] == "1"))
    func liveLoginSmoke() async throws {
        let provider = ProviderConfig(name: "Codex headless", kind: .codex, baseURL: "codex://local")
        let models = try await ModelGateway.listModels(provider)
        #expect(!models.isEmpty)
        let result = try await ModelGateway.complete(provider, model: CodexRunner.defaultModel,
            messages: [["role": "user", "content": "Reply with exactly OK."]])
        #expect(result.content.trimmingCharacters(in: .whitespacesAndNewlines) == "OK")
        #expect(result.toolCalls.isEmpty)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["KUMORO_CODEX_SMOKE"] == "1"))
    func liveCatalogVisionAndJSONSmoke() async throws {
        let provider = ProviderConfig(name: "Codex headless", kind: .codex, baseURL: "codex://local")
        let models = try await ModelGateway.listModels(provider)
        let model = try #require(models.first { $0.supportsVision == true }?.id)
        let image = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 32,
            bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0))
        let red = NSColor(deviceRed: 1, green: 0, blue: 0, alpha: 1)
        for x in 0..<32 { for y in 0..<32 { image.setColor(red, atX: x, y: y) } }
        let png = try #require(image.representation(using: .png, properties: [:]))
        var reply = ""
        for try await chunk in ModelGateway.stream(provider, model: model,
            turns: [ChatTurn(role: "user", content: "What color is this image? Reply with just its color in lowercase.", images: [png])]) {
            if case .content(let text) = chunk { reply += text }
        }
        #expect(reply.trimmingCharacters(in: .whitespacesAndNewlines) == "red")
        var json = ""
        for try await chunk in ModelGateway.streamMessages(provider, model: model,
            messages: [["role": "user", "content": "Return an object with the key ok set to true."]], jsonMode: true) { json += chunk }
        let object = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        #expect(object["ok"] as? Bool == true)
    }
}
