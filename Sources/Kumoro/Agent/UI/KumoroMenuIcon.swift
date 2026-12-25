import AppKit

/// Crisp monochrome template glyph for the macOS menu bar, derived from Kumoro's
/// cloud silhouette and its rounded pointer facing down-left (↙).
enum KumoroMenuBarIcon {
    static func image(listening: Bool = false) -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let img = NSImage(size: size, flipped: true) { rect in
            guard let cg = NSGraphicsContext.current?.cgContext else { return false }
            cg.beginTransparencyLayer(auxiliaryInfo: nil)
            NSColor.labelColor.setFill()
            NSColor.labelColor.setStroke()

            // Simplified three-lobe cloud silhouette tuned for 16–18 pt legibility.
            let cloud = NSBezierPath()
            cloud.appendOval(in: NSRect(x: 1.8, y: 6.4, width: 7.4, height: 7.1))
            cloud.appendOval(in: NSRect(x: 5.0, y: 3.4, width: 8.2, height: 8.0))
            cloud.appendOval(in: NSRect(x: 8.8, y: 6.6, width: 7.2, height: 6.9))
            cloud.append(NSBezierPath(roundedRect: NSRect(x: 4.4, y: 8.8, width: 9.2, height: 4.7), xRadius: 2.0, yRadius: 2.0))
            cloud.fill()

            // Cut out Kumoro's rounded pointer, turned 135° so it faces down-left (↙).
            cg.saveGState()
            cg.setBlendMode(.clear)
            cg.translateBy(x: 9.0, y: 9.1)
            cg.rotate(by: 135 * .pi / 180)
            cg.addPath(KumoroPointer.path(scale: 3.9))
            cg.fillPath()
            cg.restoreGState()

            // Subtle indicator dot when wake-listening or microphone is active.
            if listening {
                let dot = NSBezierPath(ovalIn: NSRect(x: rect.maxX - 3.8, y: 1.6, width: 2.8, height: 2.8))
                dot.fill()
            }
            cg.endTransparencyLayer()
            return true
        }
        img.isTemplate = true
        img.accessibilityDescription = listening ? "Kumoro listening" : "Kumoro"
        return img
    }
}
