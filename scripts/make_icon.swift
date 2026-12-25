import AppKit
import CoreGraphics
import CoreImage
import Foundation

// Draws the app icon at 1024 px matching KumoroOrb and the approved preview 1:1:
// light sky-blue rounded tile, swirling cyan/blue cloud lobes, and a dark rounded cursor arrow
// pointing diagonally downward-left (↙).

let size = 1024
let fsize = CGFloat(size)
let colorSpace = CGColorSpaceCreateDeviceRGB()
let ciContext = CIContext(options: [.workingColorSpace: colorSpace, .outputColorSpace: colorSpace])

func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: colorSpace, components: [r / 255, g / 255, b / 255, a])!
}

/// Creates a top-down 1024×1024 RGBA bitmap context (y grows downward, matching Canvas and SwiftUI).
func makeTopDownContext() -> CGContext {
    let ctx = CGContext(
        data: nil,
        width: size,
        height: size,
        bitsPerComponent: 8,
        bytesPerRow: size * 4,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    ctx.translateBy(x: 0, y: fsize)
    ctx.scaleBy(x: 1, y: -1)
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    return ctx
}

/// Renders drawing commands into a separate layer, applies Gaussian blur, and returns the CGImage.
func makeBlurredLayer(radius: CGFloat, draw: (CGContext) -> Void) -> CGImage {
    let layer = makeTopDownContext()
    draw(layer)
    let raw = layer.makeImage()!
    guard radius > 0 else { return raw }
    let ci = CIImage(cgImage: raw)
    let blur = CIFilter(name: "CIGaussianBlur")!
    blur.setValue(ci, forKey: kCIInputImageKey)
    blur.setValue(radius, forKey: kCIInputRadiusKey)
    let cropped = blur.outputImage!.cropped(to: CGRect(x: 0, y: 0, width: fsize, height: fsize))
    return ciContext.createCGImage(cropped, from: CGRect(x: 0, y: 0, width: fsize, height: fsize))!
}

/// Draws a top-down CGImage into a top-down CGContext without flipping it upside down.
func drawTopDownImage(_ img: CGImage, into ctx: CGContext) {
    ctx.saveGState()
    ctx.translateBy(x: 0, y: fsize)
    ctx.scaleBy(x: 1, y: -1)
    ctx.draw(img, in: CGRect(x: 0, y: 0, width: fsize, height: fsize))
    ctx.restoreGState()
}

func roundedRectPath(_ rect: CGRect, radius: CGFloat) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

func strokePathWithLinearGradient(
    _ ctx: CGContext,
    path: CGPath,
    lineWidth: CGFloat,
    lineCap: CGLineCap = .round,
    start: CGPoint,
    end: CGPoint,
    colors: [CGColor],
    locations: [CGFloat]
) {
    ctx.saveGState()
    ctx.addPath(path)
    ctx.setLineWidth(lineWidth)
    ctx.setLineCap(lineCap)
    ctx.replacePathWithStrokedPath()
    ctx.clip()
    let grad = CGGradient(colorsSpace: colorSpace, colors: colors as CFArray, locations: locations)!
    ctx.drawLinearGradient(grad, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    ctx.restoreGState()
}

// Ready-state sky-blue palette (matches KumoroOrb.swift + preview)
let c1 = rgb(92, 245, 252)
let c2 = rgb(15, 135, 255)
let c3 = rgb(41, 82, 222)
let coreColor = rgb(8, 71, 227, 0.96)
let hlColor = rgb(70, 226, 255)
let haloColor = rgb(56, 210, 255)
let tileTop = rgb(222, 238, 255)
let tileBot = rgb(176, 211, 252)

let ctx = makeTopDownContext()
let center = CGPoint(x: fsize / 2, y: fsize / 2)

// 1. Light sky-blue rounded tile
let pad = fsize * 0.085
let tile = fsize - pad * 2
let tileRadius = tile * 0.224
let tileRect = CGRect(x: pad, y: pad, width: tile, height: tile)
let tilePath = roundedRectPath(tileRect, radius: tileRadius)

ctx.saveGState()
ctx.addPath(tilePath)
ctx.clip()

let bgGrad = CGGradient(colorsSpace: colorSpace, colors: [tileTop, tileBot] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(bgGrad, start: CGPoint(x: center.x, y: pad), end: CGPoint(x: center.x, y: pad + tile), options: [])

// Ambient inner tile glow
let tileGlow = CGGradient(
    colorsSpace: colorSpace,
    colors: [rgb(56, 210, 255, 0.42), rgb(56, 210, 255, 0)] as CFArray,
    locations: [0, 1]
)!
ctx.drawRadialGradient(tileGlow, startCenter: center, startRadius: 0, endCenter: center, endRadius: tile * 0.56, options: [])

// 2. Swirling Kumoro cloud (exact KumoroOrb.swift + preview geometry at t = 0.65)
let cloudSize = tile * 0.66
let t: CGFloat = 0.65

// Outer halo
let outerHalo = CGGradient(
    colorsSpace: colorSpace,
    colors: [rgb(56, 210, 255, 0.36), rgb(15, 135, 255, 0.15), rgb(15, 135, 255, 0)] as CFArray,
    locations: [0, 0.6, 1]
)!
ctx.drawRadialGradient(
    outerHalo,
    startCenter: center,
    startRadius: cloudSize * 0.1,
    endCenter: center,
    endRadius: cloudSize * 0.62,
    options: []
)

// Composited cloud body blurred slightly to match KumoroOrb.compositingGroup().blur(...)
let cloudBody = makeBlurredLayer(radius: cloudSize * 0.022) { c in
    // 4 overlapping swirling capsules
    let lobeGrad = CGGradient(colorsSpace: colorSpace, colors: [c1, c2, c3] as CFArray, locations: [0, 0.5, 1])!
    for i in 0..<4 {
        let angle = CGFloat(i) * .pi / 2 + t * 0.5
        let w = cloudSize * 0.68
        let h = cloudSize * (0.85 + sin(angle + t) * 0.10)
        let ox = cos(angle) * cloudSize * 0.15
        let oy = sin(angle) * cloudSize * 0.13

        c.saveGState()
        c.translateBy(x: center.x + ox, y: center.y + oy)
        c.rotate(by: angle + 0.4 * sin(t))
        c.setAlpha(0.56)
        let capsule = roundedRectPath(CGRect(x: -w / 2, y: -h / 2, width: w, height: h), radius: w / 2)
        c.addPath(capsule)
        c.clip()
        c.drawLinearGradient(lobeGrad, start: CGPoint(x: -w / 2, y: -h / 2), end: CGPoint(x: w / 2, y: h / 2), options: [])
        c.restoreGState()
    }

    // Core deep-blue glow
    let coreCenter = CGPoint(x: center.x + cloudSize * 0.11 * sin(t), y: center.y + cloudSize * 0.13)
    let coreGrad = CGGradient(
        colorsSpace: colorSpace,
        colors: [coreColor, rgb(15, 135, 255, 0.62), rgb(15, 135, 255, 0)] as CFArray,
        locations: [0, 0.58, 1]
    )!
    c.drawRadialGradient(coreGrad, startCenter: coreCenter, startRadius: 0, endCenter: coreCenter, endRadius: cloudSize * 0.46, options: [])

    // Upper cyan cloud puff highlight (blurred)
    let puff = makeBlurredLayer(radius: cloudSize * 0.085) { p in
        p.setAlpha(0.88)
        p.setFillColor(hlColor)
        let cx = center.x + cloudSize * 0.17 * cos(t)
        let cy = center.y - cloudSize * 0.19
        let rx = cloudSize * 0.28
        let ry = cloudSize * 0.215
        p.fillEllipse(in: CGRect(x: cx - rx, y: cy - ry, width: rx * 2, height: ry * 2))
    }
    drawTopDownImage(puff, into: c)

    // White specular sheen (blurred)
    let sheen = makeBlurredLayer(radius: cloudSize * 0.055) { sh in
        sh.saveGState()
        sh.translateBy(x: center.x - cloudSize * 0.19, y: center.y - cloudSize * 0.26)
        sh.rotate(by: -32 * .pi / 180)
        sh.setAlpha(0.72)
        sh.setFillColor(rgb(255, 255, 255))
        let rx = cloudSize * 0.19
        let ry = cloudSize * 0.08
        sh.fillEllipse(in: CGRect(x: -rx, y: -ry, width: rx * 2, height: ry * 2))
        sh.restoreGState()
    }
    drawTopDownImage(sheen, into: c)
}
drawTopDownImage(cloudBody, into: ctx)

// 3. The pointer: a dark, rounded cursor arrow facing diagonally down-left (↙).
ctx.saveGState()
ctx.translateBy(x: center.x, y: center.y + cloudSize * 0.06)   // the cloud's body sits a little low
ctx.rotate(by: 135 * .pi / 180)   // local +x points down-left

let s = cloudSize * 0.30
// Tip at +x, two rounded back corners and a shallow notch between them.
let tip = CGPoint(x: s * 0.95, y: 0)
let upper = CGPoint(x: -s * 0.72, y: -s * 0.74)
let notch = CGPoint(x: -s * 0.36, y: 0)
let lower = CGPoint(x: -s * 0.72, y: s * 0.74)
let pointer = CGMutablePath()
let corner = s * 0.16
pointer.move(to: CGPoint(x: (tip.x + lower.x) / 2, y: (tip.y + lower.y) / 2))
pointer.addArc(tangent1End: tip, tangent2End: upper, radius: corner * 0.8)
pointer.addArc(tangent1End: upper, tangent2End: notch, radius: corner)
pointer.addArc(tangent1End: notch, tangent2End: lower, radius: corner * 1.4)
pointer.addArc(tangent1End: lower, tangent2End: tip, radius: corner)
pointer.closeSubpath()

// Soft shadow onto the cloud, then a deep-navy body with a faint top light.
ctx.setShadow(offset: CGSize(width: 0, height: cloudSize * 0.02), blur: cloudSize * 0.09, color: rgb(4, 16, 60, 0.45))
ctx.addPath(pointer)
ctx.setFillColor(rgb(12, 26, 70))
ctx.fillPath()
ctx.setShadow(offset: .zero, blur: 0, color: nil)
ctx.saveGState()
ctx.addPath(pointer)
ctx.clip()
let body = CGGradient(colorsSpace: colorSpace, colors: [rgb(10, 22, 64), rgb(26, 52, 138)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(body, start: CGPoint(x: s * 0.9, y: 0), end: CGPoint(x: -s * 0.7, y: 0), options: [])
let sheen = CGGradient(colorsSpace: colorSpace, colors: [rgb(120, 170, 255, 0.45), rgb(12, 26, 70, 0)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(sheen, start: CGPoint(x: -s * 0.5, y: -s * 0.8), end: CGPoint(x: s * 0.1, y: s * 0.3), options: [])
ctx.restoreGState()
ctx.addPath(pointer)
ctx.setStrokeColor(rgb(255, 255, 255, 0.22))
ctx.setLineWidth(cloudSize * 0.008)
ctx.strokePath()
ctx.restoreGState()

// 4. Subtle rim border inside the rounded tile
let rimRect = tileRect.insetBy(dx: 0.5, dy: 0.5)
ctx.addPath(roundedRectPath(rimRect, radius: tileRadius))
ctx.setStrokeColor(rgb(255, 255, 255, 0.6))
ctx.setLineWidth(fsize * 0.008)
ctx.strokePath()
ctx.restoreGState()

// Export exact 1024×1024 PNG
let outImage = ctx.makeImage()!
let rep = NSBitmapImageRep(cgImage: outImage)
let png = rep.representation(using: .png, properties: [:])!
try png.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
