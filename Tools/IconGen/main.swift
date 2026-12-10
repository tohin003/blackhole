// Draws the Blackhole mark and writes every icon made from it. Run by scripts/make-icons.sh:
//   swiftc Tools/IconGen/main.swift -o icongen && icongen <output root>
// The mark is drawn in a 1000 x 1000 design space, y pointing down, with the same numbers as
// docs/logo/blackhole-mark.svg, so either can be checked against the other.
import AppKit

// MARK: - The mark

struct MarkStyle {
    enum Ink { case color, mono, template(locked: Bool) }
    var ink: Ink = .color
    /// Thickens the light for small renderings, where hairlines vanish (1 = the master proportions).
    var weight: CGFloat = 1
    /// Glyph only: lay the streak level on one pixel row, for 1x where a tilted hairline smears.
    var levelStreak = false
}

enum Mark {
    static let centre = CGPoint(x: 500, y: 515)
    static let horizon: CGFloat = 190
    static let ringWidth: CGFloat = 15
    // The band: one lens-shaped streak of light in front of the horizon, fine at both tips.
    static let streakCentre = CGPoint(x: 500, y: 545)
    static let tilt: CGFloat = -3.5 * .pi / 180
    static let streakHalfLength: CGFloat = 410
    static let streakBulge = (up: CGFloat(32), down: CGFloat(40))  // a cubic's bulge; the thickness is 0.75 of their sum
    // The disc's far side, lensed: a halo over the horizon (thickest at the top) and a fainter one under it.
    static let haloRadius: CGFloat = 262
    static let haloWidth: CGFloat = 10
    static let haloInnerDrop: CGFloat = 26
    static let underRadius: CGFloat = 232
    static let underWidth: CGFloat = 4
    static let underInnerLift: CGFloat = 8
    static let underAlpha: CGFloat = 0.6
    static let glow: CGFloat = 34

    static let warm = CGColor(srgbRed: 1, green: 0.957, blue: 0.878, alpha: 1)   // #FFF4E0
    static let amber = CGColor(srgbRed: 1, green: 0.706, blue: 0.353, alpha: 1)  // #FFB45A
    static let amberDim = CGColor(srgbRed: 0.784, green: 0.553, blue: 0.278, alpha: 1)  // #C88D47, the receding side
}

/// Draws the mark filling `rect` (a square; the mark keeps its own margin inside it).
func drawMark(_ ctx: CGContext, in rect: CGRect, style: MarkStyle = MarkStyle()) {
    ctx.saveGState()
    defer { ctx.restoreGState() }
    ctx.translateBy(x: rect.minX, y: rect.maxY)
    ctx.scaleBy(x: rect.width / 1000, y: -rect.height / 1000)
    if case .template(let locked) = style.ink {
        drawGlyph(ctx, locked: locked, weight: style.weight, level: style.levelStreak)
        return
    }
    let w = style.weight
    let mono = if case .mono = style.ink { true } else { false }
    let c = Mark.centre
    let ringRadius = Mark.horizon + Mark.ringWidth * w / 2
    let ring = circle(c, ringRadius).copy(strokingWithWidth: Mark.ringWidth * w, lineCap: .butt, lineJoin: .miter,
                                          miterLimit: 4)
    // Each lensed arc shows only on its own side of the streak, so it seems to rise out of it.
    let above = CGPath(rect: CGRect(x: -2000, y: -2000, width: 4000, height: 2000), transform: [streakTransform])
    let below = CGPath(rect: CGRect(x: -2000, y: 0, width: 4000, height: 2000), transform: [streakTransform])
    let halo = CGMutablePath()
    halo.addPath(circle(c, Mark.haloRadius + Mark.haloWidth * w / 2))
    halo.addPath(circle(CGPoint(x: c.x, y: c.y + Mark.haloInnerDrop * w), Mark.haloRadius - Mark.haloWidth * w / 2))
    let under = CGMutablePath()
    under.addPath(circle(c, Mark.underRadius + Mark.underWidth * w / 2))
    under.addPath(circle(CGPoint(x: c.x, y: c.y - Mark.underInnerLift * w), Mark.underRadius - Mark.underWidth * w / 2))

    ctx.saveGState()
    ctx.addPath(above)
    ctx.clip()
    fillLight(ctx, [halo], mono: mono)
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(below)
    ctx.clip()
    ctx.setAlpha(Mark.underAlpha)
    fillLight(ctx, [under], mono: mono)
    ctx.restoreGState()
    // The horizon and its photon ring.
    ctx.addPath(circle(c, ringRadius))
    ctx.setFillColor(CGColor(gray: 0, alpha: 1))
    ctx.fillPath()
    fillLight(ctx, [ring], mono: mono, glow: Mark.glow * w)
    // In front: the near side of the disc, one streak across the horizon.
    fillLight(ctx, [streakPath(w)], mono: mono)
}

private func circle(_ c: CGPoint, _ r: CGFloat) -> CGPath {
    CGPath(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r), transform: nil)
}

private var streakTransform: CGAffineTransform {
    CGAffineTransform(translationX: Mark.streakCentre.x, y: Mark.streakCentre.y).rotated(by: Mark.tilt)
}

/// A lens between two cubics that meet at the tips: thickest in the middle, where it crosses the horizon.
private func streakPath(_ w: CGFloat) -> CGPath {
    let l = Mark.streakHalfLength, k: CGFloat = 0.55, up = Mark.streakBulge.up * w, down = Mark.streakBulge.down * w
    let t = streakTransform
    let path = CGMutablePath()
    path.move(to: CGPoint(x: -l, y: 0), transform: t)
    path.addCurve(to: CGPoint(x: l, y: 0), control1: CGPoint(x: -k * l, y: -up), control2: CGPoint(x: k * l, y: -up),
                  transform: t)
    path.addCurve(to: CGPoint(x: -l, y: 0), control1: CGPoint(x: k * l, y: down), control2: CGPoint(x: -k * l, y: down),
                  transform: t)
    path.closeSubpath()
    return path
}

/// Fills the shapes (even-odd) with the light: warm white on the approaching left, easing into a dimmer amber.
private func fillLight(_ ctx: CGContext, _ paths: [CGPath], mono: Bool, glow: CGFloat = 0) {
    if glow > 0 {
        // A soft bloom under the light, drawn as the shadow of an opaque copy pushed far off the canvas.
        ctx.saveGState()
        let scale = ctx.userSpaceToDeviceSpaceTransform.a
        ctx.setShadow(offset: CGSize(width: 10000 * scale, height: 0), blur: glow * scale,
                      color: (mono ? CGColor(gray: 1, alpha: 0.55) : Mark.amber.copy(alpha: 0.55)!))
        ctx.translateBy(x: -10000, y: 0)
        for path in paths { ctx.addPath(path) }
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fillPath(using: .evenOdd)
        ctx.restoreGState()
    }
    ctx.saveGState()
    for path in paths { ctx.addPath(path) }
    ctx.clip(using: .evenOdd)
    let colors: [CGColor] = mono
        ? [CGColor(gray: 1, alpha: 1), CGColor(gray: 0.82, alpha: 1), CGColor(gray: 0.5, alpha: 1)]
        : [Mark.warm, Mark.warm, Mark.amber, Mark.amberDim]
    let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors as CFArray,
                              locations: mono ? [0, 0.35, 1] : [0, 0.3, 0.78, 1])!
    ctx.drawLinearGradient(gradient, start: CGPoint(x: 80, y: 0), end: CGPoint(x: 920, y: 0),
                           options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    ctx.restoreGState()
}

/// The menu bar glyph: one ink, so the horizon is a hole in the ring (awake) or a solid disc (locked), with
/// one tapered streak across it.
private func drawGlyph(_ ctx: CGContext, locked: Bool, weight: CGFloat, level: Bool) {
    let c = CGPoint(x: 500, y: 500), ringR: CGFloat = 333, ringStroke = 72 * weight
    // Level, the streak is one 1 pt row with a 1 pt clear gap either side.
    let gap: CGFloat = level ? 1000 / 18 : 44
    // The streak's axis sits on a pixel row's centre at 1x (9.5 pt), so it stays one crisp row.
    let t = CGAffineTransform(translationX: 500, y: 527.8).rotated(by: level ? 0 : Mark.tilt)
    let l: CGFloat = 480, bulge = level ? 1000 / 18 / 1.5 : 48 * weight
    let streak = CGMutablePath()
    streak.move(to: CGPoint(x: -l, y: 0), transform: t)
    streak.addCurve(to: CGPoint(x: l, y: 0), control1: CGPoint(x: -0.4 * l, y: -bulge), control2: CGPoint(x: 0.4 * l, y: -bulge),
                    transform: t)
    streak.addCurve(to: CGPoint(x: -l, y: 0), control1: CGPoint(x: 0.4 * l, y: bulge), control2: CGPoint(x: -0.4 * l, y: bulge),
                    transform: t)
    streak.closeSubpath()
    ctx.setFillColor(CGColor(gray: 0, alpha: 1))
    ctx.addPath(circle(c, ringR + ringStroke / 2))
    if !locked { ctx.addPath(circle(c, ringR - ringStroke / 2)) }
    ctx.fillPath(using: .evenOdd)
    // The streak passes in front, cut clear of the horizon it crosses.
    ctx.setBlendMode(.clear)
    ctx.addPath(streak)
    ctx.fillPath()
    ctx.addPath(streak)
    ctx.setLineWidth(2 * gap)
    ctx.setLineJoin(.round)
    ctx.strokePath()
    ctx.setBlendMode(.normal)
    ctx.addPath(streak)
    ctx.fillPath()
}

// MARK: - Fields and plates

enum Field {
    case standard, dark, tinted

    var colors: [CGColor] {
        switch self {
        case .standard: [CGColor(srgbRed: 0.098, green: 0.094, blue: 0.106, alpha: 1), CGColor(srgbRed: 0.031, green: 0.031, blue: 0.035, alpha: 1)]
        case .dark: [CGColor(srgbRed: 0.055, green: 0.053, blue: 0.06, alpha: 1), CGColor(gray: 0, alpha: 1)]
        case .tinted: [CGColor(gray: 0, alpha: 1), CGColor(gray: 0, alpha: 1)]
        }
    }
}

/// The near-black field: a faint radial lift behind the mark, falling to black at the edges.
func drawField(_ ctx: CGContext, in rect: CGRect, _ field: Field) {
    let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: field.colors as CFArray,
                              locations: [0, 1])!
    let centre = CGPoint(x: rect.midX, y: rect.midY + rect.height * 0.04)
    ctx.drawRadialGradient(gradient, startCenter: centre, startRadius: 0, endCenter: centre,
                           endRadius: rect.width * 0.75, options: [.drawsAfterEndLocation])
}

/// The macOS icon shape: a rounded square with continuous corners. Its outline was checked against
/// Calculator.app's icon mask at 1024 px and matches within 2 px.
func macPlate(_ rect: CGRect) -> CGPath {
    let radius = rect.width * 0.225, extent = radius * 1.528, n: CGFloat = 3.3
    let path = CGMutablePath()
    // One corner as a superellipse quadrant, rotated to each corner in turn.
    let corners: [(CGPoint, CGFloat, CGFloat)] = [
        (CGPoint(x: rect.maxX - extent, y: rect.maxY - extent), 1, 1),
        (CGPoint(x: rect.minX + extent, y: rect.maxY - extent), -1, 1),
        (CGPoint(x: rect.minX + extent, y: rect.minY + extent), -1, -1),
        (CGPoint(x: rect.maxX - extent, y: rect.minY + extent), 1, -1),
    ]
    for (index, (centre, sx, sy)) in corners.enumerated() {
        for step in 0...32 {
            var angle = CGFloat(step) / 32 * .pi / 2
            if index % 2 == 1 { angle = .pi / 2 - angle }
            let point = CGPoint(x: centre.x + sx * extent * pow(cos(angle), 2 / n),
                                y: centre.y + sy * extent * pow(sin(angle), 2 / n))
            if index == 0 && step == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
    }
    path.closeSubpath()
    return path
}

// MARK: - Output

func render(_ width: Int, _ height: Int, gray: Bool = false, opaque: Bool = false,
            _ draw: (CGContext, CGRect) -> Void) -> CGImage {
    let space = gray ? CGColorSpaceCreateDeviceGray() : CGColorSpace(name: CGColorSpace.sRGB)!
    let alpha: CGImageAlphaInfo = opaque ? .noneSkipLast : .premultipliedLast
    let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                        bitmapInfo: alpha.rawValue)!
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high
    draw(ctx, CGRect(x: 0, y: 0, width: width, height: height))
    return ctx.makeImage()!
}

func write(_ image: CGImage, to path: String) {
    let url = URL(fileURLWithPath: path)
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else {
        fatalError("couldn't open \(path)")
    }
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else { fatalError("couldn't write \(path)") }
}

func writeText(_ text: String, to path: String) {
    let url = URL(fileURLWithPath: path)
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    do { try text.write(to: url, atomically: true, encoding: .utf8) } catch { fatalError("couldn't write \(path): \(error)") }
}

/// Small renderings get heavier light, so the ring and band survive at 16 px.
func weight(forMarkPixels px: CGFloat) -> CGFloat {
    min(2.4, max(1, 260 / px))
}

func iosIcon(_ field: Field) -> CGImage {
    render(1024, 1024, opaque: true) { ctx, rect in
        drawField(ctx, in: rect, field)
        let side = rect.width * 0.9
        let markRect = CGRect(x: rect.midX - side / 2, y: rect.midY - side / 2, width: side, height: side)
        drawMark(ctx, in: markRect, style: MarkStyle(ink: field == .tinted ? .mono : .color))
    }
}

func macIcon(_ size: Int) -> CGImage {
    render(size, size) { ctx, rect in
        let s = rect.width / 1024
        let plateRect = CGRect(x: 100 * s, y: 100 * s, width: 824 * s, height: 824 * s)
        let plate = macPlate(plateRect)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -8 * s), blur: 28 * s, color: CGColor(gray: 0, alpha: 0.22))
        ctx.addPath(plate)
        ctx.setFillColor(CGColor(gray: 0, alpha: 1))
        ctx.fillPath()
        ctx.restoreGState()
        ctx.saveGState()
        ctx.addPath(plate)
        ctx.clip()
        drawField(ctx, in: plateRect, .standard)
        let side = plateRect.width * 0.92
        drawMark(ctx, in: CGRect(x: plateRect.midX - side / 2, y: plateRect.midY - side / 2, width: side, height: side),
                 style: MarkStyle(weight: weight(forMarkPixels: side)))
        ctx.restoreGState()
        // A faint edge keeps the black plate apart from a dark Dock.
        ctx.addPath(plate)
        ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.09))
        ctx.setLineWidth(max(1, 2 * s))
        ctx.strokePath()
    }
}

let imagesetContents = """
{
  "images" : [
    { "filename" : "%@.png", "idiom" : "universal", "scale" : "1x" },
    { "filename" : "%@@2x.png", "idiom" : "universal", "scale" : "2x" },
    { "filename" : "%@@3x.png", "idiom" : "universal", "scale" : "3x" }
  ],
  "info" : { "author" : "xcode", "version" : 1 },
  "properties" : { "template-rendering-intent" : "template" }
}

"""

let root = CommandLine.arguments.dropFirst().first ?? FileManager.default.currentDirectoryPath
let iosSet = "\(root)/iOS/App/Assets.xcassets/AppIcon.appiconset"
let macCatalog = "\(root)/Mac/App/Assets.xcassets"

// iPhone: full-bleed opaque squares; the system applies the mask.
write(iosIcon(.standard), to: "\(iosSet)/AppIcon-1024.png")
write(iosIcon(.dark), to: "\(iosSet)/AppIcon-1024-dark.png")
write(iosIcon(.tinted), to: "\(iosSet)/AppIcon-1024-tinted.png")
write(iosIcon(.standard), to: "\(root)/docs/logo/icon-1024.png")

// Mac: the plate, margin and shadow are part of the artwork.
for size in [16, 32, 64, 128, 256, 512, 1024] {
    write(macIcon(size), to: "\(macCatalog)/AppIcon.appiconset/icon_\(size).png")
}

// Menu bar: 18 pt template glyphs, black with alpha.
for (name, locked) in [("MenuBarIcon", false), ("MenuBarIconLocked", true)] {
    let folder = "\(macCatalog)/\(name).imageset"
    for scale in 1...3 {
        let px = 18 * scale
        let image = render(px, px, gray: true) { ctx, rect in
            drawMark(ctx, in: rect, style: MarkStyle(ink: .template(locked: locked), weight: scale == 1 ? 1.15 : 1,
                                                     levelStreak: scale == 1))
        }
        write(image, to: "\(folder)/\(name)\(scale == 1 ? "" : "@\(scale)x").png")
    }
    writeText(String(format: imagesetContents, name, name, name), to: "\(folder)/Contents.json")
}
print("icons written to \(root)")
