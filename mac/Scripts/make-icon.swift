// 生成 Resources/AppIcon.icns：swift Scripts/make-icon.swift
import AppKit

let set = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon.iconset")
try? FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)

func draw(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let t = NSAffineTransform(); t.scale(by: CGFloat(px) / 1024); t.concat()
    // 苹果的图标网格：1024 画布里 824 的圆角方块。
    let plate = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 186, yRadius: 186)
    NSGradient(starting: NSColor(white: 0.24, alpha: 1), ending: NSColor(white: 0.09, alpha: 1))!.draw(in: plate, angle: -90)
    func ring(_ radius: CGFloat, _ used: CGFloat, _ color: NSColor) {
        let c = NSPoint(x: 512, y: 512)
        let track = NSBezierPath(); track.appendArc(withCenter: c, radius: radius, startAngle: 0, endAngle: 360)
        track.lineWidth = 72; NSColor(white: 1, alpha: 0.13).setStroke(); track.stroke()
        let arc = NSBezierPath(); arc.appendArc(withCenter: c, radius: radius, startAngle: 90, endAngle: 90 - 360 * used, clockwise: true)
        arc.lineWidth = 72; arc.lineCapStyle = .round; color.setStroke(); arc.stroke()
    }
    ring(280, 0.72, .systemGreen)
    ring(180, 0.45, .systemTeal)
    return rep.representation(using: .png, properties: [:])!
}
for s in [16, 32, 128, 256, 512] {
    try draw(s).write(to: set.appendingPathComponent("icon_\(s)x\(s).png"))
    try draw(s * 2).write(to: set.appendingPathComponent("icon_\(s)x\(s)@2x.png"))
}
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", set.path, "-o", "Resources/AppIcon.icns"]
try p.run(); p.waitUntilExit()
