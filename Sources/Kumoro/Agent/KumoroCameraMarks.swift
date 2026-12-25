import AVFoundation
import SwiftUI
import Vision

/// Where something is in a frame: 0…1 of it, top-left origin. `tilt` is clockwise, in radians.
struct KumoroSpot: Equatable, Sendable {
    var box: CGRect
    var tilt = 0.0
    var hidden = false
}

/// Something that can be followed from frame to frame. Nil means it's gone for good.
protocol KumoroFollower: AnyObject, Sendable {
    func follow(_ image: CGImage) -> KumoroSpot?
}

/// A face as one point, one width and one angle, measured in frame heights so a tilt keeps its shape.
struct KumoroFace: Equatable {
    var center: CGPoint
    var width: CGFloat
    var tilt: Double

    func near(_ other: KumoroFace) -> CGFloat { hypot(center.x - other.center.x, center.y - other.center.y) }
    /// Part of the way to `next`, to take the shiver out.
    func eased(to next: KumoroFace, by k: CGFloat = 0.6) -> KumoroFace {
        KumoroFace(center: CGPoint(x: center.x + (next.center.x - center.x) * k, y: center.y + (next.center.y - center.y) * k),
                    width: width + (next.width - width) * k, tilt: tilt + (next.tilt - tilt) * Double(k))
    }

    /// Every face in a frame, found on this Mac. Nothing is recognised or kept: only where it is.
    static func all(in image: CGImage) -> [KumoroFace] {
        let request = VNDetectFaceLandmarksRequest()
        try? VNImageRequestHandler(cgImage: image).perform([request])
        let aspect = CGFloat(image.width) / CGFloat(max(1, image.height))
        return (request.results ?? []).map { f in
            let r = f.boundingBox
            func middle(_ eye: VNFaceLandmarkRegion2D?) -> CGPoint? {
                guard let p = eye?.normalizedPoints, !p.isEmpty else { return nil }
                let n = CGFloat(p.count), x = p.reduce(0) { $0 + $1.x } / n, y = p.reduce(0) { $0 + $1.y } / n
                return CGPoint(x: (r.minX + x * r.width) * aspect, y: 1 - (r.minY + y * r.height))
            }
            var tilt = 0.0
            if let a = middle(f.landmarks?.leftEye), let b = middle(f.landmarks?.rightEye) {
                let (l, r) = a.x < b.x ? (a, b) : (b, a)
                tilt = atan2(r.y - l.y, r.x - l.x)
            }
            return KumoroFace(center: CGPoint(x: r.midX * aspect, y: 1 - r.midY), width: r.width * aspect, tilt: tilt)
        }
    }
}

/// Something worn on a face (glasses, a hat): where it sits on that face, whatever the face does next.
struct KumoroFaceAnchor {
    private let offset: CGPoint, size: CGSize
    private let aspect: CGFloat

    init(_ box: CGRect, on face: KumoroFace, aspect: CGFloat) {
        self.aspect = aspect
        let dx = box.midX * aspect - face.center.x, dy = box.midY - face.center.y, c = cos(-face.tilt), s = sin(-face.tilt)
        offset = CGPoint(x: (dx * c - dy * s) / face.width, y: (dx * s + dy * c) / face.width)
        size = CGSize(width: box.width * aspect / face.width, height: box.height / face.width)
    }

    func spot(on face: KumoroFace) -> KumoroSpot {
        let c = cos(face.tilt), s = sin(face.tilt), x = offset.x * face.width, y = offset.y * face.width
        let w = size.width * face.width / aspect, h = size.height * face.width
        return KumoroSpot(box: CGRect(x: (face.center.x + x * c - y * s) / aspect - w / 2, y: face.center.y + x * s + y * c - h / 2, width: w, height: h), tilt: face.tilt)
    }

    /// The face a drawing at `box` belongs to: one it's on, or just above or below (a hat, a bow tie).
    static func face(for box: CGRect, among faces: [KumoroFace], aspect: CGFloat) -> KumoroFace? {
        let p = CGPoint(x: box.midX * aspect, y: box.midY)
        return faces.filter { abs($0.center.x - p.x) < $0.width * 0.9 && abs($0.center.y - p.y) < $0.width * 1.5 }
            .min { hypot($0.center.x - p.x, $0.center.y - p.y) < hypot($1.center.x - p.x, $1.center.y - p.y) }
    }
}

/// Keeps a drawing on a face, through tilts and leaning in, and puts it back when the face returns. With no face there it
/// follows whatever it was drawn on.
final class KumoroWornFollower: KumoroFollower, @unchecked Sendable {
    private let box: CGRect
    private var anchor: KumoroFaceAnchor?
    private var last: KumoroFace?
    private var other: KumoroCameraTracker?

    init(box: CGRect) { self.box = box }

    func follow(_ image: CGImage) -> KumoroSpot? {
        if let other { return other.follow(image) }
        let aspect = CGFloat(image.width) / CGFloat(max(1, image.height)), faces = KumoroFace.all(in: image)
        guard let anchor, let before = last else {
            guard let face = KumoroFaceAnchor.face(for: box, among: faces, aspect: aspect) else {
                let t = KumoroCameraTracker(box: box)
                other = t
                return t.follow(image)
            }
            let a = KumoroFaceAnchor(box, on: face, aspect: aspect)
            anchor = a
            last = face
            return a.spot(on: face)
        }
        guard let next = faces.min(by: { $0.near(before) < $1.near(before) }) else {
            var spot = anchor.spot(on: before)
            spot.hidden = true
            return spot
        }
        let face = next.near(before) > before.width ? next : before.eased(to: next)
        last = face
        return anchor.spot(on: face)
    }
}

/// Follows one thing through the camera's frames, on this Mac (Apple's Vision).
final class KumoroCameraTracker: KumoroFollower, @unchecked Sendable {
    private let handler = VNSequenceRequestHandler()
    private var seen: VNDetectedObjectObservation
    private var misses = 0

    init(box: CGRect) { seen = VNDetectedObjectObservation(boundingBox: Self.flipped(box)) }

    /// Where it is in this frame, or nil once it has been out of sight for a while.
    func follow(_ image: CGImage) -> KumoroSpot? {
        let request = VNTrackObjectRequest(detectedObjectObservation: seen)
        request.trackingLevel = .fast
        try? handler.perform([request], on: image)
        guard let found = request.results?.first as? VNDetectedObjectObservation, found.confidence > 0.3 else {
            misses += 1
            return misses > 8 ? nil : KumoroSpot(box: Self.flipped(seen.boundingBox))
        }
        misses = 0
        seen = found
        return KumoroSpot(box: Self.flipped(found.boundingBox))
    }

    private static func flipped(_ r: CGRect) -> CGRect { CGRect(x: r.minX, y: 1 - r.maxY, width: r.width, height: r.height) }
}

/// What's pointed out on the live view, moving with the thing it's about.
@MainActor @Observable
final class KumoroCameraMarks {
    struct Mark: Identifiable {
        let id: Int
        let label: String
        /// Drawn once where it was first seen, then moved: redrawing the strokes every frame would make them shiver.
        let base: CGRect
        let shapes: [DrawShape]
        var rect: CGRect
        /// Drawn on them (sunglasses, a hat): it stays between questions, and grows and tilts with them.
        var worn = false
        var tilt = 0.0
        var hidden = false
    }
    static let size = CGSize(width: 480, height: 270)
    private(set) var marks: [Mark] = []
    /// Kumoro's own hand in a game.
    var move: String?
    /// Seconds left to hold still for a portrait.
    var count: Int?
    private var next = 0

    /// `box`: 0…1 of a frame `aspect` wide for its height.
    func add(_ box: CGRect, _ label: String, aspect: CGFloat) -> Int {
        next += 1
        let r = Self.place(box, aspect: aspect), colors = KumoroInkBuilder.loopColors
        let color = colors[marks.count % colors.count]
        let ring = KumoroInkBuilder.loop(around: r.insetBy(dx: min(9, r.width / 5), dy: min(7, r.height / 5)))
        // Its name goes right under it, or over it at the bottom of the view: in a view this small, words further off end
        // up on something else.
        let wide = CGFloat(label.count) * 9.5, under = r.maxY + 38 < Self.size.height - 4
        let x = min(max(r.midX - wide / 2, 8), max(8, Self.size.width - wide - 8))
        var name = DrawShape(path: Path(), stroke: nil, width: 0, fill: .white, text: label, textPoint: CGPoint(x: x, y: under ? r.maxY + 34 : max(24, r.minY - 14)),
                             fontSize: 22, anchor: 0, length: CGFloat(label.count) * 12)
        name.bare = true
        let shapes = [DrawShape(path: ring, stroke: color, width: 3, fill: nil, length: KumoroInkBuilder.length(ring)), name]
        marks.append(Mark(id: next, label: label, base: r, shapes: shapes, rect: r))
        return next
    }

    /// A drawing worn at `box`. Nil when nothing in it can be drawn.
    func wear(_ svg: String, at box: CGRect, aspect: CGFloat) -> Int? {
        let r = Self.place(box, aspect: aspect)
        // Ink over an app is see-through unless it says otherwise; dark lenses aren't.
        let solid = svg.replacingOccurrences(of: "<svg ", with: "<svg opacity=\"1\" ", range: svg.range(of: "<svg "))
        let shapes = KumoroInkBuilder.sketch(solid, frame: r, pictureSize: r.size, color: .black)
        guard !shapes.isEmpty else { return nil }
        next += 1
        marks.append(Mark(id: next, label: "Drawing", base: r, shapes: shapes, rect: r, worn: true))
        return next
    }

    func move(_ id: Int, to spot: KumoroSpot?, aspect: CGFloat) {
        guard let i = marks.firstIndex(where: { $0.id == id }) else { return }
        guard let spot else { marks.remove(at: i); return }
        marks[i].rect = Self.place(spot.box, aspect: aspect)
        marks[i].tilt = -spot.tilt           // the view is mirrored
        marks[i].hidden = spot.hidden
    }

    /// `all`: what they're wearing goes too. Returns what's gone.
    @discardableResult
    func clear(all: Bool = true) -> [Int] {
        let gone = marks.filter { all || !$0.worn }.map(\.id)
        marks.removeAll { gone.contains($0.id) }
        move = nil
        return gone
    }

    /// From the frame to the view: it fills the view, and it's mirrored, so what's on your left stays on your left.
    nonisolated static func place(_ box: CGRect, aspect: CGFloat, in size: CGSize = KumoroCameraMarks.size) -> CGRect {
        let k = max(size.width / aspect, size.height)          // the frame's height on screen
        let w = k * aspect, x0 = (size.width - w) / 2, y0 = (size.height - k) / 2
        return CGRect(x: x0 + (1 - box.maxX) * w, y: y0 + box.minY * k, width: box.width * w, height: box.height * k)
    }

    /// From the picture the AI was given to 0…1 of its newest moment: the large one along the bottom.
    nonisolated static func frameBox(_ r: CGRect, picture: CGSize, aspect: CGFloat) -> CGRect? {
        let big = (picture.width / aspect).rounded(), top = picture.height - big
        guard picture.width > 1, big > 1 else { return nil }
        let box = CGRect(x: r.minX / picture.width, y: (r.minY - top) / big, width: r.width / picture.width, height: r.height / big)
            .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        return box.isNull || box.width < 0.01 || box.height < 0.01 ? nil : box
    }
}

/// A drawing in solid colour, as given: glasses want black lenses, not chalk ones.
struct KumoroWornView: View {
    let shapes: [DrawShape]

    var body: some View {
        Canvas { g, _ in
            for s in shapes {
                if let words = s.text {
                    g.draw(Text(words).font(.system(size: s.fontSize, weight: .bold)).foregroundColor(s.fill ?? .white), at: s.textPoint,
                           anchor: [.bottomLeading, .bottom, .bottomTrailing][min(2, max(0, s.anchor))])
                    continue
                }
                if let fill = s.fill { g.fill(s.path, with: .color(fill), style: s.fillStyle) }
                if let stroke = s.stroke { g.stroke(s.path, with: .color(stroke), style: StrokeStyle(lineWidth: s.width, lineCap: .round, lineJoin: .round)) }
            }
        }
        .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
    }
}

struct KumoroCameraMarksView: View {
    let marks: KumoroCameraMarks
    let start: Date

    var body: some View {
        let box = CGRect(origin: .zero, size: KumoroCameraMarks.size)
        ZStack(alignment: .topLeading) {
            ForEach(marks.marks.filter(\.worn)) { m in
                KumoroWornView(shapes: m.shapes)
                    .scaleEffect(m.rect.width / max(1, m.base.width), anchor: UnitPoint(x: m.base.midX / box.width, y: m.base.midY / box.height))
                    .rotationEffect(.radians(m.tilt), anchor: UnitPoint(x: m.base.midX / box.width, y: m.base.midY / box.height))
                    .offset(x: m.rect.midX - m.base.midX, y: m.rect.midY - m.base.midY)
                    .opacity(m.hidden ? 0 : 1)
                    .animation(.linear(duration: 0.08), value: m.rect)
            }
            ForEach(marks.marks.filter { !$0.worn }) { m in
                KumoroChalk(shapes: m.shapes, light: false, viewBox: box, start: start, size: box.size)
                    .offset(x: m.rect.midX - m.base.midX, y: m.rect.midY - m.base.midY)
                    .animation(.linear(duration: 0.12), value: m.rect)
                    .transition(.opacity)
            }
        }
        .frame(width: box.width, height: box.height, alignment: .topLeading)
        .overlay(alignment: .bottomLeading) {
            if let move = marks.move {
                // "✌️ Scissors": the hand large, its word under it.
                let parts = move.split(separator: " ", maxSplits: 1).map(String.init)
                VStack(spacing: 0) {
                    Text(parts[0]).font(.system(size: parts.count > 1 ? 76 : 30, weight: .bold))
                    if parts.count > 1 { Text(parts[1]).font(.title3.weight(.bold)) }
                    Text("Kumoro").font(.caption).opacity(0.8)
                }
                .foregroundStyle(.white).shadow(color: .black.opacity(0.6), radius: 5)
                .padding(14)
                .transition(.scale(scale: 0.4).combined(with: .opacity))
                .accessibilityElement(children: .combine)
            }
        }
        .animation(.spring(duration: 0.25, bounce: 0.35), value: marks.move)
        .allowsHitTesting(false)
    }
}
