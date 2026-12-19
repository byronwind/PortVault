// Draws the PortVault app icon (macOS-style squircle with a vault door) into an .iconset.
//
//   swift scripts/make-icon.swift build/AppIcon.iconset
//   iconutil -c icns build/AppIcon.iconset -o AppIcon.icns
//
// The icon is redrawn as vectors for every size instead of being scaled down from one
// bitmap, so the 16 px version stays crisp.
import AppKit

let arguments = CommandLine.arguments
guard arguments.count == 2 else {
    FileHandle.standardError.write(Data("usage: make-icon.swift <output.iconset>\n".utf8))
    exit(2)
}
let output = URL(fileURLWithPath: arguments[1])
try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

/// The icon drawn into a `pixels` × `pixels` bitmap.
func render(pixels: Int) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    )!
    rep.size = NSSize(width: pixels, height: pixels)
    NSGraphicsContext.saveGraphicsState()
    let graphics = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = graphics
    let context = graphics.cgContext
    // Work in a 1024-point space with a top-left origin.
    context.translateBy(x: 0, y: CGFloat(pixels))
    context.scaleBy(x: CGFloat(pixels) / 1024, y: -CGFloat(pixels) / 1024)
    draw(in: context, small: pixels <= 64)
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

func draw(in context: CGContext, small: Bool) {
    func rgb(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat, _ alpha: CGFloat = 1) -> CGColor {
        CGColor(colorSpace: CGColorSpaceCreateDeviceRGB(), components: [red, green, blue, alpha])!
    }
    let center = CGPoint(x: 512, y: 512)

    // ── Background tile on the macOS icon grid ─────────────────────────────────────
    let tile = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824),
                      cornerWidth: 186, cornerHeight: 186, transform: nil)
    context.saveGState()
    context.addPath(tile)
    context.clip()
    let night = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                           colors: [rgb(0.12, 0.18, 0.34), rgb(0.03, 0.05, 0.12)] as CFArray,
                           locations: [0, 1])!
    context.drawLinearGradient(night, start: CGPoint(x: 512, y: 100), end: CGPoint(x: 512, y: 924), options: [])
    // A soft cool glow behind the vault door so it lifts off the background.
    let glow = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                          colors: [rgb(0.25, 0.42, 0.85, 0.35), rgb(0.25, 0.42, 0.85, 0)] as CFArray,
                          locations: [0, 1])!
    context.drawRadialGradient(glow, startCenter: center, startRadius: 0,
                               endCenter: center, endRadius: 430, options: [])
    context.restoreGState()

    // ── Vault door ─────────────────────────────────────────────────────────────────
    // The door is a heavy steel disc with a frame ring, bolt studs around the rim,
    // and a gold three-spoke turning handle in the centre.
    let doorRadius: CGFloat = small ? 340 : 310
    let frameRadius: CGFloat = doorRadius + (small ? 0 : 44)
    let frameWidth: CGFloat = small ? 0 : 36

    // Shadow under the whole door.
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -14), blur: 50, color: rgb(0, 0, 0, 0.6))
    context.setFillColor(rgb(0.28, 0.33, 0.42))
    context.fillEllipse(in: CGRect(x: center.x - frameRadius, y: center.y - frameRadius,
                                   width: frameRadius * 2, height: frameRadius * 2))
    context.restoreGState()

    // Frame ring: a slightly lighter steel ring around the door face.
    if !small {
        let frame = CGPath(ellipseIn: CGRect(x: center.x - frameRadius, y: center.y - frameRadius,
                                            width: frameRadius * 2, height: frameRadius * 2), transform: nil)
        let innerCut = CGPath(ellipseIn: CGRect(x: center.x - doorRadius, y: center.y - doorRadius,
                                               width: doorRadius * 2, height: doorRadius * 2), transform: nil)
        context.saveGState()
        context.addPath(frame)
        context.addPath(innerCut)
        context.fillPath(using: .evenOdd)
        let frameGrad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                   colors: [rgb(0.55, 0.60, 0.68), rgb(0.28, 0.32, 0.40)] as CFArray,
                                   locations: [0, 1])!
        context.saveGState()
        context.addPath(frame)
        context.clip()
        context.drawLinearGradient(frameGrad, start: CGPoint(x: center.x, y: center.y - frameRadius),
                                   end: CGPoint(x: center.x, y: center.y + frameRadius), options: [])
        context.restoreGState()
        context.restoreGState()
    }

    // Door face: a slightly concave steel disc.
    let face = CGPath(ellipseIn: CGRect(x: center.x - doorRadius, y: center.y - doorRadius,
                                       width: doorRadius * 2, height: doorRadius * 2), transform: nil)
    context.saveGState()
    context.addPath(face)
    context.clip()
    let steel = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                           colors: [rgb(0.44, 0.50, 0.60), rgb(0.18, 0.22, 0.30)] as CFArray,
                           locations: [0, 1])!
    context.drawLinearGradient(steel, start: CGPoint(x: center.x - doorRadius, y: center.y - doorRadius),
                               end: CGPoint(x: center.x + doorRadius, y: center.y + doorRadius), options: [])
    // A radial highlight at the upper-left so the face reads as polished metal.
    let sheen = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                           colors: [rgb(0.75, 0.80, 0.88, 0.35), rgb(0.75, 0.80, 0.88, 0)] as CFArray,
                           locations: [0, 1])!
    context.drawRadialGradient(sheen, startCenter: CGPoint(x: center.x - 110, y: center.y - 130),
                               startRadius: 0, endCenter: CGPoint(x: center.x - 110, y: center.y - 130),
                               endRadius: doorRadius * 1.1, options: [])
    context.restoreGState()

    // Bolt studs around the rim of the door face.
    if !small {
        let boltCount = 12
        let boltOrbit = doorRadius - 52
        let boltRadius: CGFloat = 15
        for index in 0..<boltCount {
            let angle = CGFloat(index) / CGFloat(boltCount) * 2 * .pi - .pi / 2
            let bx = center.x + cos(angle) * boltOrbit
            let by = center.y + sin(angle) * boltOrbit
            // Shadow + highlight for a raised look.
            context.saveGState()
            context.setShadow(offset: CGSize(width: 0, height: 4), blur: 8, color: rgb(0, 0, 0, 0.45))
            context.setFillColor(rgb(0.35, 0.40, 0.48))
            context.fillEllipse(in: CGRect(x: bx - boltRadius, y: by - boltRadius,
                                           width: boltRadius * 2, height: boltRadius * 2))
            context.restoreGState()
            // A bright specular dot on each bolt.
            context.setFillColor(rgb(0.72, 0.78, 0.86, 0.7))
            context.fillEllipse(in: CGRect(x: bx - boltRadius * 0.4, y: by - boltRadius * 0.4,
                                           width: boltRadius * 0.8, height: boltRadius * 0.8))
        }
    }

    // ── Turning handle: three spokes + hub, in brass ───────────────────────────────
    let hubRadius: CGFloat = small ? 70 : 62
    let spokeLength: CGFloat = small ? 185 : 175
    let spokeWidth: CGFloat = small ? 52 : 42
    let tipRadius: CGFloat = small ? 46 : 36
    let spokeCount = 3

    // Spoke paths: thick rounded bars from the hub to each tip.
    let spokeStart = hubRadius - 8
    for index in 0..<spokeCount {
        let angle = CGFloat(index) / CGFloat(spokeCount) * 2 * .pi - .pi / 2
        let sx = center.x + cos(angle) * spokeStart
        let sy = center.y + sin(angle) * spokeStart
        let ex = center.x + cos(angle) * (spokeStart + spokeLength)
        let ey = center.y + sin(angle) * (spokeStart + spokeLength)
        let bar = CGMutablePath()
        bar.move(to: CGPoint(x: sx, y: sy))
        bar.addLine(to: CGPoint(x: ex, y: ey))
        // Shadow pass.
        context.saveGState()
        context.addPath(bar)
        context.setLineWidth(spokeWidth)
        context.setLineCap(.round)
        context.setShadow(offset: CGSize(width: 0, height: -10), blur: 30, color: rgb(0, 0, 0, 0.5))
        context.setStrokeColor(rgb(0.45, 0.28, 0.05))
        context.strokePath()
        context.restoreGState()
        // Body pass: clip to the stroke and fill with a brass gradient.
        context.saveGState()
        context.addPath(bar)
        context.setLineWidth(spokeWidth)
        context.setLineCap(.round)
        context.replacePathWithStrokedPath()
        context.clip()
        let brass = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                               colors: [rgb(1.0, 0.84, 0.48), rgb(0.88, 0.55, 0.10)] as CFArray,
                               locations: [0, 1])!
        context.drawLinearGradient(brass, start: CGPoint(x: sx, y: sy), end: CGPoint(x: ex, y: ey), options: [])
        context.restoreGState()
        // Rounded tip knob.
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -6), blur: 16, color: rgb(0, 0, 0, 0.4))
        context.setFillColor(rgb(0.95, 0.72, 0.25))
        context.fillEllipse(in: CGRect(x: ex - tipRadius, y: ey - tipRadius,
                                       width: tipRadius * 2, height: tipRadius * 2))
        context.restoreGState()
        // Specular dot on the tip.
        context.setFillColor(rgb(1.0, 0.92, 0.65, 0.75))
        context.fillEllipse(in: CGRect(x: ex - tipRadius * 0.35, y: ey - tipRadius * 0.35,
                                       width: tipRadius * 0.7, height: tipRadius * 0.7))
    }

    // Centre hub: a brass circle with a darker inner ring for depth.
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -8), blur: 24, color: rgb(0, 0, 0, 0.5))
    context.setFillColor(rgb(0.92, 0.65, 0.15))
    context.fillEllipse(in: CGRect(x: center.x - hubRadius, y: center.y - hubRadius,
                                   width: hubRadius * 2, height: hubRadius * 2))
    context.restoreGState()
    // Inner ring for machined look.
    context.setLineWidth(small ? 10 : 8)
    context.setStrokeColor(rgb(0.65, 0.40, 0.05, 0.8))
    context.strokeEllipse(in: CGRect(x: center.x - hubRadius * 0.55, y: center.y - hubRadius * 0.55,
                                     width: hubRadius * 1.1, height: hubRadius * 1.1))
    // Keyhole slot in the very centre — ties back to the SSH key heritage.
    let keyholeW: CGFloat = small ? 18 : 14
    let keyholeH: CGFloat = small ? 38 : 30
    let keyhole = CGMutablePath()
    keyhole.addEllipse(in: CGRect(x: center.x - keyholeW / 2, y: center.y - keyholeW / 2,
                                  width: keyholeW, height: keyholeW))
    keyhole.move(to: CGPoint(x: center.x - keyholeW / 2 + 1, y: center.y))
    keyhole.addLine(to: CGPoint(x: center.x - keyholeW / 2 + 1, y: center.y + keyholeH / 2))
    keyhole.addLine(to: CGPoint(x: center.x + keyholeW / 2 - 1, y: center.y + keyholeH / 2))
    keyhole.addLine(to: CGPoint(x: center.x + keyholeW / 2 - 1, y: center.y))
    context.setFillColor(rgb(0.15, 0.09, 0.01, 0.85))
    context.addPath(keyhole)
    context.fillPath()

    // Glass edge on the background tile.
    context.addPath(CGPath(roundedRect: CGRect(x: 101, y: 101, width: 822, height: 822),
                           cornerWidth: 185, cornerHeight: 185, transform: nil))
    context.setStrokeColor(rgb(1, 1, 1, 0.12))
    context.setLineWidth(2)
    context.strokePath()
}

let entries: [(name: String, pixels: Int)] = [
    ("icon_16x16.png", 16), ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32), ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128), ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256), ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512), ("icon_512x512@2x.png", 1024),
]
for entry in entries {
    let data = render(pixels: entry.pixels).representation(using: .png, properties: [:])!
    try! data.write(to: output.appendingPathComponent(entry.name))
}
print("iconset written to \(output.path)")
