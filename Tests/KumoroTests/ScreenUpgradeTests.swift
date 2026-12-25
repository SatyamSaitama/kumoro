import AppKit
import Foundation
import Testing
@testable import Kumoro

@Suite struct ScreenUpgradeTests {
    @Test func excludesCitrixAndCustomApps() {
        let extras = ScreenPrivacy.parse(" com.apple.Safari, Com.Apple.Mail\nCOM.APPLE.MAIL ")
        #expect(extras == ["com.apple.safari", "com.apple.mail"])
        for id in ["com.citrix.receiver.nomas", "com.citrix.receiver.icaviewer.mac",
                   "COM.CITRIX.Receiver.Helper", "Citrix.ServiceRecords", "com.apple.Safari"] {
            #expect(ScreenPrivacy.blocked(id: id, name: nil, extra: extras))
        }
        #expect(ScreenPrivacy.blocked(id: nil, name: "Citrix Viewer", extra: []))
        #expect(!ScreenPrivacy.blocked(id: "com.citrixexample.app", name: "Example", extra: extras))
        #expect(!ScreenPrivacy.permitted(nil, extra: extras))
    }

    @Test func requiresRealChangeAndQuietTimeAfterDispatch() {
        var frame = [UInt8](repeating: 0, count: 1024)
        var state = FrameSettling(baseline: frame)
        frame[10] = 100
        state.observe(frame, at: 0.01)
        #expect(!state.ready(at: 0.55, dispatched: 0))
        let changed = [UInt8](repeating: 90, count: frame.count)
        state.observe(changed, at: 0.1)
        #expect(!state.ready(at: 0.35, dispatched: 0.25))
        state.observe(frame, at: 0.39)
        #expect(!state.ready(at: 0.5, dispatched: 0.25))
        state.observe(frame, at: 0.55)
        #expect(state.ready(at: 0.6, dispatched: 0.25))
    }

    @MainActor @Test func staleReadDoesNotSurviveContextChanges() throws {
        let screen = try #require(NSScreen.main)
        let img = try #require(CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 8,
                                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?.makeImage())
        let date = Date()
        let shot = PreparedScreen(screen, img, [], date)
        #expect(shot.valid(display: shot.display, pid: shot.pid, policy: shot.policy, now: date))
        #expect(!shot.valid(display: nil, pid: shot.pid, policy: shot.policy, now: date))
        #expect(!shot.valid(display: shot.display, pid: -10, policy: shot.policy, now: date))
        #expect(!shot.valid(display: shot.display, pid: shot.pid, policy: shot.policy.union(["test.new"]), now: date))
        #expect(!shot.valid(display: shot.display, pid: shot.pid, policy: shot.policy, now: date.addingTimeInterval(2)))
    }

    @Test func previewsOnlyCompleteMarks() {
        let e = ScreenElement(id: 3, text: "Settings", rect: CGRect(x: 0.125, y: 0.125, width: 0.25, height: 0.25))
        let raw = #"{"say":"Here","marks":[{"element":3,"label":"This } one"},"#
        #expect(ScreenGuide.streamingMarks(raw, elements: [e])?.first?.rect == e.rect)
        #expect(ScreenGuide.streamingMarks(#"{"marks":[{"element":3"#, elements: [e]) == nil)
        #expect(ScreenGuide.streamingMarks(#"{"actions":[{"do":"click","element":3}"#, elements: [e]) == nil)
        #expect(ScreenGuide.streamingMarks(#"{"say":"\"marks\":[{\"element\":3}"#, elements: [e]) == nil)
    }

    @Test func reportIncludesScreenTimings() {
        let samples = [500, 200, 300].map { AuditEvent(event: "ux.screen.settle", detail: "ms=\($0)") }
        #expect(AppState.uxReport(samples).contains("Waiting for the screen took 300 ms"))
    }

    @Test func routineGrammarIsExplicitAndUnambiguous() throws {
        let routine = LocalRoutine(name: "Focus", lines: ["mute", "volume 25", "select tab Tasks in Example App"])
        #expect(LocalRoutine.resolve("Run routine Focus!", saved: [routine]) ==
                [.muted(true), .volume(25), .tab(title: "tasks", app: "example app")])
        #expect(LocalRoutine.resolve("run routine foc", saved: [routine]) == nil)
        #expect(LocalRoutine.resolve("run routine focus", saved: [routine, routine]) == nil)
        #expect(LocalRoutine.resolve("select tab Notes in Test", saved: []) == [.tab(title: "notes", app: "test")])
        for invalid in ["run shortcut foo", "volume 101", "volume -5", "click Delete", "mute and send", "type Hello"] {
            #expect(LocalRoutine(name: "x", lines: ["mute", invalid]).steps == nil)
        }
        #expect(LocalRoutine(name: "x", lines: Array(repeating: "mute", count: 13)).steps == nil)
        var settings = AppSettings()
        settings.localRoutines = [routine]
        let data = try Store.encoder.encode(settings)
        #expect(try Store.decoder.decode(AppSettings.self, from: data).localRoutines == [routine])
    }

    @Test @MainActor func failedVerificationStopsWithoutRetry() async {
        var applied: [LocalRoutine.Step] = []
        var progress: [Int] = []
        do {
            try await LocalRoutine.execute([.muted(true), .dark(false), .volume(5)], allowed: { true },
                apply: { applied.append($0) }, verify: { $0 == .muted(true) }, progress: { progress.append($0) })
            Issue.record("Continued after a failed readback")
        } catch {
            #expect(applied == [.muted(true), .dark(false)])
            #expect(progress == [0, 1])
        }
    }

    @Test @MainActor func stopPreventsAnotherStep() async {
        var allowed = true
        var count = 0
        do {
            try await LocalRoutine.execute([.muted(false), .volume(5)], allowed: { allowed }, apply: { _ in count += 1 },
                                          verify: { _ in allowed = false; return true }, progress: { _ in })
            Issue.record("Ignored stop")
        } catch {
            #expect(error is CancellationError)
            #expect(count == 1)
        }
    }
}
