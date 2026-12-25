import Foundation
import Testing
@testable import Kumoro

/// A throwaway preferences domain per test, so migrations never touch the real one.
private func freshDefaults() -> UserDefaults {
    let name = "kumoro.tests.\(UUID().uuidString)"
    let d = UserDefaults(suiteName: name)!
    d.removePersistentDomain(forName: name)
    return d
}

@MainActor @Suite struct MigrationTests {
    @Test func eachRunsOnceAndInOrder() {
        var log: [String] = []
        let list = [Migration<Int>(id: "a") { $0 += 1; log.append("a") }, Migration<Int>(id: "b") { $0 *= 10; log.append("b") }]
        let d = freshDefaults()
        var v = 1
        #expect(Migrations.apply(list, to: &v, defaults: d) == ["a", "b"])
        #expect(v == 20)
        #expect(Migrations.apply(list, to: &v, defaults: d).isEmpty)
        #expect(v == 20 && log == ["a", "b"])
    }

    @Test func oldOneOffFlagsCountAsDone() {
        let d = freshDefaults()
        d.set(true, forKey: "migrated.shortcuts.v06")   // set by the pre-list code
        var s = AppSettings()
        s.pushToTalkChord = .rightOption
        let ran = Migrations.apply(Migrations.settings, to: &s, defaults: d)
        #expect(!ran.contains("migrated.shortcuts.v06"))
        #expect(s.pushToTalkChord == .rightOption)
    }

    @Test func notRememberedWithoutPersistence() {
        let d = freshDefaults()
        var s = AppSettings()
        Migrations.apply(Migrations.settings, to: &s, defaults: d, remember: false)
        #expect(Migrations.apply(Migrations.settings, to: &s, defaults: d, remember: false).count == Migrations.settings.count)
    }

    @Test func freshInstallSkipsEverything() {
        let d = freshDefaults()
        Migrations.markDone(Migrations.settings, defaults: d)
        var s = AppSettings()
        s.pushToTalkChord = .rightCommand   // chosen on this version: must survive the next launch
        #expect(Migrations.apply(Migrations.settings, to: &s, defaults: d).isEmpty)
        #expect(s.pushToTalkChord == .rightCommand)
    }


    private func run(_ id: String, _ s: inout AppSettings) {
        Migrations.settings.first { $0.id == id }!.run(&s)
    }

    @Test func idsAreUnique() {
        let ids = Migrations.settings.map(\.id)
        #expect(Set(ids).count == ids.count)
    }

    @Test func shortcutsV06ResetsTalkChords() {
        var s = AppSettings()
        s.pushToTalkChord = .rightOption
        s.modifierPushToTalk = false
        run("migrated.shortcuts.v06", &s)
        #expect(s.pushToTalkChord == AppSettings().pushToTalkChord)
        #expect(s.modifierPushToTalk)
    }

    @Test func lightProfileOnlyReplacesAuto() {
        var s = AppSettings()
        s.memoryProfile = .auto
        run("migrated.lightProfile", &s)
        #expect(s.memoryProfile == .light)
        s.memoryProfile = .performance
        run("migrated.lightProfile", &s)
        #expect(s.memoryProfile == .performance)
    }

}

@Suite struct RoutineHealthTests {



    @Test func staleGrantMeansDifferentSignature() {
        let old = #"cdhash H"0a1b2c""#, now = #"identifier "dev.kumoro.app""#
        #expect(PermissionCenter.isStale(grantedTo: old, current: now))                      // granted to an older signature
        #expect(!PermissionCenter.isStale(grantedTo: now, current: now))                      // rebuilt, same requirement: fine
        #expect(!PermissionCenter.isStale(grantedTo: nil, current: now))    // never granted: just not allowed yet
        #expect(!PermissionCenter.isStale(grantedTo: old, current: nil))    // unsigned dev build: can't tell
    }

    @Test func serverDownErrorsArePlainLanguage() {
        let local = ProviderConfig(name: "LM Studio", kind: .openAICompatible, baseURL: "http://localhost:1234/v1")
        let down = GatewayError.unreachable(local, URLError(.cannotConnectToHost))
        #expect(GatewayError.isServerDown(down))
        #expect(down.localizedDescription.hasPrefix("LM Studio isn’t running"))
        let slow = GatewayError.unreachable(local, URLError(.timedOut))
        #expect(!GatewayError.isServerDown(slow))
        for e in [down, slow] {
            #expect(!e.localizedDescription.contains("localhost") && !e.localizedDescription.contains("NSURLError"))
        }
        #expect(GatewayError.isServerDown(GatewayError.unreachable(local, nil)))
    }

    @Test func voiceRestartBacksOffThenGivesUp() {
        let delays = (1...6).map { VoiceServer.restartDelay(attempt: $0) }
        #expect(delays.prefix(5).allSatisfy { $0 != nil })
        #expect(zip(delays.prefix(4), delays.dropFirst().prefix(4)).allSatisfy { $0! < $1! })
        #expect(delays[5] == nil)
    }

    @Test func findsOnlyNewCrashReportsForThisApp() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("kumoro-reports-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let old = dir.appendingPathComponent("Kumoro-2026-01-01-000000.ips")
        let other = dir.appendingPathComponent("Safari-2026-09-30-101500.ips")
        let new = dir.appendingPathComponent("Kumoro-2026-09-30-101500.ips")
        for f in [old, other, new] { try Data("{}".utf8).write(to: f) }
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-86_400)], ofItemAtPath: old.path)
        let since = Date().addingTimeInterval(-60)
        #expect(LastRun.crashReport(since: since, in: [dir], name: "Kumoro")?.lastPathComponent == new.lastPathComponent)
        try FileManager.default.removeItem(at: new)
        #expect(LastRun.crashReport(since: since, in: [dir], name: "Kumoro") == nil)
    }
}
