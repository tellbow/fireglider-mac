// Draws AppIcon.icns: a glowing gold X on a dark tile, after the Windows editor's icon. Run: swift make_icon.swift
import AppKit

func draw(_ px: Int) -> Data {
    let s = CGFloat(px)
    let img = NSImage(size: NSSize(width: s, height: s), flipped: false) { _ in
        let ctx = NSGraphicsContext.current!.cgContext
        let tile = CGRect(x: s * 0.1, y: s * 0.1, width: s * 0.8, height: s * 0.8)  // macOS icon grid margin
        let path = CGPath(roundedRect: tile, cornerWidth: s * 0.18, cornerHeight: s * 0.18, transform: nil)
        ctx.addPath(path); ctx.clip()
        let bg = CGGradient(colorsSpace: nil, colors: [NSColor(white: 0.20, alpha: 1).cgColor, NSColor(white: 0.06, alpha: 1).cgColor] as CFArray, locations: nil)!
        ctx.drawLinearGradient(bg, start: CGPoint(x: 0, y: tile.maxY), end: CGPoint(x: 0, y: tile.minY), options: [])
        // The X: two thick strokes with tapered ends, orange glow underneath, gold gradient on top.
        let x = CGMutablePath(), a = s * 0.27, b = s * 0.73
        x.move(to: CGPoint(x: a, y: a)); x.addLine(to: CGPoint(x: b, y: b))
        x.move(to: CGPoint(x: a, y: b)); x.addLine(to: CGPoint(x: b, y: a))
        let stroke = x.copy(strokingWithWidth: s * 0.11, lineCap: .round, lineJoin: .round, miterLimit: 1)
        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: s * 0.08, color: NSColor(red: 1, green: 0.45, blue: 0, alpha: 1).cgColor)
        ctx.addPath(stroke); ctx.setFillColor(NSColor(red: 1, green: 0.55, blue: 0.1, alpha: 1).cgColor); ctx.fillPath()
        ctx.restoreGState()
        ctx.addPath(stroke); ctx.clip()
        let gold = CGGradient(colorsSpace: nil, colors: [NSColor(red: 1, green: 0.93, blue: 0.55, alpha: 1).cgColor,
                                                         NSColor(red: 0.95, green: 0.65, blue: 0.1, alpha: 1).cgColor,
                                                         NSColor(red: 0.75, green: 0.4, blue: 0.05, alpha: 1).cgColor] as CFArray,
                              locations: [0, 0.55, 1])!
        ctx.drawLinearGradient(gold, start: CGPoint(x: a, y: b), end: CGPoint(x: b, y: a), options: [])
        return true
    }
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    img.draw(in: NSRect(x: 0, y: 0, width: s, height: s))
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let set = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "build/AppIcon.iconset")
try? FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    try! draw(size).write(to: set.appendingPathComponent("icon_\(size)x\(size).png"))
    try! draw(size * 2).write(to: set.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
