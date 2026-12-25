import Foundation
import Testing
@testable import Kumoro

@Suite @MainActor struct CodingUndoTests {
    private func temp(_ name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("kumoro-undo-\(name)-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
    @discardableResult private func git(_ dir: URL, _ args: String...) -> String {
        CodingUndo.git(dir, ["-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false"] + args).out
    }
    private func write(_ dir: URL, _ name: String, _ text: String) throws {
        let url = dir.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }
    private func read(_ dir: URL, _ name: String) -> String? { try? String(contentsOf: dir.appendingPathComponent(name), encoding: .utf8) }
    private func repo(_ name: String) throws -> URL {
        let dir = try temp(name)
        git(dir, "init", "-q")
        try write(dir, "a.txt", "one")
        git(dir, "add", "."); git(dir, "commit", "-q", "-m", "first")
        return dir
    }
    private let removeForTest: (URL) -> Bool = { (try? FileManager.default.removeItem(at: $0)) != nil }

    @Test func undoAndRedoOnACleanRepo() throws {
        let dir = try repo("clean"); defer { try? FileManager.default.removeItem(at: dir) }
        let snap = CodingUndo.snapshot(of: dir, copyDir: dir.appendingPathComponent(".nope"))
        #expect(snap.isGit && snap.head != nil && snap.stash == nil)
        try write(dir, "a.txt", "two"); try write(dir, "src/new.txt", "fresh")                 // the job
        let backup = try temp("backup"); defer { try? FileManager.default.removeItem(at: backup) }
        let out = CodingUndo.undo(folder: dir, snapshot: snap, changed: ["a.txt", "src/new.txt"], backupDir: backup, trash: removeForTest)
        #expect(out == .done(restored: ["a.txt"], removed: ["src/new.txt"], kept: []))
        #expect(read(dir, "a.txt") == "one" && read(dir, "src/new.txt") == nil)
        #expect(git(dir, "status", "--porcelain").isEmpty)
        let redo = CodingUndo.redo(folder: dir, backupDir: backup)
        #expect(redo == .done(restored: ["a.txt", "src/new.txt"], removed: [], kept: []))
        #expect(read(dir, "a.txt") == "two" && read(dir, "src/new.txt") == "fresh")
    }

    @Test func yourUncommittedWorkSurvivesAnUndo() throws {
        let dir = try repo("dirty"); defer { try? FileManager.default.removeItem(at: dir) }
        try write(dir, "a.txt", "mine")                                                         // edited by you, not committed
        let snap = CodingUndo.snapshot(of: dir, copyDir: dir.appendingPathComponent(".nope"))
        #expect(snap.stash != nil)
        try write(dir, "a.txt", "job")
        let backup = try temp("backup"); defer { try? FileManager.default.removeItem(at: backup) }
        _ = CodingUndo.undo(folder: dir, snapshot: snap, changed: ["a.txt"], backupDir: backup, trash: removeForTest)
        #expect(read(dir, "a.txt") == "mine")                                                   // not "one": your edit is kept
    }

    @Test func aJobThatCommittedIsUnwound() throws {
        let dir = try repo("commit"); defer { try? FileManager.default.removeItem(at: dir) }
        let snap = CodingUndo.snapshot(of: dir, copyDir: dir.appendingPathComponent(".nope"))
        try write(dir, "a.txt", "two"); try write(dir, "b.txt", "new")
        git(dir, "add", "."); git(dir, "commit", "-q", "-m", "job commit")
        #expect(git(dir, "rev-parse", "HEAD") != snap.head)
        let backup = try temp("backup"); defer { try? FileManager.default.removeItem(at: backup) }
        _ = CodingUndo.undo(folder: dir, snapshot: snap, changed: ["a.txt", "b.txt"], backupDir: backup, trash: removeForTest)
        #expect(git(dir, "rev-parse", "HEAD") == snap.head)                                     // the commit is gone
        #expect(read(dir, "a.txt") == "one" && read(dir, "b.txt") == nil)
        #expect(git(dir, "status", "--porcelain").isEmpty)
    }

    @Test func noGitUsesACopy() throws {
        let dir = try temp("plain"); defer { try? FileManager.default.removeItem(at: dir) }
        try write(dir, "index.html", "v1"); try write(dir, "node_modules/x/big.js", "skipped")
        let copy = try temp("copy"); defer { try? FileManager.default.removeItem(at: copy) }
        let snap = CodingUndo.snapshot(of: dir, copyDir: copy.appendingPathComponent("before"))
        #expect(!snap.isGit && snap.copyPath != nil)
        #expect(!FileManager.default.fileExists(atPath: copy.appendingPathComponent("before/node_modules").path))
        try write(dir, "index.html", "v2"); try write(dir, "calc.html", "new")
        let backup = try temp("backup"); defer { try? FileManager.default.removeItem(at: backup) }
        let out = CodingUndo.undo(folder: dir, snapshot: snap, changed: ["index.html", "calc.html"], backupDir: backup, trash: removeForTest)
        #expect(out == .done(restored: ["index.html"], removed: ["calc.html"], kept: []))
        #expect(read(dir, "index.html") == "v1" && read(dir, "calc.html") == nil)
    }

    @Test func aFileThatWasntInGitIsLeftAlone() throws {
        let dir = try repo("untracked"); defer { try? FileManager.default.removeItem(at: dir) }
        try write(dir, "notes.txt", "mine")                                                     // existed, never committed
        let snap = CodingUndo.snapshot(of: dir, copyDir: dir.appendingPathComponent(".nope"))
        #expect(snap.untracked == ["notes.txt"])
        try write(dir, "notes.txt", "job")
        let backup = try temp("backup"); defer { try? FileManager.default.removeItem(at: backup) }
        let out = CodingUndo.undo(folder: dir, snapshot: snap, changed: ["notes.txt"], backupDir: backup, trash: removeForTest)
        #expect(out == .done(restored: [], removed: [], kept: ["notes.txt"]))                   // no original to restore: say so
        #expect(read(dir, "notes.txt") == "job")
    }

    @Test func editsSinceAndTheSizeOfTheChange() throws {
        let dir = try repo("stat"); defer { try? FileManager.default.removeItem(at: dir) }
        try write(dir, "a.txt", "x\n"); git(dir, "add", "."); git(dir, "commit", "-q", "-m", "tidy")
        let start = git(dir, "rev-parse", "HEAD")
        try write(dir, "a.txt", "x\ny\nz\n"); try write(dir, "new.txt", "p\nq\n")
        let stat = CodingUndo.diffStat(folder: dir, since: start, changed: ["a.txt", "new.txt"])
        #expect(stat.files == 2 && stat.added == 4 && stat.removed == 0)                        // +2 tracked lines, +2 in the new file
        #expect(CodingUndo.describe(stat) == "2 files, +4 −0")
        #expect(CodingUndo.describe((0, 0, 0)).isEmpty)
        let done = Date().addingTimeInterval(-60)
        #expect(CodingUndo.editedSince(folder: dir, files: ["a.txt"], date: done) == ["a.txt"])
        #expect(CodingUndo.editedSince(folder: dir, files: ["a.txt"], date: Date().addingTimeInterval(60)).isEmpty)
    }

    @Test func redoPhrases() {
        for t in ["redo that", "put it back", "Bring that back", "undo the undo"] { #expect(AppState.isRedo(t), "\(t)") }
        for t in ["redo the design", "put it back in the box on my desk", "undo that"] { #expect(!AppState.isRedo(t), "\(t)") }
    }

    @Test func onlyWhatTheJobTouchedCounts() throws {
        let dir = try repo("mine"); defer { try? FileManager.default.removeItem(at: dir) }
        try write(dir, "a.txt", "my edit")                       // your uncommitted change, before the job
        try write(dir, "notes.txt", "never committed")            // and a file that was never in git
        let startedAt = Date()
        let snap = CodingUndo.snapshot(of: dir, copyDir: dir.appendingPathComponent(".nope"))
        #expect(CodingUndo.changedFiles(folder: dir, snapshot: snap, startedAt: startedAt).isEmpty)   // nothing yet: your work isn't "the job"
        Thread.sleep(forTimeInterval: 1.1)
        try write(dir, "b.txt", "job made this")
        try write(dir, "notes.txt", "job edited this")
        #expect(CodingUndo.changedFiles(folder: dir, snapshot: snap, startedAt: startedAt) == ["b.txt", "notes.txt"])
    }

    @Test func noGitChangesComeFromTheCopy() throws {
        let dir = try temp("plain2"); defer { try? FileManager.default.removeItem(at: dir) }
        try write(dir, "index.html", "v1"); try write(dir, "keep.txt", "same"); try write(dir, "gone.txt", "will be deleted")
        let copy = try temp("copy2"); defer { try? FileManager.default.removeItem(at: copy) }
        let snap = CodingUndo.snapshot(of: dir, copyDir: copy.appendingPathComponent("before"))
        try write(dir, "index.html", "v2"); try write(dir, "calc.html", "new")
        try FileManager.default.removeItem(at: dir.appendingPathComponent("gone.txt"))
        #expect(CodingUndo.changedFiles(folder: dir, snapshot: snap, startedAt: Date()) == ["calc.html", "gone.txt", "index.html"])
        // and undo brings the deleted file back
        let backup = try temp("backup2"); defer { try? FileManager.default.removeItem(at: backup) }
        _ = CodingUndo.undo(folder: dir, snapshot: snap, changed: ["calc.html", "gone.txt", "index.html"], backupDir: backup, trash: { (try? FileManager.default.removeItem(at: $0)) != nil })
        #expect(read(dir, "gone.txt") == "will be deleted" && read(dir, "index.html") == "v1" && read(dir, "calc.html") == nil)
    }

    @Test func dependenciesAreNotTheJobsChanges() throws {
        let dir = try repo("deps"); defer { try? FileManager.default.removeItem(at: dir) }          // no .gitignore, like a fresh project
        let snap = CodingUndo.snapshot(of: dir, copyDir: dir.appendingPathComponent(".nope"))
        try write(dir, "package.json", "{}"); try write(dir, "node_modules/left-pad/index.js", "x"); try write(dir, "node_modules/.package-lock.json", "{}")
        try write(dir, "src/app.js", "y"); try write(dir, "__pycache__/a.pyc", "z"); try write(dir, ".DS_Store", "q")
        #expect(CodingUndo.changedFiles(folder: dir, snapshot: snap, startedAt: Date()) == ["package.json", "src/app.js"])
        #expect(CodingUndo.isNoise("a/node_modules/b.js") && CodingUndo.isNoise(".git/config") && CodingUndo.isNoise("x/.DS_Store"))
        #expect(!CodingUndo.isNoise("src/node_modules_notes.md") && !CodingUndo.isNoise("package.json"))
    }

    @Test func whatChangedAnswersFromTheRecord() {
        for t in ["what did you change", "what changed?", "what did you just do", "Which files did you change?", "hey kumoro, what did you change"] { #expect(AppState.isWhatChanged(t), "\(t)") }
        for t in ["what changed in the French revolution", "what do you think", "what is this"] { #expect(!AppState.isWhatChanged(t), "\(t)") }
        var job = CodingJob(agent: .claudeCode, request: "make it green", folder: URL(fileURLWithPath: "/p/shop"))
        job.state = .done; job.summary = "Made the button green in Hero.tsx"; job.changed = ["src/Hero.tsx", "src/app.css"]; job.diffStat = "2 files, +6 −2"
        job.snapshot = CodingUndo.Snapshot(isGit: true)
        let said = AppState.shared.describeCodingJob(job)
        #expect(said.contains("Made the button green in Hero.tsx.") && said.contains("2 files, +6 −2: Hero.tsx, app.css") && said.contains("undo that"))
        job.undone = true
        #expect(AppState.shared.describeCodingJob(job).contains("You've undone it."))
    }
}
