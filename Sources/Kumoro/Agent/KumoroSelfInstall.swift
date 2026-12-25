import AppKit

/// Opened from its installer window, Kumoro copies itself into Applications, opens that copy and puts the installer
/// away: one double-click, with nothing to drag and nothing to look for afterwards.
@MainActor
enum KumoroSelfInstall {
    static let home = URL(fileURLWithPath: "/Applications/Kumoro.app")

    /// On a disk image, or where macOS runs a download from before it has been put anywhere.
    nonisolated static func needed(_ bundle: URL) -> Bool {
        bundle.pathExtension == "app" && (bundle.path.hasPrefix("/Volumes/") || bundle.path.contains("/AppTranslocation/"))
    }

    /// The disk to eject once the copy is open.
    nonisolated static func disk(of bundle: URL) -> String? {
        let parts = bundle.pathComponents
        return parts.count > 3 && parts[1] == "Volumes" ? "/Volumes/\(parts[2])" : nil
    }

    /// Waits for this copy to go, opens the installed one, then ejects. Paths are arguments, so no name can change what runs.
    nonisolated static func arguments(pid: Int32, app: String, disk: String?) -> [String] {
        ["-c", #"n=0; while kill -0 "$1" 2>/dev/null && [ "$n" -lt 50 ]; do sleep 0.2; n=$((n+1)); done; /usr/bin/open "$2"; [ -n "$3" ] && sleep 2 && /usr/bin/hdiutil detach "$3" -quiet"#,
         "kumoro-install", String(pid), app, disk ?? ""]
    }

    /// Puts `app` at `home`. An older copy goes to the Trash, and only once the new one is completely there.
    nonisolated static func place(_ app: URL, at home: URL) throws {
        let files = FileManager.default
        let new = home.deletingLastPathComponent().appendingPathComponent(".Kumoro-\(UUID().uuidString).app")
        defer { try? files.removeItem(at: new) }
        try files.copyItem(at: app, to: new)
        if files.fileExists(atPath: home.path) { try files.trashItem(at: home, resultingItemURL: nil) }
        try files.moveItem(at: new, to: home)
    }

    /// Never returns when it installed (or couldn't): this copy has done its job.
    static func runIfNeeded() {
        let me = Bundle.main.bundleURL
        guard needed(me), let id = Bundle.main.bundleIdentifier else { return }
        _ = NSApplication.shared
        for old in NSRunningApplication.runningApplications(withBundleIdentifier: id) where old != .current {
            old.terminate()
            for _ in 0..<50 where !old.isTerminated { RunLoop.current.run(until: Date().addingTimeInterval(0.1)) }
        }
        do {
            try place(me, at: home)
            let next = Process()
            next.executableURL = URL(fileURLWithPath: "/bin/sh")
            next.arguments = arguments(pid: getpid(), app: home.path, disk: disk(of: me))
            try next.run()
        } catch {
            NSApp.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = "Kumoro couldn’t install itself"
            alert.informativeText = "Drag Kumoro into your Applications folder, then open it from there.\n\n\(error.localizedDescription)"
            alert.runModal()
        }
        exit(0)
    }
}
