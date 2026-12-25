import Foundation

/// Takes a coding job's changes back (and puts them back again). With git it restores each changed file from what the
/// project looked like when the job started (including your uncommitted work); without git it uses a copy made then.
/// Files the job created go to the Trash, never deleted outright.
enum CodingUndo {
    /// What the project looked like when the job started.
    struct Snapshot: Codable, Equatable {
        var isGit = false
        /// The commit it was at (nil: no commits yet).
        var head: String?
        /// `git stash create`: a commit holding your uncommitted edits at that moment (nil when the tree was clean).
        var stash: String?
        /// Files that existed but weren't tracked, so their original content can't come from git.
        var untracked: [String] = []
        /// For projects without git: a copy of the files (skipping node_modules and big files).
        var copyPath: String?
    }

    enum Outcome: Equatable {
        case done(restored: [String], removed: [String], kept: [String])
        case failed(String)
    }

    /// `url` relative to `base`, even when one is reached through a symlink (/var vs /private/var).
    static func relative(_ url: URL, to base: URL) -> String {
        let u = url.resolvingSymlinksInPath().path, b = base.resolvingSymlinksInPath().path
        guard u.hasPrefix(b) else { return url.lastPathComponent }
        return String(u.dropFirst(b.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    // MARK: git

    @discardableResult
    static func git(_ folder: URL, _ args: [String]) -> (out: String, ok: Bool) {
        let (data, ok) = gitData(folder, args)
        return (String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines), ok)
    }

    static func gitData(_ folder: URL, _ args: [String]) -> (Data, Bool) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = ["-C", folder.path, "-c", "core.quotepath=off"] + args
        let out = Pipe()
        p.standardOutput = out; p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return (Data(), false) }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (data, p.terminationStatus == 0)
    }

    // MARK: snapshot

    /// Taken right before a job runs. `copyDir` is where a non-git project's files are copied.
    static func snapshot(of folder: URL, copyDir: URL) -> Snapshot {
        var s = Snapshot()
        s.isGit = git(folder, ["rev-parse", "--is-inside-work-tree"]).out == "true"
        if s.isGit {
            let head = git(folder, ["rev-parse", "--verify", "-q", "HEAD"])
            s.head = head.ok && !head.out.isEmpty ? head.out : nil
            if s.head != nil { let st = git(folder, ["stash", "create"]); s.stash = st.ok && !st.out.isEmpty ? st.out : nil }
            s.untracked = git(folder, ["ls-files", "--others", "--exclude-standard"]).out.split(whereSeparator: \.isNewline).map(String.init)
        } else if copyProject(folder, to: copyDir) {
            s.copyPath = copyDir.path
        }
        return s
    }

    private static let skipDirs: Set<String> = ["node_modules", ".git", ".next", "dist", "build", ".venv", "venv", "__pycache__", "target", ".gradle", "Pods", ".build"]

    /// A copy of the project for undo when it has no git. Gives up (false) past ~60 MB so it never fills the disk.
    static func copyProject(_ folder: URL, to dest: URL, limit: Int = 60_000_000) -> Bool {
        let fm = FileManager.default
        guard let walker = fm.enumerator(at: folder, includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey], options: [.skipsHiddenFiles]) else { return false }
        var total = 0
        var files: [(URL, String)] = []
        for case let url as URL in walker {
            let rel = relative(url, to: folder)
            let v = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
            if v?.isDirectory == true {
                if skipDirs.contains(url.lastPathComponent) { walker.skipDescendants() }
                continue
            }
            let size = v?.fileSize ?? 0
            if size > 5_000_000 { continue }
            total += size
            if total > limit { return false }
            files.append((url, rel))
        }
        try? fm.removeItem(at: dest)
        for (src, rel) in files {
            let to = dest.appendingPathComponent(rel)
            try? fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? fm.copyItem(at: src, to: to)
        }
        return true
    }

    // MARK: what the job changed

    /// The files this job touched: measured against how the project looked when it started (so your own earlier edits
    /// and files that were never in git don't count), by git or, without git, by comparing with the copy.
    static func changedFiles(folder: URL, snapshot: Snapshot, startedAt: Date) -> [String] {
        changedFilesUnfiltered(folder: folder, snapshot: snapshot, startedAt: startedAt).filter { !isNoise($0) }
    }

    /// Dependencies and build output aren't "what I changed" (an install fills node_modules with thousands of files).
    static func isNoise(_ path: String) -> Bool {
        let parts = path.split(separator: "/").map(String.init)
        if parts.last == ".DS_Store" { return true }
        return parts.dropLast().contains { skipDirs.contains($0) || $0 == "venv" || $0 == ".venv" || $0 == "Pods" }
    }

    private static func changedFilesUnfiltered(folder: URL, snapshot: Snapshot, startedAt: Date) -> [String] {
        let fm = FileManager.default
        if let copy = snapshot.copyPath {
            let copyURL = URL(fileURLWithPath: copy)
            var changed = Set<String>()
            for (rel, url) in projectFiles(folder) {
                let orig = copyURL.appendingPathComponent(rel)
                if !fm.fileExists(atPath: orig.path) { changed.insert(rel) }
                else if fm.contentsEqual(atPath: url.path, andPath: orig.path) == false { changed.insert(rel) }
            }
            for (rel, _) in projectFiles(copyURL) where !fm.fileExists(atPath: folder.appendingPathComponent(rel).path) { changed.insert(rel) }   // deleted
            return changed.sorted()
        }
        guard snapshot.isGit || git(folder, ["rev-parse", "--is-inside-work-tree"]).out == "true" else { return [] }
        var files = Set<String>()
        if let base = snapshot.stash ?? snapshot.head {
            git(folder, ["diff", "--name-only", base]).out.split(whereSeparator: \.isNewline).forEach { files.insert(String($0)) }
        } else {
            git(folder, ["ls-files"]).out.split(whereSeparator: \.isNewline).forEach { files.insert(String($0)) }
        }
        let before = Set(snapshot.untracked)
        for f in git(folder, ["ls-files", "--others", "--exclude-standard"]).out.split(whereSeparator: \.isNewline).map(String.init) {
            if !before.contains(f) { files.insert(f); continue }
            // Already there and never committed: counts only if it was written during the job.
            if let m = (try? folder.appendingPathComponent(f).resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate, m > startedAt { files.insert(f) }
        }
        return files.sorted()
    }

    private static func projectFiles(_ folder: URL) -> [(String, URL)] {
        guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey], options: [.skipsHiddenFiles]) else { return [] }
        var out: [(String, URL)] = []
        for case let url as URL in walker {
            let v = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
            if v?.isDirectory == true { if skipDirs.contains(url.lastPathComponent) { walker.skipDescendants() }; continue }
            if (v?.fileSize ?? 0) > 5_000_000 { continue }
            out.append((relative(url, to: folder), url))
        }
        return out
    }

    // MARK: what you've done since

    /// Changed files you edited after the job finished (so undoing would throw your own edits away too).
    static func editedSince(folder: URL, files: [String], date: Date) -> [String] {
        files.filter { f in
            let url = folder.appendingPathComponent(f)
            guard let m = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate else { return false }
            return m > date.addingTimeInterval(3)
        }
    }

    // MARK: undo / redo

    /// `base` is the tree to restore from: your uncommitted state at the start, else the commit.
    static func undo(folder: URL, snapshot: Snapshot, changed: [String], backupDir: URL,
                     trash: (URL) -> Bool = { (try? FileManager.default.trashItem(at: $0, resultingItemURL: nil)) != nil }) -> Outcome {
        let fm = FileManager.default
        // What the job left, kept so "redo" can put it back.
        try? fm.removeItem(at: backupDir)
        for f in changed {
            let src = folder.appendingPathComponent(f)
            guard fm.fileExists(atPath: src.path) else { continue }
            let dst = backupDir.appendingPathComponent(f)
            try? fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? fm.copyItem(at: src, to: dst)
        }
        var restored: [String] = [], removed: [String] = [], kept: [String] = []
        if snapshot.isGit {
            let base = snapshot.stash ?? snapshot.head
            // The job committed: drop those commits (softly, so nothing is lost) unless they've been pushed.
            if let start = snapshot.head, let now = Optional(git(folder, ["rev-parse", "HEAD"]).out), now != start,
               git(folder, ["merge-base", "--is-ancestor", start, now]).ok,
               git(folder, ["branch", "-r", "--contains", now]).out.isEmpty {
                git(folder, ["reset", "--soft", start])
            }
            for f in changed {
                let url = folder.appendingPathComponent(f)
                if let base, git(folder, ["cat-file", "-e", "\(base):\(f)"]).ok {
                    let (data, ok) = gitData(folder, ["show", "\(base):\(f)"])
                    if ok, (try? data.write(to: url, options: .atomic)) != nil { restored.append(f) } else { kept.append(f) }
                } else if snapshot.untracked.contains(f) {
                    kept.append(f)          // existed before but wasn't in git: there's no original to restore
                } else if fm.fileExists(atPath: url.path) {
                    if trash(url) { removed.append(f) } else { kept.append(f) }
                }
            }
            // git restored content against a soft-reset HEAD: make the index match so `git status` is clean.
            if snapshot.head != nil, !changed.isEmpty { git(folder, ["reset", "-q", "--"] + changed) }
        } else if let copy = snapshot.copyPath {
            let copyURL = URL(fileURLWithPath: copy)
            for f in changed {
                let url = folder.appendingPathComponent(f), orig = copyURL.appendingPathComponent(f)
                if fm.fileExists(atPath: orig.path) {
                    try? fm.removeItem(at: url)
                    try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                    if (try? fm.copyItem(at: orig, to: url)) != nil { restored.append(f) } else { kept.append(f) }
                } else if fm.fileExists(atPath: url.path) {
                    if trash(url) { removed.append(f) } else { kept.append(f) }
                }
            }
        } else {
            return .failed("There's no record of how this project looked before, and it isn't in git.")
        }
        return .done(restored: restored, removed: removed, kept: kept)
    }

    /// Puts back what "undo" took away, from the copies it kept.
    static func redo(folder: URL, backupDir: URL) -> Outcome {
        let fm = FileManager.default
        guard let walker = fm.enumerator(at: backupDir, includingPropertiesForKeys: [.isDirectoryKey]) else { return .failed("Nothing to put back.") }
        var restored: [String] = []
        for case let url as URL in walker {
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true { continue }
            let rel = relative(url, to: backupDir)
            let dest = folder.appendingPathComponent(rel)
            try? fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? fm.removeItem(at: dest)
            if (try? fm.copyItem(at: url, to: dest)) != nil { restored.append(rel) }
        }
        return restored.isEmpty ? .failed("Nothing to put back.") : .done(restored: restored.sorted(), removed: [], kept: [])
    }

    // MARK: how big the change was

    /// "3 files, +24 −6": tracked changes by numstat since the start, plus the line counts of new files.
    static func diffStat(folder: URL, since: String?, changed: [String], skipping: Set<String> = []) -> (files: Int, added: Int, removed: Int) {
        guard !changed.isEmpty else { return (0, 0, 0) }
        var added = 0, removed = 0
        var counted = Set<String>()
        if let since {
            for line in git(folder, ["diff", "--numstat", since]).out.split(whereSeparator: \.isNewline) {
                let p = line.split(separator: "\t")
                guard p.count == 3 else { continue }
                guard changed.contains(String(p[2])) else { continue }
                added += Int(p[0]) ?? 0; removed += Int(p[1]) ?? 0; counted.insert(String(p[2]))
            }
        }
        for f in changed where !counted.contains(f) {
            let url = folder.appendingPathComponent(f)
            guard let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size < 1_000_000,
                  let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            added += text.split(separator: "\n", omittingEmptySubsequences: false).count - (text.hasSuffix("\n") ? 1 : 0)
        }
        return (changed.count, added, removed)
    }

    static func describe(_ s: (files: Int, added: Int, removed: Int)) -> String {
        guard s.files > 0 else { return "" }
        return "\(s.files) file\(s.files == 1 ? "" : "s"), +\(s.added) −\(s.removed)"
    }
}
