import AppKit
import Foundation

/// Kumoro's excalidraw-sketch skill inside Kumoro: its drawing rules go to the artist, and its converter turns the
/// SVG into native Excalidraw shapes (real rectangles, ellipses and arrows; solid or hachure fills by opacity) for
/// the paste. Shipped in the app's Resources; in a development build it's read from the repo's skills folder.
enum KumoroExcalidrawSkill {
    static var folder: URL? {
        let candidates = [
            Bundle.main.resourceURL?.appendingPathComponent("excalidraw-sketch"),
            URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().appendingPathComponent("skills/excalidraw-sketch"),
        ].compactMap { $0 }
        return candidates.first { FileManager.default.fileExists(atPath: $0.appendingPathComponent("SKILL.md").path) }
    }

    static var converter: URL? {
        folder.map { $0.appendingPathComponent("scripts/svg_to_excalidraw.py") }
            .flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
    }

    /// The skill's "Write the SVG" and "Lessons" sections: how to draw for Excalidraw.
    static var rules: String? {
        guard let f = folder, let md = try? String(contentsOf: f.appendingPathComponent("SKILL.md"), encoding: .utf8),
              let a = md.range(of: "## 1. Write the SVG"), let b = md.range(of: "## 2.", range: a.upperBound..<md.endIndex) else { return nil }
        return String(md[a.upperBound..<b.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The SVG as Excalidraw clipboard JSON, by the skill's own converter. Nil when Python or the skill isn't there
    /// (the built-in conversion is used then).
    static func clipboard(svg: String, scale: CGFloat) async -> String? {
        guard let script = converter, FileManager.default.isExecutableFile(atPath: "/usr/bin/python3") else { return nil }
        return await Task.detached(priority: .userInitiated) { () -> String? in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            p.arguments = ["-I", script.path, "-", "--scale", String(format: "%.3f", scale), "--roughness", "1"]
            p.currentDirectoryURL = FileManager.default.temporaryDirectory
            let input = Pipe(), output = Pipe()
            p.standardInput = input
            p.standardOutput = output
            p.standardError = FileHandle.nullDevice
            do { try p.run() } catch { return nil }
            input.fileHandleForWriting.write(Data(svg.utf8))
            try? input.fileHandleForWriting.close()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            guard p.terminationStatus == 0, let json = String(data: data, encoding: .utf8),
                  json.contains("\"excalidraw/clipboard\"") else { return nil }
            return json
        }.value
    }
}
