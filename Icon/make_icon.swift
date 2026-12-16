// Draws the Agent Island app icon and writes AppIcon.icns next to this file.
// Run:  swift Icon/make_icon.swift   (build.sh does this when the .icns is missing)
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Icon")

func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: r, green: g, blue: b, alpha: a)
}

func draw(size: CGFloat) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size),
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    let s = size / 1024        // design on a 1024 grid
    ctx.scaleBy(x: s, y: s)

    // macOS icon tile: 824×824 rounded square centred on the canvas.
    let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
    let tilePath = CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil)

    // Drop shadow under the tile.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: NSColor.black.withAlphaComponent(0.45).cgColor)
    ctx.addPath(tilePath); ctx.setFillColor(NSColor.black.cgColor); ctx.fillPath()
    ctx.restoreGState()

    // Background: deep blue-violet gradient.
    ctx.saveGState()
    ctx.addPath(tilePath); ctx.clip()
    let bg = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                        colors: [color(0.16, 0.14, 0.30).cgColor, color(0.05, 0.05, 0.10).cgColor] as CFArray,
                        locations: [0, 1])!
    ctx.drawLinearGradient(bg, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
    // Soft glow under the island, in the four agent colours.
    let glows: [(NSColor, CGFloat)] = [(color(0.85, 0.47, 0.34), 330), (color(0.42, 0.66, 1.0), 450),
                                       (color(0.36, 0.86, 0.62), 574), (color(0.74, 0.58, 1.0), 694)]
    for (c, x) in glows {
        let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                           colors: [c.withAlphaComponent(0.35).cgColor, c.withAlphaComponent(0).cgColor] as CFArray,
                           locations: [0, 1])!
        ctx.drawRadialGradient(g, startCenter: CGPoint(x: x, y: 640), startRadius: 0,
                               endCenter: CGPoint(x: x, y: 640), endRadius: 230, options: [])
    }
    ctx.restoreGState()

    // Everything from here on sits a little lower so the tile looks balanced.
    ctx.translateBy(x: 0, y: -64)

    // The island: a black pill hanging from the top of the tile.
    let island = CGRect(x: 232, y: 672, width: 560, height: 168)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 30, color: NSColor.black.withAlphaComponent(0.6).cgColor)
    ctx.addPath(CGPath(roundedRect: island, cornerWidth: 84, cornerHeight: 84, transform: nil))
    ctx.setFillColor(NSColor.black.cgColor); ctx.fillPath()
    ctx.restoreGState()
    // Thin rim so it reads on dark backgrounds.
    ctx.addPath(CGPath(roundedRect: island.insetBy(dx: 1.5, dy: 1.5), cornerWidth: 82, cornerHeight: 82, transform: nil))
    ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.10).cgColor); ctx.setLineWidth(3); ctx.strokePath()

    // Four agent dots on the left of the island, a live status dot on the right.
    for (i, (c, _)) in glows.enumerated() {
        let r: CGFloat = 22
        let cx = 318 + CGFloat(i) * 70
        ctx.setFillColor(c.cgColor)
        ctx.fillEllipse(in: CGRect(x: cx - r, y: 756 - r, width: r * 2, height: r * 2))
    }
    ctx.setFillColor(color(0.30, 0.85, 0.45).withAlphaComponent(0.25).cgColor)
    ctx.fillEllipse(in: CGRect(x: 692, y: 722, width: 68, height: 68))
    ctx.setFillColor(color(0.30, 0.85, 0.45).cgColor)
    ctx.fillEllipse(in: CGRect(x: 708, y: 738, width: 36, height: 36))

    // Streaming text lines below the island.
    let lines: [(CGFloat, CGFloat, CGFloat)] = [(560, 0.92, 520), (470, 0.70, 430), (380, 0.48, 300)]
    for (y, a, w) in lines {
        ctx.addPath(CGPath(roundedRect: CGRect(x: 232, y: y, width: w, height: 40),
                           cornerWidth: 20, cornerHeight: 20, transform: nil))
        ctx.setFillColor(NSColor.white.withAlphaComponent(a).cgColor); ctx.fillPath()
    }
    // Typing cursor at the end of the last line.
    ctx.addPath(CGPath(roundedRect: CGRect(x: 552, y: 372, width: 26, height: 56), cornerWidth: 8, cornerHeight: 8, transform: nil))
    ctx.setFillColor(color(0.85, 0.47, 0.34).cgColor); ctx.fillPath()

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: iconset)
try! FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
        let png = draw(size: CGFloat(base * scale)).representation(using: .png, properties: [:])!
        try! png.write(to: iconset.appendingPathComponent(name))
    }
}
try! draw(size: 1024).representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent("AppIcon.png"))
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", iconset.path, "-o", out.appendingPathComponent("AppIcon.icns").path]
try! p.run(); p.waitUntilExit()
print(p.terminationStatus == 0 ? "Wrote \(out.path)/AppIcon.icns" : "iconutil failed")
