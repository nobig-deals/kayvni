// Draws the Kayvni app icon: a white envelope whose flap is a check mark, on a blue macOS tile.
// Usage: swift tools/make-icon.swift <output.png>
import AppKit

let size = 1024.0
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8,
                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext

func color(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}

// Tile on the macOS icon grid: 824 points inside 1024, corner radius 185.
let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
let tilePath = CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: color(0x000000, 0.28))
ctx.addPath(tilePath); ctx.setFillColor(color(0x1E6FF0)); ctx.fillPath()
ctx.restoreGState()
ctx.saveGState()
ctx.addPath(tilePath); ctx.clip()
let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [color(0x4A9BFF), color(0x0A63E0)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(gradient, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
ctx.restoreGState()

// Envelope.
let envelope = CGRect(x: 222, y: 300, width: 580, height: 420)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 18, color: color(0x003A8C, 0.30))
ctx.addPath(CGPath(roundedRect: envelope, cornerWidth: 52, cornerHeight: 52, transform: nil))
ctx.setFillColor(color(0xFFFFFF)); ctx.fillPath()
ctx.restoreGState()

// The flap, drawn as a check mark.
ctx.setLineCap(.round); ctx.setLineJoin(.round); ctx.setLineWidth(58)
ctx.setStrokeColor(color(0x0A63E0))
ctx.move(to: CGPoint(x: 318, y: 600))
ctx.addLine(to: CGPoint(x: 462, y: 470))
ctx.addLine(to: CGPoint(x: 712, y: 668))
ctx.strokePath()

NSGraphicsContext.current = nil
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
