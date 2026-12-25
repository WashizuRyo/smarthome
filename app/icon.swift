import AppKit
// icon.swift <出力.iconset> : アプリのアイコンを描く
let dir = CommandLine.arguments[1]
try! FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
func draw(_ px: Int) -> Data {
    let r = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                             hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: r)
    let t = NSAffineTransform(); t.scale(by: CGFloat(px) / 1024); t.concat()
    NSGradient(starting: NSColor(red: 0.2, green: 0.6, blue: 1, alpha: 1), ending: NSColor(red: 0.1, green: 0.3, blue: 0.8, alpha: 1))!
        .draw(in: NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 185, yRadius: 185), angle: -90)
    NSColor.white.set()
    NSBezierPath(roundedRect: NSRect(x: 232, y: 540, width: 560, height: 210), xRadius: 50, yRadius: 50).fill()
    NSColor(red: 0.15, green: 0.45, blue: 0.9, alpha: 1).set()
    NSBezierPath(roundedRect: NSRect(x: 300, y: 585, width: 424, height: 26), xRadius: 13, yRadius: 13).fill()
    NSColor.white.set()
    for x in [360.0, 512, 664] {
        let p = NSBezierPath(); p.lineWidth = 34; p.lineCapStyle = .round
        p.move(to: NSPoint(x: x, y: 470))
        p.curve(to: NSPoint(x: x, y: 270), controlPoint1: NSPoint(x: x - 75, y: 400), controlPoint2: NSPoint(x: x + 75, y: 340)); p.stroke()
    }
    NSGraphicsContext.restoreGraphicsState()
    return r.representation(using: .png, properties: [:])!
}
for s in [16, 32, 128, 256, 512] {
    try! draw(s).write(to: URL(fileURLWithPath: "\(dir)/icon_\(s)x\(s).png"))
    try! draw(s * 2).write(to: URL(fileURLWithPath: "\(dir)/icon_\(s)x\(s)@2x.png"))
}
