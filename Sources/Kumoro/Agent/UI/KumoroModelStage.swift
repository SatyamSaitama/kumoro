import AppKit
import SceneKit
import simd

/// The model in SceneKit. It only does what it's told for one moment (`apply`), so the live panel and an offscreen
/// picture show exactly the same thing. Lit softly and outlined in ink, to sit on the lesson paper like a drawing.
@MainActor
final class KumoroModelStage {
    let rig: KumoroModelRig
    let scene = SCNScene()
    let camera = SCNNode()

    private struct Body {
        let place: SCNNode
        let skin: SCNMaterial
        let base: SIMD3<Double>
        let metal: Double
        /// The flat face a cutaway shows.
        var section: SCNMaterial?
        var edge: SCNMaterial?
        var beads: [SCNNode] = []
        var focus = Double.nan
    }
    private var bodies: [Body] = []

    static let ink = SIMD3<Double>(0.13, 0.13, 0.15)
    static let paper = SIMD3<Double>(0.93, 0.915, 0.88)
    /// What stands out in a step: the lesson's own orange ink.
    static let accent = SIMD3<Double>(0.94, 0.45, 0.02)

    /// The labelled part a piece of the picture belongs to: its own label, or the one of the group it's in.
    func part(of node: SCNNode) -> String? {
        var at: SCNNode? = node
        while let place = at {
            if let i = bodies.firstIndex(where: { $0.place === place }), let label = rig.scene.parts[i].label { return label }
            at = place.parent
        }
        return nil
    }

    init(_ model: KumoroModelScene) {
        rig = KumoroModelRig(model)
        light()
        let reach = rig.pose(KumoroModelCue(), look: KumoroModelView3D.home, aspect: 1.4).view.fit
        for (i, part) in model.parts.enumerated() { bodies.append(body(part, rig.meshes[i], line: reach * 0.0016)) }
        // Groups hold their parts, so one transform moves them all.
        for (i, part) in model.parts.enumerated() {
            (part.parent.flatMap(model.index).map { bodies[$0].place } ?? scene.rootNode).addChildNode(bodies[i].place)
        }
    }

    // MARK: building

    private func light() {
        scene.background.contents = NSColor.clear
        scene.lightingEnvironment.contents = Self.studio
        scene.lightingEnvironment.intensity = 1.0
        let lens = SCNCamera()
        lens.fieldOfView = KumoroModelView3D.fieldOfView
        lens.projectionDirection = .vertical
        camera.camera = lens
        scene.rootNode.addChildNode(camera)
        // The key light goes with the viewer, over the left shoulder, so the shading reads the same from every side.
        let key = SCNLight()
        key.type = .directional
        key.intensity = 780
        key.color = NSColor(calibratedRed: 1, green: 0.985, blue: 0.95, alpha: 1)
        let lamp = SCNNode()
        lamp.light = key
        lamp.simdOrientation = simd_quatf(angle: -0.65, axis: SIMD3(1, 0, 0)) * simd_quatf(angle: -0.55, axis: SIMD3(0, 1, 0))
        camera.addChildNode(lamp)
    }

    /// A photographer's studio as a small picture: a bright ceiling, two soft windows and a warm floor. Metal needs
    /// something to reflect, and drawing it here means no image file to load.
    static let studio: CGImage? = {
        let w = 128, h = 64
        var px = [UInt8](repeating: 255, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let up = 1 - Double(y) / Double(h - 1), round = Double(x) / Double(w)
                var v = 0.42 + 0.44 * pow(up, 1.4)
                for (c, wide) in [(0.18, 0.07), (0.68, 0.10)] {
                    let dx = (round - c) / wide, dy = (up - 0.68) / 0.16
                    v += 0.5 * exp(-(dx * dx * dx * dx) - (dy * dy * dy * dy))
                }
                let i = (y * w + x) * 4
                let warm = up < 0.5 ? 1.03 : 0.99
                px[i] = UInt8(max(0, min(255, v * warm * 235)))
                px[i + 1] = UInt8(max(0, min(255, v * 235)))
                px[i + 2] = UInt8(max(0, min(255, v / warm * 238)))
            }
        }
        guard let data = CGDataProvider(data: Data(px) as CFData), let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: data,
                       decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }()

    private static func finish(_ m: KumoroModelPart.Material) -> (metal: Double, rough: Double) {
        switch m {
        case .metal: (0.72, 0.34)
        case .plastic: (0, 0.42)
        case .glass: (0, 0.08)
        case .tissue: (0, 0.55)
        case .rubber: (0, 0.88)
        }
    }

    private func body(_ part: KumoroModelPart, _ mesh: KumoroModelMesh, line: Double) -> Body {
        let place = SCNNode()
        let skin = Self.material(part)
        var out = Body(place: place, skin: skin, base: part.color, metal: Self.finish(part.material).metal)
        guard !mesh.isEmpty else { return out }
        let shape = Self.geometry(mesh, skin)
        if case .flow(_, _, let count, _) = part.shape {
            out.beads = (0..<count).map { _ in SCNNode(geometry: shape) }
            out.beads.forEach(place.addChildNode)
            return out
        }
        place.addChildNode(SCNNode(geometry: shape))
        guard part.alpha > 0.95 else { return out }   // through a clear part, its own far side would show as solid
        if !part.cuts.isEmpty {
            // Looking into a cut shape you see the back of its skin. Painted flat, that reads as solid material sliced
            // through, and anything inside is still in front of it.
            let flat = SCNMaterial()
            flat.lightingModel = .constant
            flat.cullMode = .front
            out.section = flat
            place.addChildNode(SCNNode(geometry: Self.geometry(mesh, flat)))
        }
        let edge = SCNMaterial()
        edge.lightingModel = .constant
        edge.cullMode = .front
        out.edge = edge
        place.addChildNode(SCNNode(geometry: Self.geometry(mesh.swollen(by: Float(line)), edge)))
        return out
    }

    static func geometry(_ mesh: KumoroModelMesh, _ material: SCNMaterial) -> SCNGeometry {
        func source(_ v: [SIMD3<Float>], _ kind: SCNGeometrySource.Semantic) -> SCNGeometrySource {
            SCNGeometrySource(data: v.withUnsafeBytes { Data($0) }, semantic: kind, vectorCount: v.count, usesFloatComponents: true,
                              componentsPerVector: 3, bytesPerComponent: MemoryLayout<Float>.size, dataOffset: 0,
                              dataStride: MemoryLayout<SIMD3<Float>>.stride)
        }
        let faces = SCNGeometryElement(data: mesh.faces.withUnsafeBytes { Data($0) }, primitiveType: .triangles,
                                       primitiveCount: mesh.triangles, bytesPerIndex: MemoryLayout<UInt32>.size)
        let g = SCNGeometry(sources: [source(mesh.points, .vertex), source(mesh.normals, .normal)], elements: [faces])
        g.materials = [material]
        return g
    }

    private static func material(_ part: KumoroModelPart) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = color(part.color)
        let f = finish(part.material)
        m.metalness.contents = f.metal
        m.roughness.contents = f.rough
        if part.alpha <= 0.95 {
            m.transparency = CGFloat(part.alpha)
            m.transparencyMode = .dualLayer
            m.isDoubleSided = true
            m.writesToDepthBuffer = false
        }
        return m
    }

    static func color(_ c: SIMD3<Double>) -> NSColor { NSColor(srgbRed: c.x, green: c.y, blue: c.z, alpha: 1) }
    private static func mix(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ t: Double) -> SIMD3<Double> { a + (b - a) * t }

    // MARK: showing a moment

    func apply(_ pose: KumoroModelPose, phase: Double) {
        SCNTransaction.begin()
        SCNTransaction.animationDuration = 0
        defer { SCNTransaction.commit() }
        camera.simdTransform = Self.single(pose.view.pose)
        camera.camera?.zNear = pose.view.distance * 0.02
        camera.camera?.zFar = pose.view.distance * 12
        for i in bodies.indices {
            let part = rig.scene.parts[i]
            let there = (pose.shown.indices.contains(i) ? pose.shown[i] : 1) * rig.opacity(i, phase: phase)
            bodies[i].place.isHidden = there < 0.01
            guard there >= 0.01 else { continue }
            // A group's children carry their own opacity (they're hidden by name too), so it isn't counted twice.
            bodies[i].place.opacity = part.shape == .group ? rig.opacity(i, phase: phase) : CGFloat(there)
            bodies[i].place.simdTransform = Self.single(rig.local(i, phase: phase, apart: pose.apart))
            if case .flow(let path, _, let count, let during) = part.shape { run(i, path, count, during, phase) }
            paint(i, focus: pose.focus.indices.contains(i) ? pose.focus[i] : 0)
        }
    }

    private static func single(_ m: simd_double4x4) -> simd_float4x4 {
        let c = m.columns
        return simd_float4x4(SIMD4<Float>(c.0), SIMD4<Float>(c.1), SIMD4<Float>(c.2), SIMD4<Float>(c.3))
    }

    private var lines: [Int: [SIMD3<Double>]] = [:]
    private func run(_ i: Int, _ path: [SIMD3<Double>], _ count: Int, _ during: KumoroModelWindow?, _ phase: Double) {
        let line = lines[i] ?? KumoroModelMesh.spline(path, steps: 8)
        lines[i] = line
        for (k, node) in bodies[i].beads.enumerated() {
            let (along, size) = KumoroModelRig.bead(k, of: count, phase: phase, during: during)
            node.isHidden = size < 0.02
            node.simdPosition = SIMD3<Float>(Self.point(on: line, at: along))
            node.simdScale = SIMD3(repeating: Float(size))
        }
    }

    /// The point a share of the way along a line, by length, so beads keep an even pace round bends.
    static func point(on line: [SIMD3<Double>], at share: Double) -> SIMD3<Double> {
        guard line.count > 1 else { return line.first ?? .zero }
        let gaps = zip(line, line.dropFirst()).map { simd_distance($0, $1) }
        var left = gaps.reduce(0, +) * max(0, min(1, share))
        for (i, g) in gaps.enumerated() {
            if left <= g { return g > 0 ? simd_mix(line[i], line[i + 1], SIMD3(repeating: left / g)) : line[i] }
            left -= g
        }
        return line[line.count - 1]
    }

    /// Colours follow the step: what it's about keeps its colour and an orange outline, the rest fades toward paper.
    private func paint(_ i: Int, focus: Double) {
        guard bodies[i].focus != focus else { return }
        bodies[i].focus = focus
        let back = max(0, -focus), front = max(0, focus), base = bodies[i].base
        let shade = Self.mix(base, Self.paper, back * 0.66)
        bodies[i].skin.diffuse.contents = Self.color(shade)
        bodies[i].skin.metalness.contents = bodies[i].metal * (1 - back)   // metal can't look like pale paper
        bodies[i].skin.emission.contents = Self.color(Self.accent * (0.10 * front))
        bodies[i].section?.diffuse.contents = Self.color(Self.mix(Self.mix(base, Self.paper, 0.30), Self.paper, back * 0.5))
        bodies[i].edge?.diffuse.contents = Self.color(Self.mix(Self.mix(Self.ink, Self.accent, front), SIMD3(repeating: 0.66), back * 0.85))
    }
}
