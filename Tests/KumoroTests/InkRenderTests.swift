import SwiftUI
import Testing
@testable import Kumoro

@Suite @MainActor struct InkRenderTests {
    static let svg = """
    <svg viewBox="0 0 900 560" xmlns="http://www.w3.org/2000/svg">
    <circle cx="200" cy="200" r="90" stroke="#ff3b30" stroke-width="6" fill="none"/>
    <path d="M 330 200 C 420 120, 520 280, 620 200" stroke="#30d158" stroke-width="6" fill="none"/>
    <path d="M 600 190 L 625 200 L 602 218" stroke="#30d158" stroke-width="6" fill="none"/>
    <rect x="660" y="140" width="180" height="120" rx="14" stroke="#0a84ff" stroke-width="6" fill="#0a84ff" fill-opacity="0.2"/>
    <line x1="120" y1="380" x2="780" y2="400" stroke="#ffd60a" stroke-width="5" stroke-dasharray="14 10"/>
    <path d="M 120 470 Q 300 420 450 470 T 780 470" stroke="#bf5af2" stroke-width="7" fill="none"/>
    <text x="110" y="330" font-size="30" fill="white">Click here to start</text>
    <text x="620" y="320" font-size="30" fill="white">Then export</text>
    </svg>
    """

    @Test func rendersSamples() throws {
        let dir = ProcessInfo.processInfo.environment["INK_OUT"] ?? NSTemporaryDirectory()
        let parsed = SVGDrawing.parse(Self.svg, defaultColor: .white)
        #expect(!parsed.shapes.isEmpty)
        for (name, bg, age, style) in [("dark", Color(white: 0.1), 100.0, DrawingStyle.signature), ("light", Color.white, 100.0, .signature),
                                       ("mid", Color(white: 0.1), 0.9, .signature), ("classic", Color(white: 0.1), 100.0, .classic)] {
            var shapes = parsed.shapes
            if age < 50 { for i in shapes.indices { shapes[i].at = Double(i) * 0.25 } }
            let view = ZStack { bg; DrawingLayer(shapes: shapes, viewBox: parsed.viewBox, start: Date().addingTimeInterval(-age), size: CGSize(width: 900, height: 560), style: style) }
                .frame(width: 900, height: 560)
            let r = ImageRenderer(content: view); r.scale = 2
            let rep = try #require(r.nsImage?.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
            try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir).appendingPathComponent("ink-\(name).png"))
        }
    }
}
