// Draws the Scale Log app icon and writes app/AppIcon.icns.
// Run from the repo root: swift tools/make_icon.swift
// No SF Symbols are used (Apple's licence doesn't allow them in app icons).
import AppKit

func hex(_ v: UInt32, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255,
            blue: CGFloat(v & 255) / 255, alpha: a)
}

func draw(_ size: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    ctx.scaleBy(x: CGFloat(size) / 1024, y: CGFloat(size) / 1024)

    // Background tile on Apple's macOS icon grid: 824 pt square, 100 pt margin
    let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 185, yRadius: 185)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow(); shadow.shadowColor = hex(0, 0.3); shadow.shadowBlurRadius = 24
    shadow.shadowOffset = NSSize(width: 0, height: -10); shadow.set()
    hex(0x0E6E73).setFill(); tile.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(starting: hex(0x34C3B0), ending: hex(0x0B5F66))!.draw(in: tile, angle: -90)

    // The scale's glass platform
    let plate = NSRect(x: 232, y: 214, width: 560, height: 560)
    NSGraphicsContext.saveGraphicsState()
    let ps = NSShadow(); ps.shadowColor = hex(0x063A3E, 0.45); ps.shadowBlurRadius = 30
    ps.shadowOffset = NSSize(width: 0, height: -14); ps.set()
    hex(0xFFFFFF).setFill(); NSBezierPath(roundedRect: plate, xRadius: 118, yRadius: 118).fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(starting: hex(0xFFFFFF), ending: hex(0xE6F2F1))!
        .draw(in: NSBezierPath(roundedRect: plate, xRadius: 118, yRadius: 118), angle: -90)

    // Four electrode pads (it's a body composition scale)
    for x in [272.0, 672.0] {
        for y in [256.0, 590.0] {
            hex(0xB9CFCD).setFill()
            NSBezierPath(roundedRect: NSRect(x: x, y: y, width: 80, height: 142), xRadius: 40, yRadius: 40).fill()
        }
    }

    // Display with a gauge
    let disp = NSRect(x: 392, y: 592, width: 240, height: 132)
    hex(0x0F3D40).setFill(); NSBezierPath(roundedRect: disp, xRadius: 40, yRadius: 40).fill()
    let c = NSPoint(x: 512, y: 616)
    let arc = NSBezierPath()
    arc.appendArc(withCenter: c, radius: 78, startAngle: 160, endAngle: 20, clockwise: true)
    arc.lineWidth = 15; arc.lineCapStyle = .round; hex(0x5EEAD4).setStroke(); arc.stroke()
    let a = 62 * CGFloat.pi / 180
    let needle = NSBezierPath(); needle.move(to: c); needle.line(to: NSPoint(x: c.x + 66 * cos(a), y: c.y + 66 * sin(a)))
    needle.lineWidth = 12; needle.lineCapStyle = .round; hex(0xFFFFFF).setStroke(); needle.stroke()
    hex(0xFFFFFF).setFill(); NSBezierPath(ovalIn: NSRect(x: c.x - 13, y: c.y - 13, width: 26, height: 26)).fill()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let fm = FileManager.default
let set = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("AppIcon.iconset")
try? fm.removeItem(at: set)
try! fm.createDirectory(at: set, withIntermediateDirectories: true)
for s in [16, 32, 128, 256, 512] {
    try! draw(s).write(to: set.appendingPathComponent("icon_\(s)x\(s).png"))
    try! draw(s * 2).write(to: set.appendingPathComponent("icon_\(s)x\(s)@2x.png"))
}
try! draw(1024).write(to: URL(fileURLWithPath: "docs/icon.png"))
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", set.path, "-o", "app/AppIcon.icns"]
try! p.run(); p.waitUntilExit()
print(p.terminationStatus == 0 ? "wrote app/AppIcon.icns and docs/icon.png" : "iconutil failed")
