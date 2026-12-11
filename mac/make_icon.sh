#!/usr/bin/env bash
# Turns icon-source.png (any square artwork with a transparent margin) into AppIcon.icns on Apple's icon grid:
# the tile is cropped to its opaque bounds, then scaled to 824 px and centered on a 1024 px canvas.
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p build/AppIcon.iconset
swift - <<'SWIFT'
import AppKit
let src = NSBitmapImageRep(data: try! Data(contentsOf: URL(fileURLWithPath: "icon-source.png")))!
var (x0, y0, x1, y1) = (src.pixelsWide, src.pixelsHigh, 0, 0)
for y in stride(from: 0, to: src.pixelsHigh, by: 2) { for x in stride(from: 0, to: src.pixelsWide, by: 2) where src.colorAt(x: x, y: y)!.alphaComponent > 0.5 {
    x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y)
} }
let crop = src.cgImage!.cropping(to: CGRect(x: x0, y: y0, width: x1 - x0 + 1, height: y1 - y0 + 1))!
let out = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1024, pixelsHigh: 1024, bitsPerSample: 8, samplesPerPixel: 4,
                           hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
let ctx = NSGraphicsContext(bitmapImageRep: out)!
NSGraphicsContext.current = ctx
ctx.imageInterpolation = .high
ctx.cgContext.draw(crop, in: CGRect(x: 100, y: 100, width: 824, height: 824))
NSGraphicsContext.restoreGraphicsState()
try! out.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "build/icon-1024.png"))
SWIFT
for s in 16 32 128 256 512; do
  sips -z $s $s build/icon-1024.png --out build/AppIcon.iconset/icon_${s}x${s}.png > /dev/null
  sips -z $((s * 2)) $((s * 2)) build/icon-1024.png --out build/AppIcon.iconset/icon_${s}x${s}@2x.png > /dev/null
done
iconutil -c icns build/AppIcon.iconset -o AppIcon.icns
echo "wrote AppIcon.icns"
