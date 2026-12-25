import AppKit

/// Single-folder, multi-subfolder, and Finder sort operations, constrained to safe local folders.
struct KumoroFinderCommand: Equatable {
    enum BaseFolder: Equatable {
        case desktop, documents, downloads

        var url: URL? {
            let fm = FileManager.default
            switch self {
            case .desktop: return fm.urls(for: .desktopDirectory, in: .userDomainMask).first
            case .documents: return fm.urls(for: .documentDirectory, in: .userDomainMask).first
            case .downloads: return fm.urls(for: .downloadsDirectory, in: .userDomainMask).first
            }
        }

        var appleScriptName: String {
            switch self {
            case .desktop: "desktop"
            case .documents: "documents folder"
            case .downloads: "downloads folder"
            }
        }
    }

    enum SortColumn: Equatable {
        case dateModified, name, size, kind

        var appleScriptColumn: String {
            switch self {
            case .dateModified: "modification date column"
            case .name: "name column"
            case .size: "size column"
            case .kind: "kind column"
            }
        }

        var displayName: String {
            switch self {
            case .dateModified: "date modified"
            case .name: "name"
            case .size: "size"
            case .kind: "kind"
            }
        }
    }

    enum Operation: Equatable {
        case create(String)
        case createWithSubfolders(parent: String, children: [String])
        case rename(String, String)
        case move(String, String)
        case sort(folder: BaseFolder, by: SortColumn)
    }

    var window: String?
    var baseFolder: BaseFolder? = nil
    var operation: Operation

    static func parse(_ raw: String) -> Self? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var window: String?
        if text.lowercased().hasPrefix("in the finder window "), let comma = text.firstIndex(of: ",") {
            window = String(text[text.index(text.startIndex, offsetBy: "in the finder window ".count)..<comma]).trimmingCharacters(in: .whitespaces)
            text = String(text[text.index(after: comma)...]).trimmingCharacters(in: .whitespaces)
        }
        if text.hasSuffix(".") { text.removeLast() }

        func valid(_ name: String) -> Bool {
            !name.isEmpty && name.count <= 100 && !name.hasPrefix(".") && !name.hasSuffix(" ") &&
            !name.contains("/") && !name.contains("..") &&
            name.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || " ._-".unicodeScalars.contains($0) } &&
            !["and", "then", "all", "every", "overwrite", "replace"].contains(where: { KumoroGate.mentions(name, $0) })
        }

        func parseBase(_ s: String) -> BaseFolder? {
            switch s.lowercased().trimmingCharacters(in: .whitespaces) {
            case "desktop", "the desktop": .desktop
            case "documents", "the documents folder": .documents
            case "downloads", "the downloads folder": .downloads
            default: nil
            }
        }

        // Sort whitelisted folder in Finder / File Explorer
        let sortPattern = #"(?i)^(?:open (?:finder|file explorer|explorer) and )?sort (desktop|documents|downloads) by (date|date modified|modified|name|size|kind)$"#
        if let regex = try? NSRegularExpression(pattern: sortPattern),
           let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
           let fRange = Range(match.range(at: 1), in: text),
           let cRange = Range(match.range(at: 2), in: text),
           let folder = parseBase(String(text[fRange])) {
            let col: SortColumn
            switch text[cRange].lowercased() {
            case "date", "date modified", "modified": col = .dateModified
            case "name": col = .name
            case "size": col = .size
            case "kind": col = .kind
            default: return nil
            }
            return Self(window: window, baseFolder: folder, operation: .sort(folder: folder, by: col))
        }

        // Create parent folder with listed subfolders
        let multiPattern = #"(?i)^create (?:a )?(?:new )?folder(?: named ([a-z0-9 _.-]+?))?(?: (?:on|in) (the desktop|desktop|the documents folder|documents|the downloads folder|downloads))? with (?:[a-z0-9]+ )?subfolders?:\s*(.+)$"#
        if let regex = try? NSRegularExpression(pattern: multiPattern),
           let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
           let listRange = Range(match.range(at: 3), in: text) {
            let parent = Range(match.range(at: 1), in: text).map { String(text[$0]).trimmingCharacters(in: .whitespaces) } ?? "Organized Folder"
            let base = Range(match.range(at: 2), in: text).flatMap { parseBase(String(text[$0])) }
            guard valid(parent) else { return nil }
            let rawList = String(text[listRange]).replacingOccurrences(of: #"(?i)\band\b"#, with: ",", options: .regularExpression)
            let children = rawList.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            guard !children.isEmpty, children.count <= 12, Set(children.map { $0.lowercased() }).count == children.count,
                  children.allSatisfy(valid) else { return nil }
            return Self(window: window, baseFolder: base, operation: .createWithSubfolders(parent: parent, children: children))
        }

        // Create folder on Desktop / Documents / Downloads
        let basePattern = #"(?i)^create (?:a )?(?:new )?folder(?: named)? (.+?) (?:on|in) (the desktop|desktop|the documents folder|documents|the downloads folder|downloads)$"#
        if let regex = try? NSRegularExpression(pattern: basePattern),
           let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
           let nameRange = Range(match.range(at: 1), in: text),
           let locRange = Range(match.range(at: 2), in: text),
           let base = parseBase(String(text[locRange])) {
            let name = String(text[nameRange]).trimmingCharacters(in: .whitespaces)
            guard valid(name) else { return nil }
            return Self(window: window, baseFolder: base, operation: .create(name))
        }

        let patterns = [#"(?i)^create (?:a )?(?:new )?folder(?: named)? (.+?)(?: here)?$"#,
                        #"(?i)^rename (.+) to (.+)$"#,
                        #"(?i)^move (.+) into (?:the )?(.+?) folder$"#]
        for (index, pattern) in patterns.enumerated() {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let a = Range(match.range(at: 1), in: text) else { continue }
            let first = String(text[a])
            guard valid(first) else { return nil }
            if index == 0 { return Self(window: window, baseFolder: nil, operation: .create(first)) }
            guard let b = Range(match.range(at: 2), in: text) else { return nil }
            let second = String(text[b])
            guard valid(second), first != second else { return nil }
            return Self(window: window, baseFolder: nil, operation: index == 1 ? .rename(first, second) : .move(first, second))
        }
        return nil
    }

    /// Finder does not consistently expose its folder URL through AX. Reuse its fixed scripting interface.
    @MainActor static func directory() -> URL? {
        guard let path = try? SystemControls.script("""
            with timeout of 2 seconds
                tell application id "com.apple.finder"
                    if (count of Finder windows) > 0 then return POSIX path of (target of front Finder window as alias)
                end tell
            end timeout
            """), path.hasPrefix("/") else { return nil }
        let dir = URL(fileURLWithPath: path, isDirectory: true).resolvingSymlinksInPath()
        guard (try? dir.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return nil }
        return dir
    }

    /// Opens a whitelisted folder in Finder list view and sorts by a whitelisted column (zero user-text interpolation).
    @MainActor static func performSort(folder: BaseFolder, by column: SortColumn) throws -> String {
        _ = try SystemControls.script("""
            with timeout of 3 seconds
                tell application id "com.apple.finder"
                    activate
                    set targetFolder to path to \(folder.appleScriptName)
                    if (count of Finder windows) = 0 then
                        open targetFolder
                    else
                        set target of front Finder window to targetFolder
                    end if
                    set current view of front Finder window to list view
                    set sort column of list view options of front Finder window to \(column.appleScriptColumn)
                end tell
            end timeout
            """)
        return "Opened \(folder.appleScriptName.capitalized) in Finder and sorted by \(column.displayName)."
    }

    /// No recursive creation, overwrite, alias traversal, or unverified repeated mutation.
    func perform(in dir: URL, didDispatch: () -> Void = {}) throws -> String {
        let fm = FileManager.default
        func exists(_ url: URL) -> Bool { (try? fm.attributesOfItem(atPath: url.path)) != nil }
        func verifyDir(_ url: URL) -> Bool {
            (try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]))
                .map { $0.isDirectory == true && $0.isSymbolicLink != true } == true
        }
        switch operation {
        case .sort:
            throw ToolError.failed("Finder sorting must run through Finder.")
        case .create(let name):
            let destination = dir.appendingPathComponent(name, isDirectory: true)
            guard !exists(destination) else { throw ToolError.failed("An item with that name already exists.") }
            didDispatch()
            try fm.createDirectory(at: destination, withIntermediateDirectories: false)
            guard verifyDir(destination) else {
                throw ToolError.failed("Folder creation could not be verified.")
            }
            return "Created \(name)."
        case .createWithSubfolders(let parent, let children):
            let parentURL = dir.appendingPathComponent(parent, isDirectory: true)
            guard !exists(parentURL) else { throw ToolError.failed("An item named \(parent) already exists.") }
            didDispatch()
            try fm.createDirectory(at: parentURL, withIntermediateDirectories: false)
            for child in children {
                let childURL = parentURL.appendingPathComponent(child, isDirectory: true)
                try fm.createDirectory(at: childURL, withIntermediateDirectories: false)
                guard verifyDir(childURL) else {
                    throw ToolError.failed("Subfolder \(child) could not be verified.")
                }
            }
            guard verifyDir(parentURL) else {
                throw ToolError.failed("Folder creation could not be verified.")
            }
            return "Created \(parent) with subfolders: \(children.joined(separator: ", "))."
        case .rename(let source, let name), .move(let source, let name):
            let from = dir.appendingPathComponent(source)
            let identity = try from.resourceValues(forKeys: [.fileResourceIdentifierKey, .isSymbolicLinkKey])
            guard identity.isSymbolicLink != true, let id = identity.fileResourceIdentifier as? NSObject else {
                throw ToolError.failed("The source could not be uniquely identified.")
            }
            let to: URL
            if case .move = operation {
                let folder = dir.appendingPathComponent(name, isDirectory: true)
                let info = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                guard info.isDirectory == true, info.isSymbolicLink != true else { throw ToolError.failed("The destination is not a local folder.") }
                to = folder.appendingPathComponent(source)
            } else { to = dir.appendingPathComponent(name) }
            guard !exists(to) else { throw ToolError.failed("An item with that name already exists.") }
            didDispatch()
            try fm.moveItem(at: from, to: to)
            guard !exists(from), let moved = try to.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier as? NSObject,
                  moved.isEqual(id) else { throw ToolError.failed("The file move could not be verified.") }
            return "Moved \(source) to \(name)."
        }
    }
}
