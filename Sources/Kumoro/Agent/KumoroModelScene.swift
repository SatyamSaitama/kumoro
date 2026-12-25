import CoreGraphics
import Foundation
import simd

// A lesson can show a thing as a 3D model you can turn: an engine, a heart, a molecule. The teacher model writes the
// scene as compact JSON made only of the shapes below. Nothing in it is code, a file or a link, so the worst a bad
// reply can do is not be shown, and then the lesson is drawn as usual.

/// The whole model: its parts, how they move, and one shared clock.
struct KumoroModelScene: Equatable {
    var title = ""
    /// Seconds for the shared phase to go once from 0 to 1. Every moving part follows this one phase, so parts that
    /// belong together (piston, crank, valves) can't drift apart.
    var cycle = 4.0
    var parts: [KumoroModelPart] = []
    var motion: [KumoroModelTrack] = []
    /// Where it stands on the lesson sheet, in the lesson's viewBox. Nil: the whole sheet.
    var region: CGRect? = nil
    /// What was left out or changed while reading it (for the log).
    var notes: [String] = []

    func index(_ id: String) -> Int? { parts.firstIndex { $0.id == id } }

    /// The named parts and everything inside them (naming a group means all of it).
    func indices(_ ids: [String]) -> Set<Int> {
        var out = Set(ids.compactMap(index))
        var grew = !out.isEmpty
        while grew {
            grew = false
            for (i, p) in parts.enumerated() where !out.contains(i) {
                if let parent = p.parent.flatMap(index), out.contains(parent) { out.insert(i); grew = true }
            }
        }
        return out
    }
}

/// One part: a shape, where it is in its group, and how it looks.
struct KumoroModelPart: Equatable {
    enum Shape: Equatable {
        /// No shape of its own: holds other parts, so they move together.
        case group
        case box(size: SIMD3<Double>, round: Double)
        case cylinder(r: Double, h: Double)
        case tube(r: Double, hole: Double, h: Double)
        case cone(r: Double, top: Double, h: Double)
        case sphere(SIMD3<Double>, wall: Double)
        case capsule(r: Double, h: Double)
        case torus(r: Double, thick: Double)
        /// (radius, height) points turned round the y axis.
        case lathe([SIMD2<Double>], smooth: Bool)
        /// A flat outline given a thickness along z: a cam, a bracket, a valve flap.
        case plate([SIMD2<Double>], h: Double, smooth: Bool)
        /// A smooth tube along a path; one radius per point, `hole` as a share of the radius (0: solid).
        case pipe([SIMD3<Double>], r: [Double], hole: Double)
        /// Balls (x, y, z, radius) melted into one soft body; `wall` makes it hollow.
        case blob([SIMD4<Double>], wall: Double)
        /// Beads running along a path: blood, air, coolant. `during` limits them to part of the cycle.
        case flow([SIMD3<Double>], r: Double, count: Int, during: KumoroModelWindow?)
    }
    enum Material: String, CaseIterable { case metal, plastic, glass, tissue, rubber }
    /// Takes away the part of a shape beyond a plane, in the same coordinates as `at`: "z>0.2".
    struct Cut: Equatable {
        var axis: Int
        var above: Bool
        var at: Double
    }

    var id: String
    var parent: String? = nil
    var shape: Shape
    var material = Material.plastic
    var color = SIMD3<Double>(0.62, 0.68, 0.75)
    var alpha = 1.0
    var at = SIMD3<Double>(repeating: 0)
    var turn = simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)
    var label: String? = nil
    /// Where the label's line ends, in the part's own coordinates. Nil: its middle.
    var tag: SIMD3<Double>? = nil
    /// How far it moves when the model is taken apart. Nil: straight away from the middle.
    var apart: SIMD3<Double>? = nil
    /// With two cuts, only the piece beyond both goes (a quarter cutaway).
    var cuts: [Cut] = []
    /// Facets round the axis; nil picks enough to look round. 6 makes a hex nut.
    var sides: Int? = nil
}

/// A stretch of the shared phase. It may run past 1 (0.9 to 0.1 is the last tenth and the first).
struct KumoroModelWindow: Equatable {
    var start: Double
    var length: Double

    /// How far through the window `phase` is (0 to 1), or nil outside it.
    func progress(_ phase: Double) -> Double? {
        guard length > 0 else { return nil }
        let p = phase - start
        let into = p - p.rounded(.down)
        return into <= length ? into / length : nil
    }
}

/// How one part moves with the shared phase.
enum KumoroModelTrack: Equatable {
    /// Moves along an axis by the curve's value.
    case slide(part: Int, axis: SIMD3<Double>, KumoroModelCurve)
    /// Turns round an axis, in degrees; `about` is the pivot (nil: where the part sits).
    case spin(part: Int, axis: SIMD3<Double>, about: SIMD3<Double>?, KumoroModelCurve)
    /// Swells or shrinks: each axis is scaled by 1 + axis × value.
    case grow(part: Int, axis: SIMD3<Double>, about: SIMD3<Double>?, KumoroModelCurve)
    /// Fades in and out (0 gone, 1 there): a spark, a burning mixture.
    case fade(part: Int, KumoroModelCurve)
    /// A crank, its connecting rod and its piston, worked out exactly (keys can only approximate them).
    case crank(KumoroModelCrank)
}

/// A value over the phase: either steady turning, or keys joined smoothly and round the loop.
struct KumoroModelCurve: Equatable {
    /// (phase, value), sorted, phases different.
    var keys: [SIMD2<Double>] = []
    /// Whole turns per cycle, instead of keys.
    var turns: Double? = nil

    func value(_ phase: Double) -> Double {
        let p = phase - phase.rounded(.down)
        if let turns { return 360 * turns * p }
        guard keys.count > 1 else { return keys.first?.y ?? 0 }
        let n = keys.count
        func key(_ i: Int) -> SIMD2<Double> {
            let turn = Int((Double(i) / Double(n)).rounded(.down)), k = keys[i - turn * n]
            return SIMD2(k.x + Double(turn), k.y)
        }
        var i = (keys.lastIndex { $0.x <= p } ?? -1)
        if i < 0 { i = -1 }
        let a = key(i), b = key(i + 1)
        let h = b.x - a.x
        guard h > 1e-9 else { return b.y }
        // Monotone cubic: smooth through every key, and never past one, so a valve can't dip below closed.
        func slope(_ j: Int) -> Double {
            let p0 = key(j - 1), p1 = key(j), p2 = key(j + 1)
            let h0 = max(1e-9, p1.x - p0.x), h1 = max(1e-9, p2.x - p1.x)
            let d0 = (p1.y - p0.y) / h0, d1 = (p2.y - p1.y) / h1
            guard d0 * d1 > 0 else { return 0 }
            let w0 = 2 * h1 + h0, w1 = h1 + 2 * h0
            return (w0 + w1) / (w0 / d0 + w1 / d1)
        }
        let t = (p - a.x) / h, t2 = t * t, t3 = t2 * t
        return (2 * t3 - 3 * t2 + 1) * a.y + (t3 - 2 * t2 + t) * h * slope(i)
            + (3 * t2 - 2 * t3) * b.y + (t3 - t2) * h * slope(i + 1)
    }
}

/// Turning into sliding. The piston and rod are placed as they are at top dead centre (crank pin nearest the piston),
/// the crank as it is at phase 0.
struct KumoroModelCrank: Equatable {
    var crank: Int
    var rod: Int?
    var piston: Int?
    /// Crank centre to crank pin, and crank pin to piston pin.
    var radius: Double
    var length: Double
    /// Turns per cycle, and how far ahead this cylinder's crank pin is (degrees).
    var turns = 1.0
    var offset = 0.0
    /// The way the piston goes from the crank, in the plane the crank turns in.
    var toward = SIMD3<Double>(0, 1, 0)

    func angle(_ phase: Double) -> Double { (360 * turns * phase + offset) * .pi / 180 }

    /// Crank centre to piston pin along the bore.
    func reach(_ angle: Double) -> Double {
        let side = radius * sin(angle)
        return radius * cos(angle) + max(0, length * length - side * side).squareRoot()
    }
    /// How far the piston has come down from the top.
    func drop(_ phase: Double) -> Double { radius + length - reach(angle(phase)) }
    /// The rod's lean from the bore, in radians.
    func lean(_ phase: Double) -> Double { asin(max(-1, min(1, radius * sin(angle(phase)) / length))) }
}

/// What one step of the lesson does to the model. Each is complete in itself, so Back lands in the right place.
struct KumoroModelCue: Equatable {
    /// Parts that stand out; the rest step back. Empty: everything looks normal.
    var show: [String] = []
    /// Parts taken away for this step (a casing, to see inside).
    var hide: [String] = []
    /// Degrees round (0 front, 90 from the right, 180 back) and up (90 from above). Nil: as it was.
    var look: SIMD2<Double>? = nil
    /// What the view centres on, and how much closer than the whole model.
    var on: [String] = []
    var zoom: Double? = nil
    /// 0 together, 1 taken fully apart.
    var apart = 0.0
    /// The part of the cycle to play over and over; no length holds still there. Nil: the whole cycle.
    var phase: KumoroModelWindow? = nil
    /// A few words written under the model.
    var note: String? = nil
}

/// Why a scene can't be shown. The lesson is then drawn the ordinary way.
enum KumoroModelProblem: Error, Equatable, LocalizedError {
    case tooLong, cutOff, notJSON, noParts, tooManyParts(Int), noModel, unknownModel(String), unusable(String)
    var errorDescription: String? {
        switch self {
        case .tooLong: "the 3D scene was too long"
        case .cutOff: "the 3D scene was cut off"
        case .notJSON: "the 3D scene wasn't one JSON object"
        case .noParts: "the 3D scene had no parts to show"
        case .tooManyParts(let n): "the 3D scene had \(n) parts (at most \(KumoroModelReader.maxParts))"
        case .noModel: "there was no MODEL line"
        case .unknownModel(let name): "there is no ready-made model called “\(name)”"
        case .unusable(let why): "too much of the 3D scene couldn't be read (\(why))"
        }
    }
}

/// Reads scenes and steps the model wrote. Numbers out of range are brought into range; a part that makes no sense is
/// left out; a scene that loses more than a quarter of its parts is refused, because half an engine teaches wrongly.
enum KumoroModelReader {
    static let maxText = 24_000
    static let maxParts = 80
    static let maxTracks = 40
    static let maxKeys = 24
    static let maxPath = 32
    static let maxProfile = 40
    static let maxBalls = 24
    static let maxDepth = 4
    static let maxLabel = 28
    static let maxTitle = 48
    static let maxNote = 60
    /// The furthest any coordinate may be. The view fits itself to the model, so only proportions matter.
    static let far = 1000.0
    static let cycles = 1.0...30.0
    /// Faster than this, turning parts look as if they run backwards, and flashing light can be harmful.
    static let maxTurnsPerSecond = 2.0
    static let maxFlashesPerSecond = 3.0

    // MARK: scene

    /// `ready` finds a ready-made scene by name, for `{"use":"heart"}`.
    static func scene(_ json: String, ready: (String) -> KumoroModelScene? = { KumoroReadyModel.named($0) }) throws -> KumoroModelScene {
        guard json.utf8.count <= maxText else { throw KumoroModelProblem.tooLong }
        guard let o = object(json) else { throw KumoroModelProblem.notJSON }
        if let name = o["use"] as? String {
            guard var found = ready(name) else { throw KumoroModelProblem.unknownModel(String(name.prefix(40))) }
            if let t = words(o["title"], maxTitle) { found.title = t }
            found.region = region(o["at"])
            return found
        }
        guard let list = o["parts"] as? [Any], !list.isEmpty else { throw KumoroModelProblem.noParts }
        guard list.count <= maxParts else { throw KumoroModelProblem.tooManyParts(list.count) }
        var out = KumoroModelScene()
        out.title = words(o["title"], maxTitle) ?? ""
        out.region = region(o["at"])
        var problems: [String] = []
        for (i, raw) in list.enumerated() {
            do {
                let p = try part(raw)
                guard out.index(p.id) == nil else { throw Bad("two parts are called \(p.id)") }
                out.parts.append(p)
            } catch { problems.append("part \(i + 1): \((error as? Bad)?.why ?? "unreadable")") }
        }
        // A part whose group is missing, or that is inside itself, has no place to be. Dropping one can orphan another.
        while let i = out.parts.firstIndex(where: { !placed($0, in: out) }) {
            problems.append("part \(out.parts[i].id): its group isn't there")
            out.parts.remove(at: i)
        }
        guard out.parts.contains(where: { $0.shape != .group }) else { throw KumoroModelProblem.noParts }
        if problems.count * 4 > list.count { throw KumoroModelProblem.unusable(problems[0]) }

        out.cycle = clamp(number(o["cycle"]) ?? 4, cycles)
        for (i, raw) in ((o["motion"] as? [Any]) ?? []).prefix(maxTracks).enumerated() {
            do { out.motion.append(try track(raw, in: out)) }
            catch { problems.append("motion \(i + 1): \((error as? Bad)?.why ?? "unreadable")") }
        }
        let calm = calmCycle(out)
        if calm > out.cycle { problems.append("slowed from \(out.cycle)s to \(calm)s"); out.cycle = calm }
        out.notes = problems
        return out
    }

    /// The shortest cycle at which nothing spins or flashes too fast.
    static func calmCycle(_ scene: KumoroModelScene) -> Double {
        var least = cycles.lowerBound
        for t in scene.motion {
            switch t {
            case .spin(_, _, _, let c): if let n = c.turns { least = max(least, abs(n) / maxTurnsPerSecond) }
            case .crank(let c): least = max(least, abs(c.turns) / maxTurnsPerSecond)
            case .fade(_, let c):
                let n = c.keys.count
                let peaks = c.keys.indices.filter { c.keys[$0].y > c.keys[($0 + 1) % n].y && c.keys[$0].y >= c.keys[($0 + n - 1) % n].y }.count
                least = max(least, Double(peaks) / maxFlashesPerSecond)
            default: break
            }
        }
        return min(least, cycles.upperBound)
    }

    private static func placed(_ p: KumoroModelPart, in scene: KumoroModelScene) -> Bool {
        var up = p.parent, depth = 0
        while let id = up {
            depth += 1
            guard depth <= maxDepth, let i = scene.index(id), scene.parts[i].shape == .group else { return false }
            up = scene.parts[i].parent
        }
        return true
    }

    // MARK: part

    private struct Bad: Error { var why: String; init(_ why: String) { self.why = why } }

    static func isID(_ s: String) -> Bool {
        (1...24).contains(s.count) && s.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-" || $0 == "_" }
    }

    private static func part(_ raw: Any) throws -> KumoroModelPart {
        guard let o = raw as? [String: Any] else { throw Bad("not an object") }
        guard let id = (o["id"] as? String)?.lowercased(), isID(id) else { throw Bad("no usable id") }
        guard let name = (o["shape"] as? String)?.lowercased() else { throw Bad("\(id) has no shape") }
        func size(_ k: String, _ fallback: Double? = nil) throws -> Double {
            guard let v = number(o[k]) ?? fallback else { throw Bad("\(id) needs \(k)") }
            guard v > 0 else { throw Bad("\(id) has a \(k) of \(v)") }
            return clamp(v, 0.001...far)
        }
        func path(_ k: String) throws -> [SIMD3<Double>] {
            guard let a = o[k] as? [Any] else { throw Bad("\(id) needs \(k)") }
            var out: [SIMD3<Double>] = []
            for v in a.prefix(maxPath) {
                guard let p = vector(v) else { throw Bad("\(id) has a bad point in \(k)") }
                if let last = out.last, simd_distance(last, p) < 1e-6 { continue }   // a repeated point has no direction
                out.append(p)
            }
            guard out.count > 1 else { throw Bad("\(id) needs 2 points in \(k)") }
            return out
        }
        func outline(_ k: String, from least: Double) throws -> [SIMD2<Double>] {
            guard let a = o[k] as? [Any] else { throw Bad("\(id) needs \(k)") }
            var out: [SIMD2<Double>] = []
            for v in a.prefix(maxProfile) {
                guard let n = numbers(v), n.count == 2 else { throw Bad("\(id) has a bad point in \(k)") }
                let p = SIMD2(clamp(n[0], least...far), clamp(n[1], -far...far))
                if let last = out.last, simd_distance(last, p) < 1e-6 { continue }
                out.append(p)
            }
            guard out.count > 1 else { throw Bad("\(id) needs 2 points in \(k)") }
            return out
        }
        /// Between two points, for shapes with a length: easier to get right than a height, a place and a tilt.
        var between: (mid: SIMD3<Double>, turn: simd_quatd, length: Double)?
        if let a = vector(o["from"]), let b = vector(o["to"]), simd_distance(a, b) > 1e-6 {
            let d = simd_normalize(b - a)
            let up = SIMD3<Double>(0, 1, 0)
            let q = d.y < -0.999999 ? simd_quatd(angle: .pi, axis: SIMD3(1, 0, 0)) : simd_quatd(from: up, to: d)
            between = ((a + b) / 2, q, min(simd_distance(a, b), far))
        }
        let shape: KumoroModelPart.Shape
        switch name {
        case "group": shape = .group
        case "box":
            guard let s = vector(o["size"]), s.min() > 0 else { throw Bad("\(id) needs size [w,h,d]") }
            let b = simd_clamp(s, SIMD3(repeating: 0.001), SIMD3(repeating: far))
            shape = .box(size: b, round: clamp(number(o["round"]) ?? b.min() * 0.08, 0...(b.min() / 2)))
        case "cylinder": shape = .cylinder(r: try size("r"), h: try size("h", between?.length))
        case "tube":
            let r = try size("r")
            shape = .tube(r: r, hole: min(max(try size("hole", r * 0.8), r * 0.01), r * 0.98), h: try size("h", between?.length))
        case "cone":
            shape = .cone(r: try size("r"), top: clamp(number(o["top"]) ?? 0, 0...far), h: try size("h", between?.length))
        case "sphere", "ellipsoid":
            var radii: SIMD3<Double>
            if let v = vector(o["r"]) { radii = v } else { radii = SIMD3(repeating: try size("r")) }
            guard radii.min() > 0 else { throw Bad("\(id) has a radius of 0") }
            radii = simd_clamp(radii, SIMD3(repeating: 0.001), SIMD3(repeating: far))
            shape = .sphere(radii, wall: clamp(number(o["wall"]) ?? 0, 0...(radii.min() * 0.95)))
        case "capsule":
            let r = try size("r")
            shape = .capsule(r: r, h: max(try size("h", between?.length), r * 2.001))
        case "torus":
            let r = try size("r")
            shape = .torus(r: r, thick: min(try size("thick", r * 0.25), r * 0.98))
        case "lathe":
            let points = try outline("profile", from: 0)
            guard points.contains(where: { $0.x > 0.001 }) else { throw Bad("\(id) has a flat profile") }
            shape = .lathe(points, smooth: o["smooth"] as? Bool ?? false)
        case "plate":
            var points = try outline("outline", from: -far)
            if points.count > 3, simd_distance(points[0], points[points.count - 1]) < 1e-6 { points.removeLast() }
            guard points.count > 2, abs(area(points)) > 1e-7 else { throw Bad("\(id) has a flat outline") }
            shape = .plate(points, h: try size("h"), smooth: o["smooth"] as? Bool ?? false)
        case "pipe":
            let line = try path("path")
            let given = try numbers(o["r"]) ?? [size("r")]
            guard given.allSatisfy({ $0 > 0 }), let first = given.first else { throw Bad("\(id) has a radius of 0") }
            // One radius for all, or one each (a short list keeps its last value).
            let radii = line.indices.map { clamp(given.count == 1 ? first : given[min($0, given.count - 1)], 0.001...far) }
            shape = .pipe(line, r: radii, hole: clamp((number(o["hole"]) ?? 0) / first, 0...0.95))
        case "blob":
            guard let a = o["balls"] as? [Any], !a.isEmpty else { throw Bad("\(id) needs balls") }
            var balls: [SIMD4<Double>] = []
            for v in a.prefix(maxBalls) {
                guard let n = numbers(v), n.count == 4, n[3] > 0 else { throw Bad("\(id) has a bad ball") }
                balls.append(SIMD4(clamp(n[0], -far...far), clamp(n[1], -far...far), clamp(n[2], -far...far), clamp(n[3], 0.001...far)))
            }
            let least = balls.map(\.w).min() ?? 1
            shape = .blob(balls, wall: clamp(number(o["wall"]) ?? 0, 0...(least * 0.8)))
        case "flow":
            let line = try path("path")
            shape = .flow(line, r: try size("r"), count: Int(clamp(number(o["count"]) ?? 8, 1...24)), during: window(o["during"]))
        default: throw Bad("\(id) has an unknown shape “\(name.prefix(20))”")
        }
        var p = KumoroModelPart(id: id, shape: shape)
        if let parent = (o["in"] as? String)?.lowercased(), !parent.isEmpty { p.parent = parent }
        if let m = (o["mat"] as? String)?.lowercased() { p.material = KumoroModelPart.Material(rawValue: m) ?? .plastic }
        p.color = color(o["color"]) ?? defaultColor(p.material)
        p.alpha = clamp(number(o["alpha"]) ?? (p.material == .glass ? 0.28 : 1), 0.08...1)
        if let between {
            p.at = between.mid
            p.turn = between.turn
        }
        if let at = vector(o["at"]) { p.at = between == nil ? at : p.at + at }
        if let t = vector(o["turn"]) {
            let q = simd_quatd(angle: t.z * .pi / 180, axis: SIMD3(0, 0, 1)) * simd_quatd(angle: t.y * .pi / 180, axis: SIMD3(0, 1, 0))
                * simd_quatd(angle: t.x * .pi / 180, axis: SIMD3(1, 0, 0))
            p.turn = between == nil ? q : q * p.turn
        }
        p.label = words(o["label"], maxLabel)
        p.tag = vector(o["tag"])
        p.apart = vector(o["apart"])
        let cuts = (o["cut"] as? [Any]) ?? (o["cut"].map { [$0] } ?? [])
        p.cuts = cuts.prefix(2).compactMap { ($0 as? String).flatMap(cut) }
        if let s = number(o["sides"]) { p.sides = Int(clamp(s, 3...64)) }
        return p
    }

    /// Twice the area inside an outline, negative when it runs clockwise.
    static func area(_ p: [SIMD2<Double>]) -> Double {
        p.indices.reduce(0) { $0 + p[$1].x * p[($1 + 1) % p.count].y - p[($1 + 1) % p.count].x * p[$1].y }
    }

    static func defaultColor(_ m: KumoroModelPart.Material) -> SIMD3<Double> {
        switch m {
        case .metal: SIMD3(0.70, 0.73, 0.77)
        case .plastic: SIMD3(0.36, 0.58, 0.85)
        case .glass: SIMD3(0.70, 0.86, 0.94)
        case .tissue: SIMD3(0.82, 0.38, 0.36)
        case .rubber: SIMD3(0.22, 0.23, 0.25)
        }
    }

    /// "z>0.2" → take away everything beyond z = 0.2.
    static func cut(_ raw: String) -> KumoroModelPart.Cut? {
        let s = raw.replacingOccurrences(of: " ", with: "").lowercased()
        guard let axis = s.first.flatMap({ "xyz".firstIndex(of: $0) }).map({ "xyz".distance(from: "xyz".startIndex, to: $0) }) else { return nil }
        let rest = s.dropFirst()
        guard let sign = rest.first, sign == ">" || sign == "<", let at = Double(rest.dropFirst()), at.isFinite else { return nil }
        return .init(axis: axis, above: sign == ">", at: clamp(at, -far...far))
    }

    // MARK: motion

    private static func track(_ raw: Any, in scene: KumoroModelScene) throws -> KumoroModelTrack {
        guard let o = raw as? [String: Any] else { throw Bad("not an object") }
        func who(_ k: String) -> Int? { (o[k] as? String).flatMap { scene.index($0.lowercased()) } }
        if o["crank"] != nil {
            guard let crank = who("crank") else { throw Bad("no part for the crank") }
            guard let radius = number(o["throw"]), radius > 0, let length = number(o["length"]), length > radius * 1.05 else {
                throw Bad("a crank needs throw, and a longer length")
            }
            var c = KumoroModelCrank(crank: crank, rod: who("rod"), piston: who("piston"), radius: min(radius, far), length: min(length, far * 2))
            guard c.length > c.radius * 1.05 else { throw Bad("a crank needs throw, and a longer length") }
            guard c.rod != nil || c.piston != nil else { throw Bad("a crank needs a rod or a piston") }
            c.turns = whole(number(o["turns"]) ?? 1)
            c.offset = clamp(number(o["offset"]) ?? 0, -720...720)
            // The crank turns round z, so only the part of the direction across z counts.
            if let t = vector(o["toward"]), hypot(t.x, t.y) > 1e-6 { c.toward = simd_normalize(SIMD3(t.x, t.y, 0)) }
            return .crank(c)
        }
        guard let part = who("part") else { throw Bad("no such part") }
        let about = vector(o["about"])
        if let axis = vector(o["slide"]) { return .slide(part: part, axis: axis, try curve(o, in: -far...far)) }
        if let axis = vector(o["spin"]) {
            guard simd_length(axis) > 1e-6 else { throw Bad("a spin needs a direction") }
            let unit = simd_normalize(axis)
            if let n = number(o["turns"]) { return .spin(part: part, axis: unit, about: about, .init(turns: whole(n))) }
            return .spin(part: part, axis: unit, about: about, try curve(o, in: -3600...3600))
        }
        if let axis = vector(o["grow"]) {
            return .grow(part: part, axis: simd_clamp(axis, SIMD3(repeating: -1), SIMD3(repeating: 1)), about: about, try curve(o, in: -0.95...2))
        }
        if o["fade"] != nil { return .fade(part: part, try curve(o, in: 0...1)) }
        throw Bad("no slide, spin, grow, fade or crank")
    }

    /// The loop only closes on whole turns.
    private static func whole(_ n: Double) -> Double {
        let r = clamp(n, -20...20).rounded()
        return r == 0 ? (n < 0 ? -1 : 1) : r
    }

    private static func curve(_ o: [String: Any], in range: ClosedRange<Double>) throws -> KumoroModelCurve {
        guard let raw = (o["keys"] as? [Any]) ?? (o["fade"] as? [Any]) else { throw Bad("no keys") }
        var keys: [SIMD2<Double>] = []
        for v in raw.prefix(maxKeys) {
            guard let n = numbers(v), n.count == 2 else { throw Bad("a bad key") }
            keys.append(SIMD2(clamp(n[0], 0...1), clamp(n[1], range)))
        }
        keys.sort { $0.x < $1.x }
        // 0 and 1 are the same moment, and two values at one moment would jump: the first one counts.
        var out: [SIMD2<Double>] = []
        for k in keys where k.x < 0.9999 || keys.first?.x != 0 {
            if let last = out.last, k.x - last.x < 1e-4 { continue }
            out.append(k)
        }
        guard !out.isEmpty else { throw Bad("no keys") }
        return KumoroModelCurve(keys: out)
    }

    // MARK: step

    static func cue(_ json: String) -> KumoroModelCue? {
        guard json.utf8.count <= 2_000, let o = object(json) else { return nil }
        func ids(_ k: String) -> [String] {
            let list = (o[k] as? [Any])?.compactMap { $0 as? String } ?? (o[k] as? String).map { [$0] } ?? []
            return list.map { $0.lowercased() }.filter(isID).prefix(maxParts).map { $0 }
        }
        var c = KumoroModelCue()
        c.show = ids("show")
        c.hide = ids("hide")
        c.on = ids("on")
        if let n = numbers(o["look"]), n.count >= 2 {
            c.look = SIMD2(clamp(n[0], -360...360), clamp(n[1], -85...85))
        }
        c.zoom = number(o["zoom"]).map { clamp($0, KumoroModelView3D.zooms) }
        c.apart = clamp(number(o["apart"]) ?? 0, 0...1)
        c.phase = window(o["phase"])
        c.note = words(o["note"], maxNote)
        return c
    }

    // MARK: values

    static func object(_ json: String) -> [String: Any]? {
        for text in [json, KumoroParser.withoutTrailingCommas(json)] {
            if let d = text.data(using: .utf8), let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] { return o }
        }
        return nil
    }

    static func clamp(_ v: Double, _ r: ClosedRange<Double>) -> Double { min(max(v, r.lowerBound), r.upperBound) }

    /// Too heavy to turn smoothly even with fewer facets: better drawn.
    static func light(_ scene: KumoroModelScene) throws -> KumoroModelScene {
        guard KumoroModelRig(scene).triangles <= KumoroModelRig.budget * 2 else { throw KumoroModelProblem.unusable("it is too detailed to draw") }
        return scene
    }

    /// A real number (JSON's true and false also arrive as NSNumber).
    static func number(_ v: Any?) -> Double? {
        guard let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite else { return nil }
        return n.doubleValue
    }

    static func numbers(_ v: Any?) -> [Double]? {
        guard let a = v as? [Any], !a.isEmpty, a.count <= maxPath else { return nil }
        let out = a.compactMap { number($0) }
        return out.count == a.count ? out : nil
    }

    static func vector(_ v: Any?) -> SIMD3<Double>? {
        guard let n = numbers(v), n.count == 3 else { return nil }
        return simd_clamp(SIMD3(n[0], n[1], n[2]), SIMD3(repeating: -far), SIMD3(repeating: far))
    }

    /// [0.25, 0.5] is a stretch of the cycle, a single number one moment of it.
    static func window(_ v: Any?) -> KumoroModelWindow? {
        func wrap(_ x: Double) -> Double { x - x.rounded(.down) }
        if let n = number(v) { return .init(start: wrap(n), length: 0) }
        guard let n = numbers(v), n.count == 2 else { return nil }
        let a = clamp(n[0], 0...1), b = clamp(n[1], 0...1)
        if b - a > 0.999 { return nil }
        return .init(start: wrap(a), length: b >= a ? b - a : b - a + 1)
    }

    /// The part of the sheet the model stands on, kept big enough to read and inside the page.
    static func region(_ v: Any?) -> CGRect? {
        guard let n = numbers(v), n.count == 4, n[2] > 0, n[3] > 0 else { return nil }
        let page = KumoroArtist.lessonViewBox
        let w = CGFloat(clamp(n[2], 360...Double(page.width))), h = CGFloat(clamp(n[3], 300...Double(page.height)))
        return CGRect(x: min(max(page.minX, CGFloat(n[0])), page.maxX - w), y: min(max(page.minY, CGFloat(n[1])), page.maxY - h), width: w, height: h)
    }

    static func color(_ v: Any?) -> SIMD3<Double>? {
        guard var s = v as? String, s.hasPrefix("#") else { return nil }
        s.removeFirst()
        if s.count == 3 { s = s.map { "\($0)\($0)" }.joined() }
        guard s.count == 6, s.allSatisfy(\.isHexDigit), let n = UInt32(s, radix: 16) else { return nil }
        return SIMD3(Double((n >> 16) & 0xFF), Double((n >> 8) & 0xFF), Double(n & 0xFF)) / 255
    }

    /// One line of plain text, cut at `limit`.
    static func words(_ v: Any?, _ limit: Int) -> String? {
        guard let s = v as? String else { return nil }
        let plain = String(String.UnicodeScalarView(s.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) ? " " : $0 }))
            .split(separator: " ").joined(separator: " ")
        guard !plain.isEmpty else { return nil }
        return plain.count > limit ? String(plain.prefix(limit - 1)) + "…" : plain
    }
}
