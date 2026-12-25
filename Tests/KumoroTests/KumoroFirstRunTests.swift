import CoreGraphics
import Foundation
import Testing
@testable import Kumoro

@Suite struct KumoroFirstRunTests {
    private func freshDefaults(_ name: String) -> UserDefaults {
        let suite = "dev.kumoro.test.onboarding.\(name).\(UUID().uuidString)"
        let d = UserDefaults(suiteName: suite)!
        d.removePersistentDomain(forName: suite)
        return d
    }

    @Test func onboardingStoreDistinguishesCleanInstallUpgradeSkippedAndInterrupted() {
        // Clean install
        let clean = KumoroOnboardingStore(defaults: freshDefaults("clean"))
        #expect(clean.status == .notStarted)
        #expect(clean.shouldShowOnLaunch(isKumoroOnly: true, hasOtherWindowArg: false))
        #expect(!clean.shouldShowOnLaunch(isKumoroOnly: true, hasOtherWindowArg: true))

        // Upgrade: legacy doneKey == true preserves completed status without disturbing user
        let upgradedDefaults = freshDefaults("upgrade")
        upgradedDefaults.set(true, forKey: KumoroOnboardingStore.doneKey)
        let upgraded = KumoroOnboardingStore(defaults: upgradedDefaults)
        #expect(upgraded.status == .completed)
        #expect(!upgraded.shouldShowOnLaunch(isKumoroOnly: true, hasOtherWindowArg: false))

        // Interrupted at every step: resumes exact last unfinished step even after launchedBefore == true
        for step in KumoroOnboardingStep.allCases.map(\.rawValue) {
            let d = freshDefaults("step\(step)")
            d.set(true, forKey: KumoroOnboardingStore.launchedKey)
            let store = KumoroOnboardingStore(defaults: d)
            store.recordStep(step)
            #expect(store.status == .inProgress(step: step))
            #expect(store.resumeStep() == step)
            #expect(store.shouldShowOnLaunch(isKumoroOnly: true, hasOtherWindowArg: false))
        }

        // Deliberately skipped stays distinct from completed and interrupted
        let skipped = KumoroOnboardingStore(defaults: freshDefaults("skip"))
        skipped.markSkipped(at: 1)
        #expect(skipped.status == .deliberatelySkipped)
        #expect(skipped.resumeStep() == 1)
        #expect(!skipped.shouldShowOnLaunch(isKumoroOnly: true, hasOtherWindowArg: false))

        // Completed finishes cleanly and blocks regression to inProgress
        let done = KumoroOnboardingStore(defaults: freshDefaults("done"))
        done.recordStep(2)
        done.markCompleted()
        done.recordStep(1)
        #expect(done.status == .completed)
    }

    @Test func disclosuresRespectLocalOnly() {
        let local = KumoroPermissionDisclosure.list(engine: .claude, localOnly: true)
        #expect(local.count == 3)
        #expect(local[0].permissionNeededNow == "None")
        #expect(local[1].whatLeavesMac == "Nothing leaves this Mac")
        #expect(local[1].requiresRelaunchAfterGrant)
        #expect(!local[2].requiresRelaunchAfterGrant)

        let cloud = KumoroPermissionDisclosure.list(engine: .claude, localOnly: false)
        #expect(cloud[1].whereProcessed.contains("claude"))
        #expect(cloud[1].whatLeavesMac != "Nothing leaves this Mac")
    }

    @Test func theNameIsTidiedAndOptional() {
        #expect(KumoroUserName.greeting("  Asha \n Rao ") == "Hi, Asha Rao")
        #expect(KumoroUserName.greeting("   ") == nil)
        #expect(KumoroUserName.clean(String(repeating: "a", count: 90)).count == 40)
    }

    @Test func aMacWithoutTheVoiceEnvironmentStartsWithAppleSpeech() {
        #expect(KumoroParakeet.defaultEngine(python: URL(fileURLWithPath: "/nowhere/bin/python")) == "apple")
        #expect(KumoroParakeet.defaultEngine(python: URL(fileURLWithPath: "/bin/sh")) == "parakeet")
    }

    @Test func aNewMacUsesNoAIUntilOneIsChosen() {
        let new = freshDefaults("brain")
        #expect(!KumoroSession.hasChosenEngine(new))
        new.set(true, forKey: KumoroOnboardingStore.launchedKey)
        new.set(true, forKey: KumoroOnboardingStore.doneKey)
        #expect(!KumoroSession.hasChosenEngine(new), "finishing setup without choosing isn't choosing")
        new.set("codex", forKey: "kumoro.engine")
        #expect(KumoroSession.hasChosenEngine(new))
        let old = freshDefaults("upgrade-brain")
        old.set(true, forKey: KumoroOnboardingStore.launchedKey)
        #expect(KumoroSession.hasChosenEngine(old), "someone already using the default keeps it")
    }

    @Test func theRestartComesLast() {
        #expect(KumoroOnboardingStep.allCases.suffix(2) == [.permissions, .ready])
    }

    @MainActor @Test func theToursPicturesAreTrue() {
        #expect(KumoroTourSheet.rows.reduce(0) { $0 + $1.1 } == 8450)
        let stage = CGRect(x: 0, y: 0, width: 472, height: 230)
        #expect(stride(from: 0.0, to: 9, by: 0.05).allSatisfy { stage.contains(KumoroTourSheet.cursor($0)) })
        for stop in KumoroTourSheet.path.dropFirst() { #expect(KumoroTourSheet.cursor(stop.at) == stop.to, "it is there when it presses") }
        #expect(KumoroTourModel.heart?.parts.isEmpty == false)
        for svg in [KumoroTourLesson.drawing, KumoroTourMarks.drawing] {
            #expect(!KumoroInkBuilder.sketch(svg, frame: stage, pictureSize: stage.size, color: .red).isEmpty)
        }
    }

    @MainActor @Test func theFirstSessionSaysTalkOrType() async {
        let s = await makeSession(FakePlanner([]), actor: RecordingActor())
        s.speakReplies = false
        s.welcome(hears: true)
        #expect(s.bubbles.count == 1 && s.bubbles[0].text.contains("talk, or type"))
        s.welcome(hears: false)
        #expect(!s.bubbles.last!.text.contains("talk"), "it doesn't promise to hear without a microphone")
        s.heardPartial("somebody talking in a film")
        s.offerStarters()
        #expect(s.starters.count == 3 && s.starters[0].hasPrefix("Open ") && s.bubbles.isEmpty)
        s.submit("stop")
        #expect(s.starters.isEmpty, "they go with the first thing said")
        await s.end(reason: nil)
    }

    @Test func aVoiceIsAlwaysChosen() {
        #expect(KumoroSpeakingVoice.current("am_michael").name == "Michael")
        #expect(KumoroSpeakingVoice.current("Emma") == KumoroSpeakingVoice.all[0])
    }

    @Test func spotlightModeIsOffUntilAsked() {
        #expect(freshDefaults("spotlight").bool(forKey: KumoroApp.spotlightKey) == false)
        let store = KumoroOnboardingStore(defaults: freshDefaults("reopen"))
        store.markCompleted()
        store.reopen(at: .permissions)
        #expect(store.status == .inProgress(step: KumoroOnboardingStep.permissions.rawValue))
    }

    @Test func theShownDragStartsOnTheIconAndEndsInTheList() {
        let settings = CGRect(x: 300, y: 200, width: 720, height: 600)
        #expect(KumoroPermissionGuideLayout.list(in: settings).contains(KumoroPermissionGuideLayout.dropSpot(in: settings)))
        let card = CGRect(origin: CGPoint(x: 1040, y: 400), size: KumoroPermissionGuideLayout.card)
        #expect(card.contains(KumoroPermissionGuideLayout.iconSpot(on: card)))
    }

    @Test func parakeetInstallsOnlyCheckedFiles() throws {
        #expect(KumoroParakeetInstaller.matches(Data("abc".utf8), sha256: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"))
        #expect(!KumoroParakeetInstaller.matches(Data("abd".utf8), sha256: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"))
        let list = try String(contentsOf: KumoroParakeet.script.deletingLastPathComponent().appendingPathComponent("parakeet-requirements.txt"), encoding: .utf8)
        #expect(list.contains("mlx-audio==0.5.6") && list.contains("faster-whisper=="))
        let packages = list.split(separator: "\n").filter { !$0.hasPrefix("#") && !$0.hasPrefix(" ") }
        #expect(!packages.isEmpty && packages.allSatisfy { ($0.contains("==") || $0.contains("@ https://github.com/explosion/spacy-models/releases/")) && $0.hasSuffix("\\") }, "every package is pinned and followed by its checksum")
        let run: [KumoroParakeetInstaller.Stage] = [.tools, .packages(0), .packages(1), .model(0), .model(0.5), .model(1), .checking, .speaking]
        #expect(zip(run, run.dropFirst()).allSatisfy { $0.overall <= $1.overall } && run.last!.overall < 1, "one bar, always forward")
    }

    @Test func installsItselfOnlyFromAnInstaller() throws {
        #expect(KumoroSelfInstall.needed(URL(fileURLWithPath: "/Volumes/Install Kumoro/Kumoro.app")))
        #expect(KumoroSelfInstall.needed(URL(fileURLWithPath: "/private/var/folders/x/T/AppTranslocation/1/d/Kumoro.app")))
        #expect(!KumoroSelfInstall.needed(URL(fileURLWithPath: "/Applications/Kumoro.app")))
        #expect(!KumoroSelfInstall.needed(URL(fileURLWithPath: "/Users/me/build/Kumoro.app")))
        #expect(KumoroSelfInstall.disk(of: URL(fileURLWithPath: "/Volumes/Install Kumoro/Kumoro.app")) == "/Volumes/Install Kumoro")
        #expect(KumoroSelfInstall.disk(of: URL(fileURLWithPath: "/private/var/x/Kumoro.app")) == nil)

        let files = FileManager.default, root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        let from = root.appendingPathComponent("disk/Kumoro.app"), apps = root.appendingPathComponent("Applications")
        try files.createDirectory(at: from, withIntermediateDirectories: true)
        try files.createDirectory(at: apps, withIntermediateDirectories: true)
        try Data("new".utf8).write(to: from.appendingPathComponent("version"))
        let home = apps.appendingPathComponent("Kumoro.app")
        try KumoroSelfInstall.place(from, at: home)
        #expect(try String(contentsOf: home.appendingPathComponent("version"), encoding: .utf8) == "new")
        #expect(try files.contentsOfDirectory(atPath: apps.path) == ["Kumoro.app"], "no half-made copy is left")
        #expect(throws: (any Error).self) { try KumoroSelfInstall.place(root.appendingPathComponent("missing.app"), at: home) }
        #expect(files.fileExists(atPath: home.path), "a failed install leaves the old copy alone")
    }

    @MainActor @Test func longRepliesAreBrokenDownAndFolded() {
        let short = "Yes, it is saved."
        #expect(KumoroBubbleText.tidy(short) == short && KumoroBubbleText.folded(short).more == 0)
        let wall = "A VPN sends your traffic through another computer first. That hides it from the network you are on. It helps on public Wi-Fi in cafes and airports. It can make pages load more slowly. It does not make you anonymous to sites you sign in to. Choose one you pay for."
        let tidy = KumoroBubbleText.tidy(wall)
        #expect(tidy.hasPrefix("A VPN sends your traffic through another computer first.\n- That hides it"))
        #expect(tidy.components(separatedBy: "\n").count == 6)
        let fold = KumoroBubbleText.folded(tidy)
        #expect(fold.more == 2 && fold.first.components(separatedBy: "\n").count == 4)
        #expect(KumoroBubbleText.tidy("Run:\n```\n" + wall + "\n```").contains(wall), "code is left as it is")
    }

    /// Live 24 Dec: notes in pills all over the screen. The answer is one pill; ink only points.
    @Test func answersAreOnePillAndInkPoints() throws {
        #expect(KumoroLines.instructions.contains("the 2 to 4 main things only"))
        let example = "n e4 1. Check August\nn e9 2. Send it\ndone Two things are left.\n1. Check the August figure Ravi asked about.\n2. Share the report with the team."
        let decision = try #require(try KumoroLines.parse(example, ids: ["e4", "e9"], final: true))
        #expect(decision.reply == "Two things are left.\n1. Check the August figure Ravi asked about.\n2. Share the report with the team.")
        var marks: [KumoroMark] = []
        for step in decision.steps { if case .mark(let more) = step { marks += more } }
        #expect(marks.map(\.kind) == [.circle, .circle] && marks.map(\.text) == ["1. Check August", "2. Send it"])
        // A model that still writes the explanation into the note: the name is inked and the rest joins the answer.
        let wordy = try #require(try KumoroLines.parse("n e9 **Share** Opens sharing options\nn - Nothing else is new\ndone It is top right.", ids: ["e9"], final: true))
        #expect(wordy.reply == "It is top right.\n- Share: Opens sharing options\n- Nothing else is new" && wordy.steps.count == 1)
        let points = try #require(try KumoroLines.parse("done A VPN hides your traffic.\n- Safer on public Wi-Fi\n- Can be slower", ids: [], final: true))
        #expect(points.reply == "A VPN hides your traffic.\n- Safer on public Wi-Fi\n- Can be slower", "an answer keeps its lines")
        var turn = KumoroTurn(goal: "What’s on my screen?", revision: 1, screenText: "", picture: nil, pictureSize: .zero, recent: [], results: [], steer: nil)
        turn.notes = []
        #expect(KumoroPrompt.format(turn).contains("\"op\":\"mark\""), "engines that answer in JSON can point too")
    }

    @MainActor @Test func chalkWordsStayOnScreenAndApart() {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let spots = [CGRect(x: 40, y: 40, width: 200, height: 30), CGRect(x: 40, y: 90, width: 200, height: 30), CGRect(x: 1340, y: 40, width: 90, height: 30),
                     CGRect(x: 600, y: 850, width: 200, height: 30), CGRect(x: 0, y: 200, width: 1440, height: 700)]
        var taken: [CGRect] = [], words: [CGRect] = []
        for r in spots {
            let shapes = KumoroInkBuilder.pointed(KumoroOverlayMark(kind: .circle, rect: r, text: "Chrome, running"), color: .purple, light: false, screens: [screen], taken: &taken)
            guard let label = shapes.first(where: { $0.text != nil }) else { Issue.record("no words"); continue }
            #expect(shapes.count >= 3 && label.bare)
            words.append(CGRect(x: label.textPoint.x, y: label.textPoint.y - 30, width: 180, height: 40))
        }
        for (i, a) in words.enumerated() {
            #expect(screen.contains(a), "\(i)")
            for b in words.dropFirst(i + 1) { #expect(!a.intersects(b)) }
        }
    }
}
