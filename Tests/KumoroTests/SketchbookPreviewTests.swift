import AppKit
import SwiftUI
import Testing
@testable import Kumoro

/// Renders the Sketchbook pen to a PNG for a look by eye. Only runs with KUMORO_RENDER=/path/to/out.png.
@Suite struct SketchbookPreviewTests {
    @MainActor @Test func rendersSketchbookPreview() throws {
        guard let out = ProcessInfo.processInfo.environment["KUMORO_RENDER"] else { return }
        let size = CGSize(width: 1400, height: 820)
        let marks = [
            KumoroOverlayMark(kind: .step, rect: CGRect(x: 120, y: 120, width: 110, height: 30), text: "Click Export", number: 1),
            KumoroOverlayMark(kind: .highlight, rect: CGRect(x: 120, y: 260, width: 300, height: 18), text: nil),
            KumoroOverlayMark(kind: .arrow, rect: CGRect(x: 520, y: 380, width: 120, height: 30), text: "This one"),
            KumoroOverlayMark(kind: .check, rect: CGRect(x: 120, y: 470, width: 160, height: 24), text: nil),
            KumoroOverlayMark(kind: .underline, rect: CGRect(x: 120, y: 560, width: 240, height: 22), text: nil),
        ]
        var shapes = KumoroInkBuilder.shapes(marks, accent: Palette.cursor[0].color)
        let svg = ##"""
        <svg viewBox="0 0 1400 820">
          <circle cx="1180" cy="150" r="60" stroke="#FFD166" stroke-width="6" fill="#FFD166" fill-opacity="0.3"/>
          <path d="M860 520 L1010 400 L1160 520 Z" stroke="#FF4D6D" stroke-width="6" fill="#FF4D6D" fill-opacity="0.25"/>
          <rect x="880" y="520" width="260" height="180" stroke="#4CC9F0" stroke-width="6" fill="#4CC9F0" fill-opacity="0.2"/>
          <rect x="985" y="600" width="50" height="100" stroke="#06D6A0" stroke-width="5"/>
          <text x="1010" y="770" font-size="28" text-anchor="middle" fill="#FFFFFF">Our house</text>
        </svg>
        """##
        shapes += KumoroInkBuilder.sketch(svg, frame: CGRect(origin: .zero, size: size), pictureSize: size, color: .white)
        for i in shapes.indices { shapes[i].at = nil }
        let view = ZStack(alignment: .topLeading) {
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(0..<16, id: \.self) { i in
                        RoundedRectangle(cornerRadius: 3).fill(Color.gray.opacity(0.25)).frame(width: CGFloat(260 + (i * 53) % 300), height: 12)
                    }
                }.padding(60).frame(width: 700, height: size.height, alignment: .topLeading).background(Color.white)
                Color(red: 0.11, green: 0.12, blue: 0.15).frame(width: 700, height: size.height)
            }
            DrawingLayer(shapes: shapes, viewBox: CGRect(origin: .zero, size: size), start: .distantPast, size: size,
                         style: DrawingStyle(rawValue: ProcessInfo.processInfo.environment["KUMORO_RENDER_STYLE"] ?? "") ?? .sketchbook)
        }.frame(width: size.width, height: size.height)
        let r = ImageRenderer(content: view)
        r.scale = 1
        let cg = try #require(r.cgImage)
        let rep = NSBitmapImageRep(cgImage: cg)
        try #require(rep.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: out))
    }

    /// A lesson sheet with real assets on it. Only runs with KUMORO_RENDER_LESSON=/path/to/out.png.
    @MainActor @Test func rendersLessonSheetPreview() throws {
        guard let out = ProcessInfo.processInfo.environment["KUMORO_RENDER_LESSON"] else { return }
        let size = CGSize(width: 1200, height: 840)
        let paper = KumoroPaper(rawValue: ProcessInfo.processInfo.environment["KUMORO_RENDER_PAPER"] ?? "") ?? .ruled
        let svg = ##"""
        <svg viewBox="0 0 1000 700">
          <text x="500" y="70" font-size="40" text-anchor="middle" fill="#1e1e1e">How a web page loads</text>
          <asset name="lucide:monitor-smartphone" x="80" y="150" size="120" color="#1971c2"/>
          <text x="140" y="310" font-size="24" text-anchor="middle" fill="#1971c2">Your browser</text>
          <path d="M230 210 L400 210" stroke="#1e1e1e" stroke-width="4"/><path d="M385 198 L402 210 L385 222" stroke="#1e1e1e" stroke-width="4" fill="none"/>
          <asset name="lucide:server" x="420" y="150" size="120" color="#2f9e44"/>
          <text x="480" y="310" font-size="24" text-anchor="middle" fill="#2f9e44">Web server</text>
          <path d="M570 210 L740 210" stroke="#1e1e1e" stroke-width="4"/><path d="M725 198 L742 210 L725 222" stroke="#1e1e1e" stroke-width="4" fill="none"/>
          <asset name="lucide:database" x="760" y="150" size="120" color="#9c36b5"/>
          <text x="820" y="310" font-size="24" text-anchor="middle" fill="#9c36b5">Database</text>
          <asset name="healthicons:heart-organ" x="120" y="420" size="110" color="#e03131"/>
          <text x="175" y="560" font-size="22" text-anchor="middle" fill="#e03131">healthicons</text>
          <asset name="bioicons:\##(try #require(KumoroAssets.items("bioicons").keys.sorted().first { $0.contains("cell") || $0.contains("virus") }))" x="420" y="400" size="150"/>
          <text x="495" y="580" font-size="22" text-anchor="middle" fill="#1e1e1e">bioicons</text>
          <rect x="700" y="420" width="220" height="120" rx="14" stroke="#f08c00" stroke-width="4" fill="#ffec99" fill-opacity="0.5"/>
          <text x="810" y="490" font-size="26" text-anchor="middle" fill="#1e1e1e">Page appears!</text>
        </svg>
        """##
        let sheet = CGRect(x: 50, y: 40, width: 1100, height: 770)
        var shapes = KumoroInkBuilder.sketch(KumoroAssets.expand(svg), frame: sheet, pictureSize: CGSize(width: 1000, height: 700),
                                              color: KumoroInkBuilder.paperInk)
        for i in shapes.indices { shapes[i].at = nil }
        let view = ZStack(alignment: .topLeading) {
            Color(red: 0.16, green: 0.18, blue: 0.22)
            KumoroPaperView(style: paper).frame(width: sheet.width, height: sheet.height).offset(x: sheet.minX, y: sheet.minY)
            DrawingLayer(shapes: shapes, viewBox: CGRect(origin: .zero, size: size), start: .distantPast, size: size,
                         style: DrawingStyle(rawValue: ProcessInfo.processInfo.environment["KUMORO_RENDER_STYLE"] ?? "") ?? .sketchbook)
        }.frame(width: size.width, height: size.height)
        let r = ImageRenderer(content: view)
        r.scale = 1
        let cg = try #require(r.cgImage)
        try #require(NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: out))
    }
}
