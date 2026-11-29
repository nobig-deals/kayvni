// Draws the Kayvni app icon: a head above a chevron, with a faint copy of the head a little higher,
// so the head has just dipped in a nod. Black on an off-white macOS tile.
// Usage: swift tools/make-icon.swift <folder>
// Writes icon_16.png … icon_1024.png into the folder (App/Resources/Assets.xcassets/AppIcon.appiconset).
import AppKit

func color(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}

func draw(pixels: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    // Everything below is drawn on a 1024 grid and scaled to the requested size.
    ctx.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)

    // Tile on the macOS icon grid: 824 points inside 1024, corner radius 185.
    let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
    let tilePath = CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: color(0x000000, 0.22))
    ctx.addPath(tilePath); ctx.setFillColor(color(0xEFEDE8)); ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(tilePath); ctx.clip()
    let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [color(0xF7F6F3), color(0xE6E4DE)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(gradient, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
    ctx.restoreGState()

    let ink = color(0x111111)
    let head = CGPoint(x: 512, y: 604), radius = 92.0

    // The head a moment earlier. Below 64 px it only blurs the head, so small sizes leave it out.
    if pixels >= 64 {
        ctx.setFillColor(color(0xD2D0CA))
        ctx.fillEllipse(in: CGRect(x: head.x - radius, y: head.y + 80 - radius, width: radius * 2, height: radius * 2))
    }
    ctx.setFillColor(ink)
    ctx.fillEllipse(in: CGRect(x: head.x - radius, y: head.y - radius, width: radius * 2, height: radius * 2))

    // The chevron under the head.
    ctx.setLineCap(.round); ctx.setLineJoin(.round); ctx.setLineWidth(pixels >= 64 ? 58 : 72)
    ctx.setStrokeColor(ink)
    ctx.move(to: CGPoint(x: 338, y: 474))
    ctx.addLine(to: CGPoint(x: 512, y: 300))
    ctx.addLine(to: CGPoint(x: 686, y: 474))
    ctx.strokePath()

    NSGraphicsContext.current = nil
    return rep.representation(using: .png, properties: [:])!
}

let folder = URL(fileURLWithPath: CommandLine.arguments[1])
for pixels in [16, 32, 64, 128, 256, 512, 1024] {
    try! draw(pixels: pixels).write(to: folder.appending(path: "icon_\(pixels).png"))
}
