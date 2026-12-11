import AppKit

let output = URL(fileURLWithPath: CommandLine.arguments[1])
let format = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1024, pixelsHigh: 1024,
    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
    bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: format)
let tile = NSBezierPath(roundedRect: NSRect(x: 61, y: 61, width: 902, height: 902), xRadius: 210, yRadius: 210)
NSGradient(starting: NSColor(srgbRed: 0.14, green: 0.31, blue: 0.29, alpha: 1),
           ending: NSColor(srgbRed: 0.055, green: 0.15, blue: 0.145, alpha: 1))!
    .draw(in: tile, angle: -55)
func point(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: x, y: y) }
func page(left: Bool) {
    func p(_ x: CGFloat, _ y: CGFloat) -> NSPoint { point(left ? x : 1024 - x, y) }
    let leaf = NSBezierPath()
    leaf.move(to: p(241, 643))
    leaf.curve(to: p(486, 619), controlPoint1: p(328, 679), controlPoint2: p(404, 671))
    leaf.line(to: p(486, 370))
    leaf.curve(to: p(241, 401), controlPoint1: p(411, 423), controlPoint2: p(327, 434))
    leaf.close()
    NSColor(srgbRed: 0.97, green: 0.93, blue: 0.80, alpha: 1).setFill()
    leaf.fill()
    for y in [558.0, 512.0] as [CGFloat] {
        let line = NSBezierPath()
        line.move(to: p(290, y))
        line.curve(to: p(432, y-9), controlPoint1: p(334, y+11), controlPoint2: p(385, y+8))
        NSColor(srgbRed: 0.24, green: 0.37, blue: 0.33, alpha: 0.65).setStroke()
        line.lineWidth = 14
        line.lineCapStyle = .round
        line.stroke()
    }
}
page(left: true); page(left: false)
let dash = NSBezierPath(roundedRect: NSRect(x: 414, y: 261, width: 196, height: 29), xRadius: 14, yRadius: 14)
NSColor(srgbRed: 0.96, green: 0.66, blue: 0.36, alpha: 1).setFill()
dash.fill()
NSGraphicsContext.restoreGraphicsState()
try format.representation(using: .png, properties: [:])!.write(to: output)
