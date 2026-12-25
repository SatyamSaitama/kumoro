import AppKit
import Foundation
import PDFKit

/// Reads the text out of whatever file you point at: PDF, Word/RTF/HTML/ODT, Pages/Numbers/Keynote (their built-in
/// preview), Excel and PowerPoint (their XML), images (on-device OCR) and anything that's plain text.
enum DocumentReader {
    static let imageTypes: Set<String> = ["png", "jpg", "jpeg", "gif", "heic", "tiff", "tif", "webp", "bmp"]
    static let richTypes: Set<String> = ["pdf", "rtf", "rtfd", "doc", "docx", "html", "htm", "odt", "webarchive",
                                         "pages", "numbers", "key", "xlsx", "pptx"]

    static func isRich(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return richTypes.contains(ext) || imageTypes.contains(ext)
    }

    /// The file's text, or nil when there's none to get.
    static func text(_ url: URL, limit: Int = 200_000) async -> String? {
        let ext = url.pathExtension.lowercased()
        var out: String?
        switch ext {
        case "pdf":
            out = PDFDocument(url: url)?.string
            if (out ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let doc = PDFDocument(url: url) {
                out = await ocrPDF(doc)   // a scanned PDF: read the page images
            }
        case "rtf", "rtfd", "doc", "docx", "html", "htm", "odt", "webarchive":
            out = (try? NSAttributedString(url: url, options: [:], documentAttributes: nil))?.string
        case "pages", "numbers", "key":
            // iWork files carry a PDF preview (a package folder, or a zip).
            let inner = url.appendingPathComponent("QuickLook/Preview.pdf")
            if let doc = PDFDocument(url: inner) { out = doc.string }
            else if let data = unzip(url, "QuickLook/Preview.pdf"), let doc = PDFDocument(data: data) { out = doc.string }
        case "xlsx":
            let strings = unzip(url, "xl/sharedStrings.xml").map(xmlText) ?? ""
            let sheets = (1...8).compactMap { unzip(url, "xl/worksheets/sheet\($0).xml").map(xmlText) }.filter { !$0.isEmpty }
            out = ([strings] + sheets).filter { !$0.isEmpty }.joined(separator: "\n\n")
        case "pptx":
            out = (1...80).compactMap { i in unzip(url, "ppt/slides/slide\(i).xml").map { "Slide \(i): " + xmlText($0) } }.joined(separator: "\n")
        case _ where imageTypes.contains(ext):
            if let img = NSImage(contentsOf: url), let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                out = await ScreenContextService.recognizeText(cg)
            }
        default:
            guard let data = try? Data(contentsOf: url), !data.prefix(4096).contains(0) else { return nil }
            out = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
        }
        guard let out, !out.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return String(out.prefix(limit))
    }

    /// An image file as PNG (for vision models), scaled down.
    static func imagePNG(_ url: URL) -> Data? {
        guard imageTypes.contains(url.pathExtension.lowercased()), let img = NSImage(contentsOf: url),
              let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        return ScreenContextService.png(cg, maxSide: 1280)
    }

    private static func ocrPDF(_ doc: PDFDocument) async -> String? {
        var pages: [String] = []
        for i in 0..<min(doc.pageCount, 20) {
            guard let page = doc.page(at: i) else { continue }
            let box = page.bounds(for: .mediaBox)
            let img = page.thumbnail(of: CGSize(width: box.width * 2, height: box.height * 2), for: .mediaBox)
            if let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                pages.append(await ScreenContextService.recognizeText(cg))
            }
        }
        return pages.joined(separator: "\n\n")
    }

    /// One member of a zip file (Office and iWork files are zips).
    private static func unzip(_ url: URL, _ member: String) -> Data? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        p.arguments = ["-p", url.path, member]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return p.terminationStatus == 0 && !data.isEmpty ? data : nil
    }

    /// Text inside XML (cell values, slide text), one run per line-ish.
    private static func xmlText(_ data: Data) -> String {
        let s = String(decoding: data, as: UTF8.self)
            .replacingOccurrences(of: "</a:p>", with: "\n").replacingOccurrences(of: "</row>", with: "\n").replacingOccurrences(of: "</si>", with: "\n")
        let stripped = s.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        return stripped.replacingOccurrences(of: "[ \\t]+", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&apos;", with: "'")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
