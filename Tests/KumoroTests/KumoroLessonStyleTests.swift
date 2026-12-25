import AppKit
import SwiftUI
import Testing
@testable import Kumoro

@Suite struct KumoroLessonStyleTests {
    private typealias Style = KumoroLessonStyle
    private func pick(_ goal: String, model: Style.Picks = .init(), saved: Style.Picks = .init(),
                      last: (String, Style)? = nil, surface: Style.Surface = .sheet) -> Style {
        Style.choose(goal: goal, surface: surface, model: model, saved: saved, last: last.map { (goal: $0.0, style: $0.1) })
    }

    @Test func theTopicDecidesWhenNobodyDoes() {
        #expect(pick("explain how the human heart pumps blood") == Style(paper: .sketchpad, ink: .pencil))
        #expect(pick("how does a four stroke engine work") == Style(paper: .blueprint, ink: .fineliner))
        #expect(pick("teach me the derivative of a function").paper == .grid)
        #expect(Set(Style.Topic.allCases.map { "\($0.looks[0].0)\($0.looks[0].1)" }).count >= 6)
    }

    @Test func whatYouAskForWinsOverEverything() {
        let model = Style.Picks(paper: .blueprint, ink: .fineliner), saved = Style.Picks(paper: .ruled, ink: .classic)
        #expect(pick("explain the engine in pencil on graph paper", model: model, saved: saved) == Style(paper: .grid, ink: .pencil))
        #expect(pick("explain the engine", model: model, saved: saved) == Style(paper: .ruled, ink: .classic))
        #expect(pick("explain the engine", model: .init(paper: .kraft, ink: .sketchbook)) == Style(paper: .kraft, ink: .sketchbook))
        #expect(pick("explain the engine, no pencil", model: .init(ink: .pencil)).ink != .pencil)
        // Naming a pencil as the subject asks for nothing.
        #expect(Style.request(in: "explain how pencils are made").picks == .init())
    }

    @Test func neighboursLookDifferentAndARepeatLooksTheSame() {
        let first = pick("how does the heart work")
        #expect(pick("how do lungs work", last: ("how does the heart work", first)).paper != first.paper)
        #expect(pick("how does the heart work", last: ("how does the heart work", first)) == first)
        #expect(pick("how does the heart work in a different style", last: ("how does the heart work in a different style", first)) != first)
    }

    @Test func marksOverTheScreenNeverGetASheet() {
        #expect(pick("circle the submit button", model: .init(paper: .kraft), surface: .screen).paper == nil)
        #expect(pick("circle the submit button", model: .init(ink: .classic), surface: .screen) == Style(paper: nil, ink: .chalk))
        #expect(pick("draw a cat on my screen", model: .init(ink: .classic), surface: .picture) == Style(paper: nil, ink: .chalk))
    }

    @Test func madeUpStylesAreStillAnError() throws {
        #expect(Style.parse(["blueprint", "paper", "fineliner"]) == .init(paper: .blueprint, ink: .fineliner))
        #expect(Style.parse(["holographic"]) == nil)
        let d = try KumoroLines.parse("m lesson sketchpad pencil", ids: [], final: true)
        #expect(d.paper == .sketchpad && d.ink == .pencil)
        #expect(throws: KumoroParseError.self) { try KumoroLines.parse("m lesson holographic", ids: [], final: true) }
        for paper in KumoroPaper.allCases { #expect(Style.choices(last: nil, settled: false).contains(paper.rawValue), "\(paper)") }
        #expect(Style.choices(last: nil, settled: true).isEmpty)
    }

    /// Every word and line has to read on every paper, whatever colour the artist picked.
    @Test func everythingReadsOnEveryPaper() {
        let colours: [KumoroReadable.RGB] = [.init(0.12, 0.12, 0.12), .init(0.88, 0.19, 0.19), .init(0.1, 0.44, 0.76), .init(0.18, 0.62, 0.27),
                                              .init(1, 0.83, 0.23), .init(1, 1, 1), .init(0.45, 0.45, 0.45)]
        for paper in KumoroPaper.allCases {
            for ink in DrawingStyle.allCases where KumoroLessonStyle.suits(paper, ink) {
                for c in colours {
                    let word = KumoroReadable.contrast(KumoroReadable.word(c, ink, paper), KumoroReadable.backing(ink, paper))
                    let line = KumoroReadable.contrast(KumoroReadable.line(c, ink, paper), paper.tone)
                    #expect(word >= 4.45, "\(ink) words on \(paper): \(word)")
                    #expect(line >= 2.95, "\(ink) lines on \(paper): \(line)")
                }
            }
        }
    }

    /// Set KUMORO_STYLE_PREVIEW to a folder to look at them.
    @MainActor @Test func everyPaperRenders() throws {
        let size = CGSize(width: 500, height: 350)
        let view = LazyVGrid(columns: Array(repeating: GridItem(.fixed(580)), count: 3), spacing: 60) {
            ForEach(KumoroPaper.allCases) { paper in
                let ink = KumoroLessonStyle.pens(for: paper)[0]
                KumoroPaperView(style: paper).frame(width: size.width, height: size.height).overlay {
                    DrawingLayer(shapes: KumoroReadable.fit(Self.sample, ink: ink, paper: paper), viewBox: CGRect(x: 0, y: 0, width: 1000, height: 700),
                                 start: .distantPast, size: size, style: ink, paper: paper)
                }
            }
        }.padding(60).background(Color(white: 0.55))
        let r = ImageRenderer(content: view)
        let image = try #require(r.cgImage)
        #expect(image.width > 1000)
        if let dir = ProcessInfo.processInfo.environment["KUMORO_STYLE_PREVIEW"] {
            let png = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("papers.png"))
        }
    }

    private static let sample = SVGDrawing.parse("""
    <svg viewBox="0 0 1000 700"><text x="60" y="90" font-size="46" fill="#1e1e1e">How the heart pumps</text>
    <path d="M500 250 C420 150 280 220 320 360 C350 470 460 540 500 600 C540 540 650 470 680 360 C720 220 580 150 500 250 Z" fill="#ffc9c9" stroke="#e03131" stroke-width="5"/>
    <path d="M500 260 L500 580" stroke="#1e1e1e" stroke-width="4" fill="none"/>
    <path d="M760 220 L690 300" stroke="#1971c2" stroke-width="4" fill="none"/>
    <text x="700" y="200" font-size="34" fill="#1971c2">to the lungs</text>
    <text x="90" y="420" font-size="34" fill="#e03131">to the body</text>
    <rect x="80" y="560" width="190" height="80" fill="#1e1e1e" stroke="#1e1e1e" stroke-width="3"/></svg>
    """, defaultColor: .black).shapes
}
