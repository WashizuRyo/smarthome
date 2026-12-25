import AppKit
// swift icon.swift <出力.png> : iPhone アプリのアイコン (家と電波) を描く。App Store 形式に合わせて透明部分なし
let c = CGContext(data: nil, width: 1024, height: 1024, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
let top = NSColor(srgbRed: 0.36, green: 0.42, blue: 0.98, alpha: 1), bottom = NSColor(srgbRed: 0.20, green: 0.18, blue: 0.68, alpha: 1)
NSGradient(starting: top, ending: bottom)!.draw(in: NSRect(x: 0, y: 0, width: 1024, height: 1024), angle: -90)

// 角を丸くするため、塗ったうえで同じ色の太い線でなぞる
let house = NSBezierPath()
house.move(to: NSPoint(x: 512, y: 800))
for (x, y) in [(212, 540), (272, 540), (272, 250), (752, 250), (752, 540), (812, 540)] { house.line(to: NSPoint(x: x, y: y)) }
house.close(); house.lineWidth = 64; house.lineJoinStyle = .round
NSColor.white.set(); house.fill(); house.stroke()

let mark = NSColor(srgbRed: 0.28, green: 0.29, blue: 0.84, alpha: 1), center = NSPoint(x: 512, y: 320)
mark.set()
NSBezierPath(ovalIn: NSRect(x: center.x - 38, y: center.y - 38, width: 76, height: 76)).fill()
for radius in [130.0, 230] {
    let arc = NSBezierPath(); arc.lineWidth = 50; arc.lineCapStyle = .round
    arc.appendArc(withCenter: center, radius: radius, startAngle: 45, endAngle: 135); arc.stroke()
}
try! NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])!
    .write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
