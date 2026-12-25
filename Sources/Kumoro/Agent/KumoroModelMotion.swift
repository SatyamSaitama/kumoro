import CoreGraphics
import Foundation
import simd

/// Where every part is at any moment: rest places, looping motion and the taken-apart view. No SceneKit here, so the
/// mechanics can be tested on their own.
struct KumoroModelRig {
    let scene: KumoroModelScene
    let meshes: [KumoroModelMesh]
    /// How far each part goes when the model is fully apart, in its group's coordinates.
    private(set) var spread: [SIMD3<Double>]
    private let parents: [Int?]
    private let tracks: [[KumoroModelTrack]]
    private let cranks: [Int: [(KumoroModelCrank, KumoroModelCrankRole)]]

    /// Triangles beyond which every shape is built with fewer facets.
    static let budget = 160_000

    init(_ scene: KumoroModelScene) {
        self.scene = scene
        var meshes = scene.parts.map { KumoroModelMesh.make($0) }
        let total = meshes.reduce(0) { $0 + $1.triangles }
        if total > Self.budget {
            let detail = max(0.2, (Double(Self.budget) / Double(total)).squareRoot())
            meshes = scene.parts.map { KumoroModelMesh.make($0, detail: detail) }
        }
        self.meshes = meshes
        parents = scene.parts.map { $0.parent.flatMap(scene.index) }
        var tracks = scene.parts.map { _ in [KumoroModelTrack]() }
        var cranks: [Int: [(KumoroModelCrank, KumoroModelCrankRole)]] = [:]
        for t in scene.motion {
            switch t {
            case .slide(let i, _, _), .spin(let i, _, _, _), .grow(let i, _, _, _), .fade(let i, _): tracks[i].append(t)
            case .crank(let c):
                // Several cylinders may share one crank: it's turned once.
                if !(cranks[c.crank] ?? []).contains(where: { $0.1 == .crank }) { cranks[c.crank, default: []].append((c, .crank)) }
                if let r = c.rod { cranks[r, default: []].append((c, .rod)) }
                if let p = c.piston { cranks[p, default: []].append((c, .piston)) }
            }
        }
        self.tracks = tracks
        self.cranks = cranks
        spread = scene.parts.map { $0.apart ?? SIMD3(repeating: 0) }

        // Parts that don't say where they go move straight away from the middle of the whole model.
        let rest = world(phase: 0, apart: 0)
        var boxes: [(min: SIMD3<Double>, max: SIMD3<Double>)?] = scene.parts.indices.map { box($0, rest[$0]) }
        for i in scene.parts.indices.reversed() where parents[i] == nil && scene.parts[i].shape == .group {
            let inside = scene.indices([scene.parts[i].id]).compactMap { boxes[$0] }
            boxes[i] = Self.union(inside)
        }
        guard let all = Self.union(boxes.compactMap { $0 }) else { return }
        let middle = (all.min + all.max) / 2
        for i in scene.parts.indices where parents[i] == nil && scene.parts[i].apart == nil {
            if case .flow = scene.parts[i].shape { continue }
            if let b = boxes[i] { spread[i] = ((b.min + b.max) / 2 - middle) * 0.9 }
        }
    }

    var triangles: Int { meshes.reduce(0) { $0 + $1.triangles } }

    // MARK: places

    /// The part's place in its group.
    func local(_ i: Int, phase: Double, apart: Double) -> simd_double4x4 {
        let p = scene.parts[i]
        var m = simd_double4x4(p.turn)
        m.columns.3 = SIMD4(p.at, 1)
        for t in tracks[i] {
            switch t {
            case .slide(_, let axis, let c): m = Self.move(axis * c.value(phase)) * m
            case .spin(_, let axis, let about, let c):
                m = Self.around(about ?? p.at, simd_double4x4(simd_quatd(angle: c.value(phase) * .pi / 180, axis: axis))) * m
            case .grow(_, let axis, let about, let c):
                let s = simd_max(SIMD3(repeating: 0.04), 1 + axis * c.value(phase))
                m = Self.around(about ?? p.at, simd_double4x4(diagonal: SIMD4(s, 1))) * m
            case .fade, .crank: break
            }
        }
        for (c, role) in cranks[i] ?? [] {
            let centre = scene.parts[c.crank].at
            let a = c.angle(phase)
            // Clockwise seen from the front, with the top at `toward`.
            let turn = { (angle: Double) in simd_double4x4(simd_quatd(angle: -angle, axis: SIMD3(0, 0, 1))) }
            switch role {
            // An offset says where this cylinder's pin is at phase 0; the crank is drawn that way, so it isn't turned by it.
            case .crank: m = Self.around(centre, turn(a - c.offset * .pi / 180)) * m
            case .piston: m = Self.move(-c.toward * c.drop(phase)) * m
            case .rod:
                let top = centre + c.toward * c.radius
                let pin = centre + simd_quatd(angle: -a, axis: SIMD3(0, 0, 1)).act(c.toward) * c.radius
                m = Self.move(pin - top) * Self.around(top, turn(-c.lean(phase))) * m
            }
        }
        return Self.move(spread[i] * apart) * m
    }

    /// Every part's place in the scene. Groups come before what's in them, however they were listed.
    func world(phase: Double, apart: Double) -> [simd_double4x4] {
        var out = [simd_double4x4?](repeating: nil, count: scene.parts.count)
        func find(_ i: Int) -> simd_double4x4 {
            if let m = out[i] { return m }
            let own = local(i, phase: phase, apart: apart)
            let m = parents[i].map { find($0) * own } ?? own
            out[i] = m
            return m
        }
        return scene.parts.indices.map(find)
    }

    func opacity(_ i: Int, phase: Double) -> Double {
        var a = 1.0
        for case .fade(_, let c) in tracks[i] { a *= max(0, min(1, c.value(phase))) }
        return a
    }

    /// Where bead `k` of a flow is, and how big (0 to 1: beads swell in at the start and shrink away at the end).
    static func bead(_ k: Int, of count: Int, phase: Double, during: KumoroModelWindow?) -> (along: Double, size: Double) {
        var s = Double(k) / Double(max(1, count))
        if let during {
            guard let p = during.progress(phase) else { return (0, 0) }
            // The beads enter one behind the other and have all left by the end of the window.
            s = p * 1.6 - s * 0.6
            guard s > 0, s < 1 else { return (0, 0) }
        } else {
            s += phase
            s -= s.rounded(.down)
        }
        return (s, min(1, min(s, 1 - s) / 0.08))
    }

    // MARK: sizes

    static func union(_ boxes: [(min: SIMD3<Double>, max: SIMD3<Double>)]) -> (min: SIMD3<Double>, max: SIMD3<Double>)? {
        guard var out = boxes.first else { return nil }
        for b in boxes { out = (simd_min(out.min, b.min), simd_max(out.max, b.max)) }
        return out
    }

    private func box(_ i: Int, _ m: simd_double4x4) -> (min: SIMD3<Double>, max: SIMD3<Double>)? {
        let c = corners(i, m)
        guard let first = c.first else { return nil }
        return c.reduce((first, first)) { (simd_min($0.0, $1), simd_max($0.1, $1)) }
    }

    /// The corners of a part's box, placed in the scene.
    func corners(_ i: Int, _ m: simd_double4x4) -> [SIMD3<Double>] {
        let b: (min: SIMD3<Double>, max: SIMD3<Double>)
        if case .flow(let path, _, _, _) = scene.parts[i].shape {
            b = path.reduce((path[0], path[0])) { (simd_min($0.0, $1), simd_max($0.1, $1)) }
        } else if let own = meshes[i].bounds { b = own } else { return [] }
        return (0..<8).map { k in
            let p = SIMD3(k & 1 == 0 ? b.min.x : b.max.x, k & 2 == 0 ? b.min.y : b.max.y, k & 4 == 0 ? b.min.z : b.max.z)
            return Self.apply(m, p)
        }
    }

    /// Where a part's label points, in the part's own coordinates.
    func tag(_ i: Int) -> SIMD3<Double> {
        if let t = scene.parts[i].tag { return t }
        switch scene.parts[i].shape {
        case .flow(let path, _, _, _), .pipe(let path, _, _): return path[path.count / 2]
        case .group:
            // A labelled group points at the middle of what it holds.
            let inside = scene.indices([scene.parts[i].id]).subtracting([i])
            let rest = world(phase: 0, apart: 0), back = rest[i].inverse
            guard let b = Self.union(inside.compactMap { box($0, back * rest[$0]) }) else { return .zero }
            return (b.min + b.max) / 2
        default: return meshes[i].bounds.map { ($0.min + $0.max) / 2 } ?? .zero
        }
    }

    // MARK: matrices

    static func move(_ v: SIMD3<Double>) -> simd_double4x4 {
        var m = matrix_identity_double4x4
        m.columns.3 = SIMD4(v, 1)
        return m
    }
    static func around(_ p: SIMD3<Double>, _ m: simd_double4x4) -> simd_double4x4 { move(p) * m * move(-p) }
    static func apply(_ m: simd_double4x4, _ p: SIMD3<Double>) -> SIMD3<Double> {
        let v = m * SIMD4(p, 1)
        return SIMD3(v.x, v.y, v.z)
    }
}

enum KumoroModelCrankRole { case crank, rod, piston }

/// The shared phase over time: loops the whole cycle, or plays one stretch of it, holds a moment and plays it again.
struct KumoroModelClock: Equatable {
    var cycle: Double
    var window: KumoroModelWindow?
    var playing = true
    private var into = 0.0
    static let hold = 0.7

    init(cycle: Double, window: KumoroModelWindow? = nil) { self.cycle = cycle; self.window = window }

    var phase: Double {
        guard let window else { return into - into.rounded(.down) }
        let p = window.start + min(into, window.length)
        return p - p.rounded(.down)
    }
    /// Nothing more will move: held on one moment, or stopped.
    var still: Bool { !playing || window?.length == 0 }

    mutating func advance(_ seconds: Double) {
        guard !still, seconds > 0 else { return }
        into += seconds / cycle
        if let window {
            let whole = window.length + Self.hold / cycle
            if into > whole { into = into.truncatingRemainder(dividingBy: whole) }
        } else { into -= into.rounded(.down) }
    }

    /// Starts a step's stretch. Carries on from here when the step plays the whole cycle, so nothing jumps.
    mutating func play(_ next: KumoroModelWindow?) {
        let now = phase
        window = next
        into = next == nil ? now : 0
        if !playing { settle() }
    }

    /// Stopped (Reduce Motion): shows the most telling moment of a step, the middle of what it would have played.
    mutating func settle() {
        playing = false
        if let window { into = window.length / 2 }
    }
}

/// Where the viewer is, with the maths to go from the scene to the panel.
struct KumoroModelView3D: Equatable {
    static let zooms = 0.5...4.0
    static let fieldOfView = 26.0
    /// A little above and to the right: shows three sides of most things.
    static let home = SIMD2<Double>(28, 16)

    var look = home
    var zoom = 1.0
    var target = SIMD3<Double>(repeating: 0)
    /// How far away the whole model fits (at zoom 1).
    var fit = 10.0

    var distance: Double { fit / zoom }
    var direction: SIMD3<Double> { Self.direction(look) }

    static func direction(_ look: SIMD2<Double>) -> SIMD3<Double> {
        let y = look.x * .pi / 180, p = look.y * .pi / 180
        return SIMD3(sin(y) * cos(p), sin(p), cos(y) * cos(p))
    }

    /// The camera's axes: right, up and toward the viewer.
    static func axes(_ look: SIMD2<Double>) -> (right: SIMD3<Double>, up: SIMD3<Double>, back: SIMD3<Double>) {
        let y = look.x * .pi / 180
        let right = SIMD3(cos(y), 0, -sin(y)), back = direction(look)
        return (right, simd_cross(back, right), back)
    }

    var eye: SIMD3<Double> { target + direction * distance }
    var pose: simd_double4x4 {
        let a = Self.axes(look)
        return simd_double4x4(SIMD4(a.right, 0), SIMD4(a.up, 0), SIMD4(a.back, 0), SIMD4(eye, 1))
    }

    /// A scene point on a panel of `size` (top-left origin). Nil when it's behind the viewer.
    func project(_ p: SIMD3<Double>, in size: CGSize) -> CGPoint? {
        let a = Self.axes(look), v = p - eye
        let depth = -simd_dot(v, a.back)
        guard depth > 1e-6, size.height > 0 else { return nil }
        let s = Double(size.height) / 2 / tan(Self.fieldOfView * .pi / 360) / depth
        return CGPoint(x: Double(size.width) / 2 + simd_dot(v, a.right) * s, y: Double(size.height) / 2 - simd_dot(v, a.up) * s)
    }

    /// How far back the viewer has to be for `points` to fit in `share` of the panel, whichever way it's turned:
    /// dragging the model round never makes it jump in size or leave the sheet.
    static func fit(_ points: [SIMD3<Double>], target: SIMD3<Double>, pitch: Double, aspect: Double, share: CGSize) -> Double {
        let half = tan(fieldOfView * .pi / 360)
        let tx = half * aspect * Double(share.width), ty = half * Double(share.height)
        var d = 1e-3
        for yaw in stride(from: 0.0, to: 360, by: 30) {
            let a = axes(SIMD2(yaw, pitch))
            for p in points {
                let v = p - target
                d = max(d, simd_dot(v, a.back) + max(abs(simd_dot(v, a.right)) / tx, abs(simd_dot(v, a.up)) / ty))
            }
        }
        return d
    }
}

/// Everything about the picture that eases from one step to the next.
struct KumoroModelPose: Equatable {
    var view = KumoroModelView3D()
    var apart = 0.0
    /// Per part: 1 stands out, 0 is normal, -1 steps back.
    var focus: [Double] = []
    /// Per part: 1 there, 0 taken away.
    var shown: [Double] = []

    /// Moves toward `goal` and says whether there's further to go. The same rule at any frame rate, and it can be
    /// given a new goal half way, so a quick Next never waits for the last move.
    mutating func ease(to goal: KumoroModelPose, seconds: Double) -> Bool {
        let k = 1 - exp(-max(0, seconds) / 0.20)
        var moving = false
        func near(_ a: inout Double, _ b: Double, _ close: Double) {
            if abs(b - a) <= close { a = b } else { a += (b - a) * k; moving = true }
        }
        let size = max(goal.view.fit, 1e-6)
        near(&view.look.x, goal.view.look.x, 0.05)
        near(&view.look.y, goal.view.look.y, 0.05)
        near(&view.zoom, goal.view.zoom, 0.001)
        near(&view.fit, goal.view.fit, size * 0.0005)
        for i in 0..<3 { near(&view.target[i], goal.view.target[i], size * 0.0003) }
        near(&apart, goal.apart, 0.001)
        if focus.count != goal.focus.count { focus = goal.focus }
        if shown.count != goal.shown.count { shown = goal.shown }
        for i in focus.indices { near(&focus[i], goal.focus[i], 0.004) }
        for i in shown.indices { near(&shown[i], goal.shown[i], 0.004) }
        return moving
    }

    /// The nearest way round to an angle, so 350° to 10° is a small turn.
    static func nearest(_ angle: Double, from now: Double) -> Double {
        now + (angle - now).remainder(dividingBy: 360)
    }
}

extension KumoroModelRig {
    /// How much of the panel the model may fill; the rest is for its labels, title and note.
    static let share = CGSize(width: 0.62, height: 0.84)

    /// The picture a step asks for. `look` is the angle to keep when the step doesn't name one.
    func pose(_ cue: KumoroModelCue, look: SIMD2<Double>, aspect: Double) -> KumoroModelPose {
        var out = KumoroModelPose()
        let hide = scene.indices(cue.hide), show = scene.indices(cue.show).subtracting(hide), on = scene.indices(cue.on)
        out.shown = scene.parts.indices.map { hide.contains($0) ? 0 : 1 }
        out.focus = scene.parts.indices.map { show.isEmpty ? 0 : show.contains($0) ? 1 : -1 }
        out.apart = cue.apart
        out.view.look = cue.look ?? look
        // The model as it is through the cycle, so a piston at the top doesn't leave the picture.
        var all: [SIMD3<Double>] = [], part: [SIMD3<Double>] = []
        let moments = scene.motion.isEmpty ? [0] : [0, 0.125, 0.25, 0.375, 0.5, 0.625, 0.75, 0.875]
        for phase in moments {
            let m = world(phase: phase, apart: cue.apart)
            for i in scene.parts.indices {
                let c = corners(i, m[i])
                all += c
                if on.contains(i) { part += c }
            }
        }
        func middle(_ p: [SIMD3<Double>]) -> SIMD3<Double>? {
            guard let f = p.first else { return nil }
            let b = p.reduce((f, f)) { (simd_min($0.0, $1), simd_max($0.1, $1)) }
            return (b.0 + b.1) / 2
        }
        let centre = middle(all) ?? .zero
        out.view.fit = KumoroModelView3D.fit(all, target: centre, pitch: out.view.look.y, aspect: aspect, share: Self.share)
        out.view.target = middle(part) ?? centre
        out.view.zoom = cue.zoom ?? (part.isEmpty ? 1 : 1.6)
        return out
    }
}
