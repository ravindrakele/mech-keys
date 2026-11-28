// Renders the MechKeys app icon (a keycap with sound waves) to a 1024px PNG.
// Usage: swift scripts/make_icon.swift <out.png>
import AppKit

let size: CGFloat = 1024
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon_1024.png"

let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size),
                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext

func color(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(red: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
            blue: CGFloat(hex & 0xff) / 255, alpha: a)
}
func gradient(_ path: CGPath, _ top: UInt32, _ bottom: UInt32) {
    ctx.saveGState()
    ctx.addPath(path); ctx.clip()
    let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [color(top), color(bottom)] as CFArray, locations: [0, 1])!
    let box = path.boundingBox
    ctx.drawLinearGradient(g, start: CGPoint(x: box.midX, y: box.maxY), end: CGPoint(x: box.midX, y: box.minY), options: [])
    ctx.restoreGState()
}

// Background tile (macOS icon grid: 824px body inside 1024 canvas).
let tile = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 185, cornerHeight: 185, transform: nil)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: color(0x000000, 0.35))
ctx.addPath(tile); ctx.setFillColor(color(0x1c1f26)); ctx.fillPath()
ctx.restoreGState()
gradient(tile, 0x2b303b, 0x14161b)

// Keycap skirt and top face.
let skirt = CGPath(roundedRect: CGRect(x: 262, y: 250, width: 500, height: 470), cornerWidth: 80, cornerHeight: 80, transform: nil)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -18), blur: 30, color: color(0x000000, 0.55))
ctx.addPath(skirt); ctx.setFillColor(color(0xd9822b)); ctx.fillPath()
ctx.restoreGState()
gradient(skirt, 0xf0a04b, 0xb8661c)
let face = CGPath(roundedRect: CGRect(x: 322, y: 345, width: 380, height: 330), cornerWidth: 60, cornerHeight: 60, transform: nil)
gradient(face, 0xffc27a, 0xf29a3f)
ctx.addPath(face); ctx.setStrokeColor(color(0xffffff, 0.35)); ctx.setLineWidth(4); ctx.strokePath()

// Sound waves on both sides of the cap.
ctx.setLineCap(.round)
for (i, r) in [CGFloat(310), 372].enumerated() {
    ctx.setStrokeColor(color(0xffc27a, i == 0 ? 0.9 : 0.5))
    ctx.setLineWidth(26)
    let c = CGPoint(x: 512, y: 500)
    ctx.addArc(center: c, radius: r, startAngle: -.pi / 7, endAngle: .pi / 7, clockwise: false); ctx.strokePath()
    ctx.addArc(center: c, radius: r, startAngle: .pi - .pi / 7, endAngle: .pi + .pi / 7, clockwise: false); ctx.strokePath()
}

NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("wrote \(out)")
