import AppKit
import SwiftUI
import Testing
@testable import Kumoro

@Suite struct BlossomCursorTests {
    @Test func blossomIsAChoice() {
        #expect(CursorStyle.allCases.contains(.blossom))
        #expect(CursorStyle.blossom.title == "Blossom")
    }

    @MainActor @Test func drawsSomething() throws {
        let view = HStack(spacing: 24) {
            ForEach(0..<Palette.cursor.count, id: \.self) { i in
                CursorGlyph(style: .blossom, color: Palette.cursor[i].color, animated: false).frame(width: 60, height: 60)
            }
        }
        .padding(24).background(Color(white: 0.18))
        let r = ImageRenderer(content: view)
        r.scale = 2
        let image = try #require(r.nsImage)
        #expect(image.size.width > 100)
        if let dir = ProcessInfo.processInfo.environment["BLOSSOM_PREVIEW_DIR"],
           let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            try png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("blossom-cursor.png"))
        }
    }
}

@Suite struct KumoroAgentCursorTests {
    @Test func showsOnlyWhileKumoroDrivesThePointer() {
        #expect(KumoroAgentCursor.shows(phase: .working, pausedForUser: false, style: .blossom))
        #expect(!KumoroAgentCursor.shows(phase: .working, pausedForUser: true, style: .blossom))   // it's your pointer then
        #expect(!KumoroAgentCursor.shows(phase: .listening, pausedForUser: false, style: .blossom))
        #expect(!KumoroAgentCursor.shows(phase: .working, pausedForUser: false, style: .dart))
    }
}

@Suite struct KumoroPointerMarkTests {
    @Test func pointerIsClosedAndTipIsFarthest() {
        let p = KumoroPointer.path(scale: 10)
        let box = p.boundingBox
        #expect(box.maxX > 7.5 && box.maxX <= 9.5)  // the tip, rounded a little
        #expect(box.minX > -7.3 && box.minX < -5)
        #expect(abs(box.midY) < 0.2)               // about symmetric on its axis
        #expect(box.maxX > -box.minX)               // the tip reaches farther than the back
    }

    @MainActor @Test func arrowLeavesALighterShadowBehind() throws {
        func middle(away: Bool) throws -> CGFloat {
            let r = ImageRenderer(content: KumoroOrb(phase: .ready, size: 120, arrowAway: away))
            let bitmap = NSBitmapImageRep(cgImage: try #require(r.cgImage))
            return try #require(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2 + 5)?.usingColorSpace(.deviceRGB)).blueComponent
        }
        let home = try middle(away: false), away = try middle(away: true)
        #expect(away > home + 0.03)  // a shadow, not the arrow itself
        #expect(away < 0.85)         // and not an empty orb
    }

    @MainActor @Test func orbAndMenuIconRender() throws {
        let view = HStack(spacing: 30) {
            KumoroOrb(phase: .ready, size: 120)
            KumoroOrb(phase: .working, size: 120)
            KumoroOrb(phase: .working, size: 120, arrowAway: true)
            KumoroOrb(phase: .working, size: 46, arrowAway: true)
            Image(nsImage: KumoroMenuBarIcon.image()).resizable().frame(width: 72, height: 72)
        }
        .padding(30).background(Color(white: 0.85))
        let r = ImageRenderer(content: view)
        r.scale = 2
        let image = try #require(r.nsImage)
        #expect(image.size.width > 200)
        if let dir = ProcessInfo.processInfo.environment["BLOSSOM_PREVIEW_DIR"],
           let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            try png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("orb-preview.png"))
        }
    }
}
