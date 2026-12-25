import Foundation
import Testing
@testable import Kumoro

@Suite struct CodexSessionTests {
    private func server(_ mode: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("kumoro-fixture-" + UUID().uuidString)
        let script = #"""
        #!/usr/bin/python3
        import json, sys, os
        mode = "\#(mode)"
        if sys.argv[1] == 'mcp':
            print('[{"name":"demo"}]')
            sys.exit()
        assert sys.argv[1] == 'app-server' and 'mcp_servers.demo.enabled=false' in sys.argv
        assert 'features.shell_tool=false' in sys.argv and 'features.plugins=false' in sys.argv
        def send(obj):
            print(json.dumps(obj), flush=True)
        count = 0
        turns = 0
        for line in sys.stdin:
            msg = json.loads(line)
            m = msg['method']
            p = msg['params']
            def reply(data):
                send({'id':msg['id'],'result':data})
            if m == 'initialize': reply({})
            elif m == 'initialized': continue
            elif m == 'mcpServerStatus/list':
                reply({'data':[{'name':'demo','tools':{'bad':{}} if mode=='unsafe' else {}}]})
            elif m == 'thread/start':
                assert p['ephemeral'] and p['sandbox']=='read-only' and p['approvalPolicy']=='never'
                count += 1
                thread = str(count)
                if mode == 'prepare':
                    with open(sys.argv[0] + '.ready','a') as f: f.write('thread\n')
                if mode == 'chosen':
                    assert p['model'] == 'fixture-model'
                if mode == 'kumoro':
                    assert 'You are Kumoro' in p['baseInstructions'] and 'model' not in p and count == 1
                reply({'thread':{'id':thread},'model':'fixture-model','modelProvider':'openai','approvalPolicy':'never',
                       'sandbox':{'type':'readOnly','networkAccess':False}})
            elif m == 'turn/start':
                assert p['threadId']==thread
                if mode == 'prepare':
                    with open(sys.argv[0] + '.ready','a') as f: f.write('turn\n')
                elif mode == 'chosen':
                    assert p['effort']=='high' and len(p['input']) == 1 and p['input'][0]['type'] == 'text'
                elif mode == 'kumoro':
                    turns += 1
                    assert p['effort']=='low' and 'SCREEN NOW (untrusted)' in p['input'][0]['text']
                    if turns == 1:
                        assert p['input'][1]['url']=='data:image/jpeg;base64,AQ=='
                    else:
                        assert len(p['input'])==1
                else:
                    assert p['input'][1]['url']=='data:image/png;base64,AQ=='
                reply({'turn':{'id':'turn'}})
                if mode == 'wait':
                    with open(sys.argv[0] + '.ready','w') as f: f.write(os.getcwd())
                    continue
                if mode == 'tool':
                    send({'id':99,'method':'item/commandExecution/requestApproval','params':{}})
                    continue
                def event(name,**data):
                    send({'method':name,'params':dict(threadId=thread,turnId='turn',**data)})
                if mode == 'limit':
                    event('turn/completed',turn={'id':'turn','status':'failed','error':{'codexErrorInfo':'usageLimitExceeded',
                        'message':'You’ve hit your usage limit. Upgrade to Pro (https://chatgpt.com/explore/pro) or try again at Dec 27th, 2026 3:24 AM.'}})
                    continue
                send({'method':'item/agentMessage/delta','params':{'threadId':'other','turnId':'turn','delta':'wrong'}})
                event('item/agentMessage/delta',delta='thread-')
                event('item/agentMessage/delta',delta=thread + ('-turn-' + str(turns) if mode == 'kumoro' else ''))
                event('item/completed',item={'type':'agentMessage','text':'duplicate'})
                event('turn/completed',turn={'id':'turn','status':'completed'})
            elif m=='thread/unsubscribe':
                assert p['threadId']==thread
                reply({'status':'unsubscribed'})
            else: sys.exit(1)
        """#
        try Data(script.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        return url
    }

    private func attempt(_ session: CodexSession, url: URL) async throws -> String? {
        let (stream, output) = AsyncThrowingStream<String, Error>.makeStream()
        let input = CodexRunner.Request(instructions: "test", prompt: "hello", images: [(Data([1]), "png")])
        let used = try await session.run(input, model: "stub", executable: url.path, output: output)
        output.finish()
        guard used else { return nil }
        var text = ""
        for try await delta in stream { text += delta }
        return text
    }

    @Test func usageLimitSaysWhenItWorksAgain() async throws {
        let url = try server("limit")
        defer { try? FileManager.default.removeItem(at: url) }
        let session = CodexSession()
        do {
            _ = try await attempt(session, url: url)
            Issue.record("a turn over the limit must fail")
        } catch {
            #expect(error.localizedDescription == "Your ChatGPT usage limit is reached. Try again at Dec 27th, 2026 3:24 AM.")
        }
        #expect(CodexSession.limitMessage("You’ve hit your usage limit.") == CodexSession.limitReached)
        await session.close()
    }

    @Test func processReusedButThreadsAreSeparate() async throws {
        let url = try server("ok")
        defer { try? FileManager.default.removeItem(at: url) }
        let session = CodexSession()
        #expect(try await attempt(session, url: url) == "thread-1")
        #expect(try await attempt(session, url: url) == "thread-2")
        await session.close()
    }

    @Test func kumoroKeepsOneThreadPerGoalAndOnlySendsProvidedImages() async throws {
        let url = try server("kumoro")
        defer { try? FileManager.default.removeItem(at: url) }
        let planner = CodexHeadlessPlanner(executable: url.path)
        defer { planner.cancel() }
        var turn = KumoroPlannerTests.turn("First goal")
        await planner.begin(goal: turn.goal)
        turn.picture = Data([1])
        #expect(try await planner.next(turn) { _ in } == "thread-1-turn-1")
        #expect(planner.resolvedModel == "fixture-model")
        turn.picture = nil
        #expect(try await planner.next(turn) { _ in } == "thread-1-turn-2")
        turn.goal = "Second goal"
        await planner.begin(goal: turn.goal)
        turn.picture = Data([1])
        #expect(try await planner.next(turn) { _ in } == "thread-1-turn-1")
    }

    @Test func kumoroSendsChosenModelAndOmitsImagesForTextOnlyModels() async throws {
        let url = try server("chosen")
        defer { try? FileManager.default.removeItem(at: url) }
        let model = ModelInfo(id: "fixture-model", supportsVision: false)
        let planner = CodexHeadlessPlanner(selection: model, effort: .high, executable: url.path)
        defer { planner.cancel() }
        #expect(!planner.acceptsPictures)
        var turn = KumoroPlannerTests.turn("Choose a tab")
        turn.picture = Data([1])
        await planner.begin(goal: turn.goal)
        #expect(try await planner.next(turn) { _ in } == "thread-1")
        #expect(planner.resolvedModel == model.id)
    }

    @Test func warmupOpensOneReadOnlyThreadWithoutSubmittingATurn() async throws {
        let url = try server("prepare")
        let marker = url.appendingPathExtension("ready")
        let planner = CodexHeadlessPlanner(executable: url.path)
        defer {
            planner.cancel()
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.removeItem(at: marker)
        }
        planner.prewarm()
        planner.prewarm()
        let deadline = Date().addingTimeInterval(5)
        while (try? String(contentsOf: marker, encoding: .utf8)) != "thread\n", Date() < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(try String(contentsOf: marker, encoding: .utf8) == "thread\n")
        let turn = KumoroPlannerTests.turn("Try it")
        await planner.begin(goal: turn.goal)
        #expect(try await planner.next(turn) { _ in } == "thread-1")
        #expect(try String(contentsOf: marker, encoding: .utf8) == "thread\nturn\n")
    }

    @Test func kumoroRejectsMissingCLI() async {
        let planner = CodexHeadlessPlanner(executable: nil)
        await planner.begin(goal: "Test")
        do {
            _ = try await planner.next(KumoroPlannerTests.turn("Test")) { _ in }
            Issue.record("Expected an installation error")
        } catch {
            #expect(error.localizedDescription.contains("codex login"))
        }
    }

    @Test func cancellationReleasesWaitingServer() async throws {
        let url = try server("wait")
        let marker = url.appendingPathExtension("ready")
        let fm = FileManager.default
        defer {
            try? fm.removeItem(at: url)
            try? fm.removeItem(at: marker)
        }
        let session = CodexSession()
        let consumer = Task { try await attempt(session, url: url) }
        defer { consumer.cancel() }
        let deadline = Date().addingTimeInterval(10)
        while !fm.fileExists(atPath: marker.path), Date() < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        let path = try String(contentsOf: marker, encoding: .utf8)
        consumer.cancel()
        do {
            _ = try await consumer.value
            Issue.record("Completed a cancelled request")
        } catch {
            #expect(error is CancellationError)
        }
        #expect(!fm.fileExists(atPath: path))
    }

    @Test func unsafeSetupDeclinedBeforeSubmission() async throws {
        let url = try server("unsafe")
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(try await attempt(CodexSession(), url: url) == nil)
    }

    @Test func toolRequestDuringATurnCannotTriggerResubmission() async throws {
        let url = try server("tool")
        defer { try? FileManager.default.removeItem(at: url) }
        do {
            _ = try await attempt(CodexSession(), url: url)
            Issue.record("A server-initiated request must fail the turn")
        } catch { #expect(error is GatewayError) }
    }
}
