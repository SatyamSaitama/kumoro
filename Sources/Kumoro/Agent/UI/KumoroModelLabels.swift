import AppKit
import simd

/// Places the model's labels like callouts in a textbook: in a column each side, in the order of what they point at,
/// each joined to its part by a line. They're drawn flat on the panel, so they always face you and stay one size.
enum KumoroModelLabels {
    struct Item: Equatable {
        var id: String
        /// What it points at, in panel points.
        var anchor: CGPoint
        var size: CGSize
    }
    struct Placed: Equatable {
        var id: String
        var frame: CGRect
        var left: Bool
    }
    static let gap: CGFloat = 7
    /// More than this at once is a wall of words; the first ones in the scene win.
    static let most = 14

    /// `model`: where the model is on the panel. `before`: the side each label was on, kept unless its part has
    /// clearly crossed over, so labels don't flicker from side to side while the model turns.
    static func layout(_ items: [Item], in bounds: CGRect, model: CGRect, before: [String: Bool] = [:]) -> [Placed] {
        guard bounds.width > 0, bounds.height > 0 else { return [] }
        let middle = model.isNull || model.isEmpty ? bounds.midX : min(max(model.midX, bounds.minX), bounds.maxX)
        let slack = bounds.width * 0.04
        var sides: (left: [Item], right: [Item]) = ([], [])
        for i in items.prefix(most) {
            var left = i.anchor.x < middle
            if let was = before[i.id], abs(i.anchor.x - middle) < slack { left = was }
            if left { sides.left.append(i) } else { sides.right.append(i) }
        }
        // A side with no room left hands over the ones nearest the middle.
        func tall(_ s: [Item]) -> CGFloat { s.reduce(0) { $0 + $1.size.height + gap } - gap }
        func move(_ from: inout [Item], _ to: inout [Item]) {
            while tall(from) > bounds.height, tall(from) > tall(to),
                  let k = from.indices.min(by: { abs(from[$0].anchor.x - middle) < abs(from[$1].anchor.x - middle) }) { to.append(from.remove(at: k)) }
        }
        move(&sides.left, &sides.right)
        move(&sides.right, &sides.left)
        return column(sides.left, left: true, bounds, model) + column(sides.right, left: false, bounds, model)
    }

    private static func column(_ items: [Item], left: Bool, _ bounds: CGRect, _ model: CGRect) -> [Placed] {
        let sorted = items.sorted { ($0.anchor.y, $0.id) < ($1.anchor.y, $1.id) }
        guard !sorted.isEmpty else { return [] }
        let tall = sorted.reduce(0) { $0 + $1.size.height }
        let room = sorted.count > 1 ? min(gap, max(0, (bounds.height - tall) / CGFloat(sorted.count - 1))) : 0
        // Each label wants to sit level with its part. Ones that would overlap become a block, centred on what its
        // members want, which moves everyone as little as possible.
        var blocks: [(top: CGFloat, height: CGFloat, wants: [CGFloat], count: Int)] = []
        for i in sorted {
            var b = (top: i.anchor.y - i.size.height / 2, height: i.size.height, wants: [i.anchor.y - i.size.height / 2], count: 1)
            b.top = min(max(b.top, bounds.minY), bounds.maxY - b.height)
            while let last = blocks.last, last.top + last.height + room > b.top {
                blocks.removeLast()
                let wants = last.wants + b.wants.map { $0 - last.height - room }
                b = (0, last.height + room + b.height, wants, last.count + b.count)
                let mean = wants.reduce(0, +) / CGFloat(wants.count)
                b.top = max(bounds.minY, min(mean, bounds.maxY - b.height))
            }
            blocks.append(b)
        }
        var out: [Placed] = [], k = 0
        for b in blocks {
            var y = b.top
            for _ in 0..<b.count {
                let i = sorted[k]
                k += 1
                // Close to the model when there's room, never off the panel.
                let x = left ? min(max(bounds.minX, model.minX - 26 - i.size.width), bounds.maxX - i.size.width)
                             : max(min(bounds.maxX - i.size.width, model.maxX + 26), bounds.minX)
                out.append(Placed(id: i.id, frame: CGRect(origin: CGPoint(x: x, y: y), size: i.size), left: left))
                y += i.size.height + room
            }
        }
        return out
    }
}

/// Draws the labels and their lines, in the handwriting the rest of the lesson uses.
@MainActor
enum KumoroModelInk {
    struct Line {
        var text: NSAttributedString
        var frame: CGRect
        var left: Bool
        var tip: CGPoint
        /// 1: the step is about this part.
        var focus: Double
        var opacity: Double
    }
    static let padding = CGSize(width: 9, height: 4)

    static func font(_ size: CGFloat) -> NSFont {
        InkStroke.handFont.flatMap { NSFont(name: $0, size: size) } ?? .systemFont(ofSize: size * 0.9, weight: .medium)
    }

    static func text(_ s: String, size: CGFloat) -> NSAttributedString {
        NSAttributedString(string: s, attributes: [.font: font(size), .foregroundColor: NSColor(calibratedWhite: 0.12, alpha: 1)])
    }

    static func size(_ t: NSAttributedString) -> CGSize {
        let s = t.size()
        return CGSize(width: ceil(s.width) + padding.width * 2, height: ceil(s.height) + padding.height * 2)
    }

    /// Into the current graphics context, flipped (top-left origin).
    static func draw(_ lines: [Line]) {
        let accent = KumoroModelStage.color(KumoroModelStage.accent), ink = KumoroModelStage.color(KumoroModelStage.ink)
        // Lines first, so none crosses a word.
        for l in lines where l.opacity > 0.02 {
            let from = CGPoint(x: l.left ? l.frame.maxX : l.frame.minX, y: l.frame.midY)
            let reach = l.tip.x - from.x
            let p = NSBezierPath()
            p.move(to: from)
            p.curve(to: l.tip, controlPoint1: CGPoint(x: from.x + reach * 0.45, y: from.y), controlPoint2: CGPoint(x: from.x + reach * 0.7, y: l.tip.y + (from.y - l.tip.y) * 0.25))
            p.lineCapStyle = .round
            // A pale edge under the line keeps it readable over a dark part or a dark sheet.
            NSColor(calibratedWhite: 1, alpha: 0.75 * l.opacity).setStroke()
            p.lineWidth = 3.6
            p.stroke()
            let pen = (l.focus > 0.5 ? accent : ink).withAlphaComponent(l.opacity * 0.9)
            pen.setStroke()
            p.lineWidth = 1.5
            p.stroke()
            NSColor(calibratedWhite: 1, alpha: 0.85 * l.opacity).setFill()
            NSBezierPath(ovalIn: CGRect(x: l.tip.x - 4.2, y: l.tip.y - 4.2, width: 8.4, height: 8.4)).fill()
            pen.setFill()
            NSBezierPath(ovalIn: CGRect(x: l.tip.x - 2.8, y: l.tip.y - 2.8, width: 5.6, height: 5.6)).fill()
        }
        for l in lines where l.opacity > 0.02 {
            let note = NSBezierPath(roundedRect: l.frame, xRadius: 5, yRadius: 5)
            NSColor(calibratedRed: 1, green: 0.992, blue: 0.965, alpha: 0.94 * l.opacity).setFill()
            note.fill()
            (l.focus > 0.5 ? accent : ink).withAlphaComponent((l.focus > 0.5 ? 0.9 : 0.28) * l.opacity).setStroke()
            note.lineWidth = l.focus > 0.5 ? 1.6 : 1
            note.stroke()
            let at = CGPoint(x: l.frame.minX + padding.width, y: l.frame.minY + padding.height)
            if l.opacity > 0.98 { l.text.draw(at: at); continue }
            let faint = NSMutableAttributedString(attributedString: l.text)
            faint.addAttribute(.foregroundColor, value: NSColor(calibratedWhite: 0.12, alpha: l.opacity), range: NSRange(location: 0, length: faint.length))
            faint.draw(at: at)
        }
    }
}

/// Which labels are up, where they sit and what they point at, from one frame to the next.
@MainActor
final class KumoroModelCallouts {
    private struct Tag { var part: Int; var id: String; var text: NSAttributedString; var size: CGSize }
    private let rig: KumoroModelRig
    private let tags: [Tag]
    private var sides: [String: Bool] = [:]
    private var frames: [String: CGRect] = [:]
    private var goal: KumoroModelPose?
    private var wanted: [String: CGRect] = [:]
    private var size = CGSize.zero

    /// Room kept clear for the title above and the note and buttons below.
    static func area(_ size: CGSize) -> CGRect {
        CGRect(x: 14, y: 56, width: max(0, size.width - 28), height: max(0, size.height - 56 - 58))
    }

    init(_ rig: KumoroModelRig, fontSize: CGFloat = 19) {
        self.rig = rig
        tags = rig.scene.parts.enumerated().compactMap { i, p in
            guard let label = p.label else { return nil }
            let t = KumoroModelInk.text(label, size: fontSize)
            return Tag(part: i, id: p.id, text: t, size: KumoroModelInk.size(t))
        }
    }

    /// Labels sit where their part spends the cycle on average, so they stay still to be read while the line's end
    /// follows the part.
    private func settle(_ goal: KumoroModelPose, _ size: CGSize) {
        let up = tags.filter { goal.shown[$0.part] > 0.5 && goal.focus[$0.part] >= 0 }
        let moments = rig.scene.motion.isEmpty ? [0] : [0, 0.25, 0.5, 0.75]
        let places = moments.map { rig.world(phase: $0, apart: goal.apart) }
        var model = CGRect.null
        for i in rig.scene.parts.indices where goal.shown[i] > 0.5 {
            for c in rig.corners(i, places[0][i]) {
                if let p = goal.view.project(c, in: size) { model = model.union(CGRect(origin: p, size: CGSize(width: 0.1, height: 0.1))) }
            }
        }
        let items = up.compactMap { t -> KumoroModelLabels.Item? in
            let own = rig.tag(t.part)
            let mean = places.reduce(SIMD3<Double>.zero) { $0 + KumoroModelRig.apply($1[t.part], own) } / Double(places.count)
            return goal.view.project(mean, in: size).map { .init(id: t.id, anchor: $0, size: t.size) }
        }
        let placed = KumoroModelLabels.layout(items, in: Self.area(size), model: model, before: sides)
        sides = Dictionary(placed.map { ($0.id, $0.left) }) { a, _ in a }
        wanted = Dictionary(placed.map { ($0.id, $0.frame) }) { a, _ in a }
    }

    /// The labels to draw now, and whether any is still on its way.
    func lines(_ pose: KumoroModelPose, goal: KumoroModelPose, phase: Double, in size: CGSize, seconds: Double) -> (lines: [KumoroModelInk.Line], moving: Bool) {
        guard goal.shown.count == rig.scene.parts.count, pose.focus.count == goal.focus.count, size.width > 1 else { return ([], false) }
        if self.goal != goal || self.size != size { settle(goal, size); self.goal = goal; self.size = size }
        let places = rig.world(phase: phase, apart: pose.apart)
        let k = CGFloat(1 - exp(-max(0, seconds) / 0.12))
        var moving = false
        let out = tags.compactMap { t -> KumoroModelInk.Line? in
            let opacity = min(1, 1 + pose.focus[t.part]) * pose.shown[t.part]
            guard let want = wanted[t.id] ?? frames[t.id], opacity > 0.02 else { frames[t.id] = nil; return nil }
            var f = frames[t.id] ?? want
            if abs(f.minX - want.minX) + abs(f.minY - want.minY) > 0.5 {
                f.origin.x += (want.minX - f.minX) * k
                f.origin.y += (want.minY - f.minY) * k
                moving = true
            } else { f = want }
            frames[t.id] = f
            guard let tip = pose.view.project(KumoroModelRig.apply(places[t.part], rig.tag(t.part)), in: size) else { return nil }
            return .init(text: t.text, frame: f, left: f.midX < tip.x, tip: tip, focus: max(0, pose.focus[t.part]), opacity: opacity)
        }
        return (out, moving)
    }
}
