import Foundation
import simd

/// Triangles for one part, built here rather than with SceneKit's own shapes so that every shape is a closed skin:
/// that is what lets a cutaway look solid (see `KumoroModelStage`), and it can be checked without a screen.
struct KumoroModelMesh: Equatable {
    var points: [SIMD3<Float>] = []
    var normals: [SIMD3<Float>] = []
    var faces: [UInt32] = []

    var triangles: Int { faces.count / 3 }
    var isEmpty: Bool { faces.isEmpty }

    var bounds: (min: SIMD3<Double>, max: SIMD3<Double>)? {
        guard var lo = points.first else { return nil }
        var hi = lo
        for p in points { lo = simd_min(lo, p); hi = simd_max(hi, p) }
        return (SIMD3<Double>(lo), SIMD3<Double>(hi))
    }

    static func + (a: KumoroModelMesh, b: KumoroModelMesh) -> KumoroModelMesh {
        KumoroModelMesh(points: a.points + b.points, normals: a.normals + b.normals,
                         faces: a.faces + b.faces.map { $0 + UInt32(a.points.count) })
    }

    /// The same skin facing the other way: the inside of a hollow shape.
    var insideOut: KumoroModelMesh {
        var m = self
        m.normals = normals.map { -$0 }
        for t in stride(from: 0, to: faces.count, by: 3) { m.faces.swapAt(t + 1, t + 2) }
        return m
    }

    private mutating func vertex(_ p: SIMD3<Double>, _ n: SIMD3<Double>) -> UInt32 {
        points.append(SIMD3<Float>(p))
        let l = simd_length(n)
        normals.append(l > 1e-9 ? SIMD3<Float>(n / l) : SIMD3(0, 1, 0))
        return UInt32(points.count - 1)
    }

    /// Adds a triangle facing the way its normals do, and skips one with no area (at a pole).
    private mutating func face(_ a: UInt32, _ b: UInt32, _ c: UInt32) {
        let p = points[Int(a)], q = points[Int(b)], r = points[Int(c)]
        let g = simd_cross(q - p, r - p)
        let size = max(simd_length_squared(q - p), simd_length_squared(r - p))
        guard simd_length(g) > size * 1e-5, size > 0 else { return }
        let out = simd_dot(g, normals[Int(a)] + normals[Int(b)] + normals[Int(c)]) >= 0
        faces += out ? [a, b, c] : [a, c, b]
    }

    private mutating func quad(_ a: UInt32, _ b: UInt32, _ c: UInt32, _ d: UInt32) { face(a, b, c); face(a, c, d) }

    // MARK: shapes

    /// `detail` 1 is normal; less makes a lighter mesh when the whole scene would be too heavy.
    static func make(_ part: KumoroModelPart, detail: Double = 1) -> KumoroModelMesh {
        let round = part.sides.map { $0 > 12 ? max(12, Int(Double($0) * detail)) : $0 } ?? max(12, Int(44 * detail))
        let flat = part.sides.map { $0 <= 12 } ?? false
        var m: KumoroModelMesh
        switch part.shape {
        case .group: return KumoroModelMesh()
        case .box(let size, let r): m = box(size, round: r, steps: detail > 0.6 ? 4 : 2)
        case .cylinder(let r, let h): m = revolve(outline(cylinder: r, h: h), sides: round, flat: flat)
        case .cone(let r, let top, let h):
            m = revolve(corners([SIMD2(0, -h / 2), SIMD2(r, -h / 2), SIMD2(top, h / 2)] + (top > 0 ? [SIMD2(0, h / 2)] : [])), sides: round, flat: flat)
        case .tube(let r, let hole, let h):
            let b = min(r - hole, h) * 0.12
            m = revolve(corners([SIMD2(hole, -h / 2 + b), SIMD2(hole + b, -h / 2), SIMD2(r - b, -h / 2), SIMD2(r, -h / 2 + b),
                                 SIMD2(r, h / 2 - b), SIMD2(r - b, h / 2), SIMD2(hole + b, h / 2), SIMD2(hole, h / 2 - b)], ring: true),
                        sides: round, flat: flat)
        case .sphere(let radii, let wall):
            m = sphere(radii, sides: round, flat: flat)
            if wall > 0 { m = m + sphere(radii - wall, sides: round, flat: flat).insideOut }
        case .capsule(let r, let h):
            let straight = h / 2 - r
            let arc = max(4, round / 4)
            let low = (0...arc).map { i -> SIMD2<Double> in
                let a = -Double.pi / 2 + Double(i) / Double(arc) * .pi / 2
                return SIMD2(r * cos(a), -straight + r * sin(a))
            }
            m = revolve(corners(low + low.reversed().map { SIMD2($0.x, -$0.y) }), sides: round, flat: flat)
        case .torus(let r, let thick):
            let n = max(8, Int(20 * detail))
            m = revolve(corners((0..<n).map { i in
                let a = Double(i) / Double(n) * 2 * .pi
                return SIMD2(r + thick * cos(a), thick * sin(a))
            }, ring: true), sides: round, flat: flat)
        case .lathe(let profile, let smooth): m = lathe(profile, smooth: smooth, sides: round, flat: flat)
        case .plate(let outline, let h, let smooth): m = plate(outline, h: h, smooth: smooth)
        case .pipe(let path, let r, let hole):
            m = pipe(path, r, sides: max(8, Int(20 * detail)), steps: max(3, Int(7 * detail)), hole: hole)
        case .blob(let balls, let wall): m = blob(balls, wall: wall, cells: detail > 0.6 ? 36 : 24)
        case .flow(_, let r, _, _): m = sphere(SIMD3(repeating: r), sides: 14, flat: false)
        }
        guard !part.cuts.isEmpty else { return m }
        if case .flow = part.shape { return m }
        // Cuts are written in the coordinates the part is placed in; the mesh is in its own.
        let back = part.turn.inverse
        return m.cut(part.cuts.map { c in
            var n = SIMD3<Double>(repeating: 0)
            n[c.axis] = c.above ? 1 : -1
            return (SIMD3<Float>(back.act(n)), Float(c.at * (c.above ? 1 : -1) - simd_dot(n, part.at)))
        })
    }

    /// A stretch of outline with the outward direction at each end (they differ from the next stretch's at a corner).
    typealias Edge = (a: SIMD2<Double>, na: SIMD2<Double>, b: SIMD2<Double>, nb: SIMD2<Double>)

    private static func outline(cylinder r: Double, h: Double) -> [Edge] {
        let b = min(r, h / 2) * 0.08   // a small bevel: real edges catch the light
        return corners([SIMD2(0, -h / 2), SIMD2(r - b, -h / 2), SIMD2(r, -h / 2 + b), SIMD2(r, h / 2 - b), SIMD2(r - b, h / 2), SIMD2(0, h / 2)])
    }

    /// Edges of an outline drawn with its inside on the left. Gentle bends are shaded smooth, corners stay sharp.
    static func corners(_ p: [SIMD2<Double>], ring: Bool = false) -> [Edge] {
        let n = p.count
        let last = ring ? n : n - 1
        guard last > 0 else { return [] }
        let out = (0..<last).map { i -> SIMD2<Double> in
            let d = p[(i + 1) % n] - p[i], l = simd_length(d)
            return l > 1e-12 ? SIMD2(d.y, -d.x) / l : SIMD2(1, 0)
        }
        func blend(_ i: Int, _ j: Int) -> SIMD2<Double> {
            guard ring || (0..<last).contains(j) else { return out[i] }
            let a = out[i], b = out[(j + last) % last]
            return simd_dot(a, b) > 0.80 ? simd_normalize(a + b) : a   // bends under about 37°
        }
        return (0..<last).map { i in (p[i], blend(i, i - 1), p[(i + 1) % n], blend(i, i + 1)) }
    }

    static func revolve(_ outline: [Edge], sides: Int, flat: Bool = false) -> KumoroModelMesh {
        var m = KumoroModelMesh()
        func spot(_ q: SIMD2<Double>, _ a: Double) -> SIMD3<Double> { SIMD3(q.x * sin(a), q.y, q.x * cos(a)) }
        for e in outline {
            if flat {
                for i in 0..<sides {
                    let a = Double(i) / Double(sides) * 2 * .pi, b = Double(i + 1) / Double(sides) * 2 * .pi, mid = (a + b) / 2
                    let v = [(e.a, e.na, a), (e.a, e.na, b), (e.b, e.nb, b), (e.b, e.nb, a)].map { m.vertex(spot($0.0, $0.2), spot($0.1, mid)) }
                    m.quad(v[0], v[1], v[2], v[3])
                }
                continue
            }
            var before: (UInt32, UInt32)?
            for i in 0...sides {
                let a = Double(i) / Double(sides) * 2 * .pi
                let now = (m.vertex(spot(e.a, a), spot(e.na, a)), m.vertex(spot(e.b, a), spot(e.nb, a)))
                if let before { m.quad(before.0, now.0, now.1, before.1) }
                before = now
            }
        }
        return m
    }

    static func sphere(_ radii: SIMD3<Double>, sides: Int, flat: Bool) -> KumoroModelMesh {
        let n = max(6, sides / 2)
        let arc = (0...n).map { i -> SIMD2<Double> in
            let a = -Double.pi / 2 + Double(i) / Double(n) * .pi
            return SIMD2(i == 0 || i == n ? 0 : cos(a), sin(a))
        }
        var m = revolve(corners(arc), sides: sides, flat: flat)
        let r = SIMD3<Float>(radii)
        for i in m.points.indices {
            m.points[i] *= r
            m.normals[i] = simd_normalize(m.normals[i] / r)
        }
        return m
    }

    /// A profile that ends where it began is a ring (a bowl with a thick wall); any other is closed to the axis.
    static func lathe(_ profile: [SIMD2<Double>], smooth: Bool, sides: Int, flat: Bool) -> KumoroModelMesh {
        var p = profile
        let ring = p.count > 3 && simd_distance(p[0], p[p.count - 1]) < 1e-6
        if ring { p.removeLast() }
        if smooth, p.count > 2 {
            p = spline(p.map { SIMD3($0.x, $0.y, 0) }, steps: 6, ring: ring).map { SIMD2(max(0, $0.x), $0.y) }
        }
        if !ring {
            if p[0].x > 0 { p.insert(SIMD2(0, p[0].y), at: 0) }
            if p[p.count - 1].x > 0 { p.append(SIMD2(0, p[p.count - 1].y)) }
        }
        if KumoroModelReader.area(p) < 0 { p.reverse() }
        return revolve(corners(p, ring: ring), sides: sides, flat: flat)
    }

    /// A flat outline with a thickness along z.
    static func plate(_ outline: [SIMD2<Double>], h: Double, smooth: Bool) -> KumoroModelMesh {
        var p = outline
        if smooth { p = spline(p.map { SIMD3($0.x, $0.y, 0) }, steps: 5, ring: true).map { SIMD2($0.x, $0.y) } }
        if KumoroModelReader.area(p) < 0 { p.reverse() }
        var m = KumoroModelMesh()
        for e in corners(p, ring: true) {
            let v = [(e.a, e.na, -h / 2), (e.b, e.nb, -h / 2), (e.b, e.nb, h / 2), (e.a, e.na, h / 2)].map {
                m.vertex(SIMD3($0.0.x, $0.0.y, $0.2), SIMD3($0.1.x, $0.1.y, 0))
            }
            m.quad(v[0], v[1], v[2], v[3])
        }
        let inside = triangles(p)
        for z in [-h / 2, h / 2] {
            let v = p.map { m.vertex(SIMD3($0.x, $0.y, z), SIMD3(0, 0, z)) }
            for t in inside { m.face(v[t.x], v[t.y], v[t.z]) }
        }
        return m
    }

    /// Triangles filling an outline that runs anticlockwise, by cutting off one corner at a time. An outline that
    /// crosses itself still ends, with a slightly wrong fill.
    static func triangles(_ p: [SIMD2<Double>]) -> [SIMD3<Int>] {
        func turn(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ c: SIMD2<Double>) -> Double { (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x) }
        var left = Array(p.indices), out: [SIMD3<Int>] = []
        while left.count > 3 {
            let n = left.count
            let ear = left.indices.first { i in
                let a = left[(i + n - 1) % n], b = left[i], c = left[(i + 1) % n]
                guard turn(p[a], p[b], p[c]) > 0 else { return false }
                return !left.contains { k in
                    k != a && k != b && k != c && turn(p[a], p[b], p[k]) >= 0 && turn(p[b], p[c], p[k]) >= 0 && turn(p[c], p[a], p[k]) >= 0
                }
            } ?? 0
            out.append(SIMD3(left[(ear + n - 1) % n], left[ear], left[(ear + 1) % n]))
            left.remove(at: ear)
        }
        if left.count == 3 { out.append(SIMD3(left[0], left[1], left[2])) }
        return out
    }

    /// Points along a smooth curve through `p` (Catmull-Rom, spaced so it doesn't loop at uneven points).
    static func spline(_ p: [SIMD3<Double>], steps: Int, ring: Bool = false) -> [SIMD3<Double>] {
        let n = p.count
        guard n > 2 else { return n == 2 ? (0...steps).map { simd_mix(p[0], p[1], SIMD3(repeating: Double($0) / Double(steps))) } : p }
        func at(_ i: Int) -> SIMD3<Double> {
            if ring { return p[((i % n) + n) % n] }
            if i < 0 { return 2 * p[0] - p[1] }
            if i >= n { return 2 * p[n - 1] - p[n - 2] }
            return p[i]
        }
        var out: [SIMD3<Double>] = []
        for i in 0..<(ring ? n : n - 1) {
            let a = at(i - 1), b = at(i), c = at(i + 1), d = at(i + 2)
            func gap(_ x: SIMD3<Double>, _ y: SIMD3<Double>) -> Double { max(1e-6, simd_distance(x, y).squareRoot()) }
            let t1 = gap(a, b), t2 = t1 + gap(b, c), t3 = t2 + gap(c, d)
            for s in 0..<steps {
                let t = t1 + (t2 - t1) * Double(s) / Double(steps)
                let a1 = a * ((t1 - t) / t1) + b * (t / t1)
                let a2 = b * ((t2 - t) / (t2 - t1)) + c * ((t - t1) / (t2 - t1))
                let a3 = c * ((t3 - t) / (t3 - t2)) + d * ((t - t2) / (t3 - t2))
                let b1 = a1 * ((t2 - t) / t2) + a2 * (t / t2)
                let b2 = a2 * ((t3 - t) / (t3 - t1)) + a3 * ((t - t1) / (t3 - t1))
                out.append(b1 * ((t2 - t) / (t2 - t1)) + b2 * ((t - t1) / (t2 - t1)))
            }
        }
        if !ring { out.append(p[n - 1]) }
        return out
    }

    /// A tube along a smooth curve. With a hole it has a bore, joined to the outside by a flat ring at each end.
    static func pipe(_ path: [SIMD3<Double>], _ radii: [Double], sides: Int, steps: Int, hole: Double = 0) -> KumoroModelMesh {
        let line = spline(path, steps: steps)
        guard line.count > 1 else { return KumoroModelMesh() }
        let r = line.indices.map { i -> Double in
            let f = Double(i) / Double(steps), a = min(Int(f), radii.count - 1), b = min(a + 1, radii.count - 1)
            let t = f - Double(a), ease = t * t * (3 - 2 * t)
            return radii[a] + (radii[b] - radii[a]) * ease
        }
        let along = line.indices.map { i -> SIMD3<Double> in
            let d = line[min(i + 1, line.count - 1)] - line[max(i - 1, 0)]
            return simd_length(d) > 1e-12 ? simd_normalize(d) : SIMD3(0, 1, 0)
        }
        // Carry one sideways direction along the curve, so the skin doesn't twist.
        let side = abs(along[0].y) < 0.9 ? simd_normalize(simd_cross(along[0], SIMD3(0, 1, 0))) : simd_normalize(simd_cross(along[0], SIMD3(1, 0, 0)))
        var m = KumoroModelMesh()
        func skin(_ share: Double, inner: Bool) -> [[UInt32]] {
            var s = side
            var rings: [[UInt32]] = []
            for i in line.indices {
                s -= along[i] * simd_dot(s, along[i])
                s = simd_length(s) > 1e-9 ? simd_normalize(s) : simd_normalize(simd_cross(along[i], SIMD3(0.3, 0.8, 0.5)))
                let up = simd_cross(s, along[i])
                rings.append((0...sides).map { k in
                    let a = Double(k) / Double(sides) * 2 * .pi
                    let n = s * cos(a) + up * sin(a)
                    return m.vertex(line[i] + n * r[i] * share, inner ? -n : n)
                })
                if i > 0 { for k in 0..<sides { m.quad(rings[i - 1][k], rings[i - 1][k + 1], rings[i][k + 1], rings[i][k]) } }
            }
            return rings
        }
        let outer = skin(1, inner: false)
        let bore = hole > 0 ? skin(hole, inner: true) : []
        for (i, out) in [(0, -along[0]), (line.count - 1, along[line.count - 1])] {
            let rim = outer[i].map { m.vertex(SIMD3<Double>(m.points[Int($0)]), out) }
            if hole > 0 {
                let edge = bore[i].map { m.vertex(SIMD3<Double>(m.points[Int($0)]), out) }
                for k in 0..<sides { m.quad(rim[k], rim[k + 1], edge[k + 1], edge[k]) }
            } else {
                let c = m.vertex(line[i], out)
                for k in 0..<sides { m.face(c, rim[k], rim[k + 1]) }
            }
        }
        return m
    }

    /// A box whose edges and corners are rounded, with extra lines only where it bends.
    static func box(_ size: SIMD3<Double>, round: Double, steps: Int) -> KumoroModelMesh {
        let half = size / 2, r = min(round, half.min()), core = half - r
        // Directions across one face: into the corner, flat, and out of the other corner.
        let bend = (0...steps).map { tan((Double($0) / Double(steps)) * .pi / 4) }   // 0 at the flat's edge, 1 at the seam
        var m = KumoroModelMesh()
        for axis in 0..<3 {
            for sign in [-1.0, 1.0] {
                let u = (axis + 1) % 3, v = (axis + 2) % 3
                func line(_ k: Int) -> [(flat: Double, lean: Double)] {
                    bend.reversed().map { (-core[k], -$0) } + bend.map { (core[k], $0) }
                }
                let us = line(u), vs = line(v)
                let grid = vs.map { b in
                    us.map { a -> UInt32 in
                        var c = SIMD3<Double>(repeating: 0), d = SIMD3<Double>(repeating: 0)
                        c[axis] = core[axis] * sign; c[u] = a.flat; c[v] = b.flat
                        d[axis] = sign; d[u] = a.lean; d[v] = b.lean
                        d = simd_normalize(d)
                        return m.vertex(c + d * r, d)
                    }
                }
                for j in 1..<vs.count { for i in 1..<us.count { m.quad(grid[j - 1][i - 1], grid[j - 1][i], grid[j][i], grid[j][i - 1]) } }
            }
        }
        return m
    }

    /// Balls melted together into one skin, for soft bodies like a heart or a stomach (surface nets over a small grid,
    /// then each point pulled onto the true surface, so it's smooth without a fine grid).
    static func blob(_ balls: [SIMD4<Double>], wall: Double, cells: Int) -> KumoroModelMesh {
        guard let first = balls.first else { return KumoroModelMesh() }
        let blend = balls.map(\.w).reduce(0, +) / Double(balls.count) * 0.45
        func depth(_ p: SIMD3<Double>) -> Double {
            var d = simd_distance(p, SIMD3(first.x, first.y, first.z)) - first.w
            for b in balls.dropFirst() {
                let e = simd_distance(p, SIMD3(b.x, b.y, b.z)) - b.w
                let h = max(blend - abs(d - e), 0) / blend
                d = min(d, e) - h * h * blend / 4
            }
            return d
        }
        var lo = SIMD3<Double>(repeating: .infinity), hi = SIMD3<Double>(repeating: -.infinity)
        for b in balls {
            lo = simd_min(lo, SIMD3(b.x, b.y, b.z) - b.w)
            hi = simd_max(hi, SIMD3(b.x, b.y, b.z) + b.w)
        }
        let outer = skin(depth, lo: lo - blend * 0.3, hi: hi + blend * 0.3, cells: cells)
        guard wall > 0 else { return outer }
        return outer + skin({ depth($0) + wall }, lo: lo, hi: hi, cells: cells).insideOut
    }

    private static func skin(_ field: (SIMD3<Double>) -> Double, lo: SIMD3<Double>, hi: SIMD3<Double>, cells: Int) -> KumoroModelMesh {
        let step = max((hi - lo).max() / Double(cells), 1e-6)
        let n = SIMD3<Int>((0..<3).map { min(cells + 2, Int(((hi[$0] - lo[$0]) / step).rounded(.up)) + 2) })
        func grid(_ x: Int, _ y: Int, _ z: Int) -> Int { x + n.x * (y + n.y * z) }
        let origin = lo - step / 2
        func place(_ x: Int, _ y: Int, _ z: Int) -> SIMD3<Double> { origin + SIMD3(Double(x), Double(y), Double(z)) * step }
        var values = [Double](repeating: 0, count: n.x * n.y * n.z)
        for z in 0..<n.z { for y in 0..<n.y { for x in 0..<n.x { values[grid(x, y, z)] = field(place(x, y, z)) } } }
        func slope(_ p: SIMD3<Double>) -> SIMD3<Double> {
            let e = step * 0.05
            return SIMD3(field(p + SIMD3(e, 0, 0)) - field(p - SIMD3(e, 0, 0)), field(p + SIMD3(0, e, 0)) - field(p - SIMD3(0, e, 0)),
                         field(p + SIMD3(0, 0, e)) - field(p - SIMD3(0, 0, e))) / (2 * e)
        }
        var m = KumoroModelMesh()
        var made = [UInt32](repeating: .max, count: values.count)
        for z in 0..<(n.z - 1) { for y in 0..<(n.y - 1) { for x in 0..<(n.x - 1) {
            var sum = SIMD3<Double>(repeating: 0), hits = 0.0
            for (a, b) in edges {
                let va = values[grid(x + a.x, y + a.y, z + a.z)], vb = values[grid(x + b.x, y + b.y, z + b.z)]
                guard (va < 0) != (vb < 0) else { continue }
                let t = va / (va - vb)
                sum += simd_mix(SIMD3<Double>(a), SIMD3<Double>(b), SIMD3(repeating: t))
                hits += 1
            }
            guard hits > 0 else { continue }
            var p = place(x, y, z) + sum / hits * step
            var g = slope(p)
            for _ in 0..<2 {
                let l = simd_length_squared(g)
                guard l > 1e-6 else { break }
                let move = g * (field(p) / l)
                p -= simd_length(move) > step ? simd_normalize(move) * step : move
                g = slope(p)
            }
            made[grid(x, y, z)] = m.vertex(p, g)
        } } }
        // Each grid line that crosses the skin joins the four cells round it.
        for z in 1..<(n.z - 1) { for y in 1..<(n.y - 1) { for x in 1..<(n.x - 1) {
            let here = values[grid(x, y, z)] < 0
            for (d, u, v) in crossings where here != (values[grid(x + d.x, y + d.y, z + d.z)] < 0) {
                let q = [grid(x, y, z), grid(x - u.x, y - u.y, z - u.z), grid(x - u.x - v.x, y - u.y - v.y, z - u.z - v.z), grid(x - v.x, y - v.y, z - v.z)].map { made[$0] }
                guard !q.contains(.max) else { continue }
                m.quad(q[0], q[1], q[2], q[3])
            }
        } } }
        return m
    }

    private static let edges: [(SIMD3<Int>, SIMD3<Int>)] = (0..<8).flatMap { i in
        (0..<3).compactMap { k in
            guard i & (1 << k) == 0 else { return nil }
            func corner(_ n: Int) -> SIMD3<Int> { SIMD3(n & 1, (n >> 1) & 1, (n >> 2) & 1) }
            return (corner(i), corner(i | (1 << k)))
        }
    }
    private static let crossings: [(SIMD3<Int>, SIMD3<Int>, SIMD3<Int>)] = [
        (SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, 0, 1)), (SIMD3(0, 1, 0), SIMD3(0, 0, 1), SIMD3(1, 0, 0)), (SIMD3(0, 0, 1), SIMD3(1, 0, 0), SIMD3(0, 1, 0)),
    ]

    // MARK: cutting

    /// Takes away what's beyond every plane at once (`normal · p > at`): one plane halves, two take a quarter.
    func cut(_ planes: [(normal: SIMD3<Float>, at: Float)]) -> KumoroModelMesh {
        guard let first = planes.first else { return self }
        let kept = clipped(first.normal, first.at)
        guard planes.count > 1 else { return kept }
        return kept + clipped(-first.normal, -first.at).cut(Array(planes.dropFirst()))
    }

    /// The part with `normal · p <= at`. The opening is left open on purpose.
    func clipped(_ normal: SIMD3<Float>, _ at: Float) -> KumoroModelMesh {
        let side = points.map { simd_dot($0, normal) - at }
        var m = KumoroModelMesh(points: points, normals: normals, faces: [])
        var seam: [UInt64: UInt32] = [:]
        func cross(_ a: UInt32, _ b: UInt32) -> UInt32 {
            let key = UInt64(min(a, b)) << 32 | UInt64(max(a, b))
            if let v = seam[key] { return v }
            let sa = side[Int(a)], sb = side[Int(b)], t = sa / (sa - sb)
            m.points.append(simd_mix(points[Int(a)], points[Int(b)], SIMD3(repeating: t)))
            let n = simd_mix(normals[Int(a)], normals[Int(b)], SIMD3(repeating: t))
            m.normals.append(simd_length(n) > 1e-6 ? simd_normalize(n) : normals[Int(a)])
            seam[key] = UInt32(m.points.count - 1)
            return UInt32(m.points.count - 1)
        }
        for t in stride(from: 0, to: faces.count, by: 3) {
            let v = [faces[t], faces[t + 1], faces[t + 2]]
            let keep = v.map { side[Int($0)] <= 0 }
            switch keep.filter({ $0 }).count {
            case 3: m.faces += v
            case 0: break
            default:
                var ring: [UInt32] = []
                for i in 0..<3 {
                    let j = (i + 1) % 3
                    if keep[i] { ring.append(v[i]) }
                    if keep[i] != keep[j] { ring.append(cross(v[i], v[j])) }
                }
                for i in 1..<(ring.count - 1) { m.faces += [ring[0], ring[i], ring[i + 1]] }
            }
        }
        return m.compact
    }

    /// Without the points no triangle uses.
    var compact: KumoroModelMesh {
        var to = [UInt32](repeating: .max, count: points.count)
        var m = KumoroModelMesh()
        m.faces = faces.map { f in
            if to[Int(f)] == .max {
                to[Int(f)] = UInt32(m.points.count)
                m.points.append(points[Int(f)])
                m.normals.append(normals[Int(f)])
            }
            return to[Int(f)]
        }
        return m
    }

    /// The same skin pushed out a little, for an inked outline. Points that share a place move together, so the
    /// outline has no gaps at corners.
    func swollen(by d: Float) -> KumoroModelMesh {
        struct Spot: Hashable { var x, y, z: Int32 }
        guard let box = bounds else { return self }
        // Counted from the shape's own corner, so a part far from the origin can't overflow the grid.
        let low = SIMD3<Float>(box.min), grain = max(1e-7, Float(simd_length(box.max - box.min)) * 1e-5)
        func spot(_ p: SIMD3<Float>) -> Spot {
            let g = (p - low) / grain
            return Spot(x: Int32(g.x.rounded()), y: Int32(g.y.rounded()), z: Int32(g.z.rounded()))
        }
        var sum: [Spot: SIMD3<Float>] = [:]
        for (p, n) in zip(points, normals) { sum[spot(p), default: .zero] += n }
        var m = self
        for i in points.indices {
            let n = sum[spot(points[i])] ?? normals[i]
            m.points[i] += (simd_length(n) > 1e-4 ? simd_normalize(n) : normals[i]) * d
        }
        return m
    }
}
