#!/usr/bin/env swift
// 由矢量路径生成所有 AppIcon 尺寸；无需外部绘图库，可重复生成以便后续调整品牌色。
import AppKit
import ImageIO
import UniformTypeIdentifiers

let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
func icon(size: Int, mac: Bool) -> CGImage {
    let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.scaleBy(x: CGFloat(size) / 1024, y: CGFloat(size) / 1024)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    defer { NSGraphicsContext.restoreGraphicsState() }
    let base = NSBezierPath(roundedRect: mac ? CGRect(x: 48, y: 48, width: 928, height: 928) : CGRect(x: 0, y: 0, width: 1024, height: 1024),
                            xRadius: mac ? 210 : 0, yRadius: mac ? 210 : 0)
    NSGradient(starting: NSColor(srgbRed: 0.08, green: 0.10, blue: 0.25, alpha: 1),
               ending: NSColor(srgbRed: 0.22, green: 0.16, blue: 0.46, alpha: 1))!.draw(in: base, angle: 45)
    // 相机轮廓与镜头光圈表达“摄影 + 后期”，避免小尺寸文字不可辨认。
    NSColor(srgbRed: 0.88, green: 0.94, blue: 1, alpha: 1).setFill()
    NSBezierPath(roundedRect: CGRect(x: 355, y: 640, width: 270, height: 115), xRadius: 40, yRadius: 40).fill()
    NSBezierPath(roundedRect: CGRect(x: 170, y: 275, width: 684, height: 420), xRadius: 100, yRadius: 100).fill()
    NSColor(srgbRed: 0.11, green: 0.15, blue: 0.30, alpha: 1).setFill()
    NSBezierPath(ovalIn: CGRect(x: 304, y: 290, width: 416, height: 416)).fill()
    let ring = NSBezierPath(ovalIn: CGRect(x: 329, y: 315, width: 366, height: 366))
    NSColor(srgbRed: 0.26, green: 0.85, blue: 0.92, alpha: 1).setStroke(); ring.lineWidth = 10; ring.stroke()
    let center = CGPoint(x: 512, y: 498)
    for index in 0..<6 {
        let angle = Double(index) * .pi / 3
        func point(_ radius: Double, _ delta: Double) -> CGPoint {
            CGPoint(x: center.x + radius * cos(angle + delta), y: center.y + radius * sin(angle + delta))
        }
        let blade = NSBezierPath()
        blade.move(to: point(160, 0)); blade.line(to: point(160, .pi / 3))
        blade.line(to: point(65, .pi / 3 + 0.28)); blade.line(to: point(65, 0.28)); blade.close()
        NSColor(calibratedHue: 0.48 + CGFloat(index) * 0.035, saturation: 0.60, brightness: 0.95, alpha: 1).setFill()
        blade.fill()
    }
    NSColor(srgbRed: 0.08, green: 0.12, blue: 0.24, alpha: 1).setFill()
    NSBezierPath(roundedRect: CGRect(x: 740, y: 605, width: 62, height: 28), xRadius: 14, yRadius: 14).fill()
    // 小星光标记后期调整；保持轮廓简洁，16px 时仍以相机和镜头为主。
    let star = NSBezierPath()
    star.move(to: CGPoint(x: 770, y: 852)); star.line(to: CGPoint(x: 790, y: 799))
    star.line(to: CGPoint(x: 842, y: 779)); star.line(to: CGPoint(x: 790, y: 759))
    star.line(to: CGPoint(x: 770, y: 706)); star.line(to: CGPoint(x: 750, y: 759))
    star.line(to: CGPoint(x: 698, y: 779)); star.line(to: CGPoint(x: 750, y: 799)); star.close()
    NSColor(srgbRed: 0.47, green: 0.94, blue: 0.94, alpha: 1).setFill(); star.fill()
    return context.makeImage()!
}
for platform in ["MacApp", "iPadApp"] {
    let catalog = root.appendingPathComponent("Apps/\(platform)/Resources/Assets.xcassets")
    let set = catalog.appendingPathComponent("AppIcon.appiconset")
    try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
    var images: [[String: String]] = []
    let sizes: [(Double, Int, String)] = platform == "MacApp"
        ? [16, 32, 128, 256, 512].flatMap { size in [1, 2].map { (Double(size), $0, "mac") } }
        : [(20, 1, "ipad"), (20, 2, "ipad"), (29, 1, "ipad"), (29, 2, "ipad"),
           (40, 1, "ipad"), (40, 2, "ipad"), (76, 1, "ipad"), (76, 2, "ipad"), (83.5, 2, "ipad"),
           (20, 2, "iphone"), (20, 3, "iphone"), (29, 2, "iphone"), (29, 3, "iphone"),
           (40, 2, "iphone"), (40, 3, "iphone"), (60, 2, "iphone"), (60, 3, "iphone"), (1024, 1, "ios-marketing")]
    for (points, scale, idiom) in sizes {
        let pixels = Int(points * Double(scale))
        let name = "icon-\(pixels).png"
        let destination = CGImageDestinationCreateWithURL(set.appendingPathComponent(name) as CFURL, UTType.png.identifier as CFString, 1, nil)!
        // iPhone 和 iPad 的商店图标使用不透明背景，写入前移除 alpha 通道。
        var bitmap = icon(size: pixels, mac: platform == "MacApp")
        if platform == "iPadApp" {
            let opaque = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                                   space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            opaque.draw(bitmap, in: CGRect(x: 0, y: 0, width: pixels, height: pixels)); bitmap = opaque.makeImage()!
        }
        CGImageDestinationAddImage(destination, bitmap, nil)
        precondition(CGImageDestinationFinalize(destination))
        let dimension = points == points.rounded() ? String(Int(points)) : String(points)
        images.append(["filename": name, "idiom": idiom, "size": "\(dimension)x\(dimension)", "scale": "\(scale)x"])
    }
    let info: [String: Any] = ["author": "xcode", "version": 1]
    try JSONSerialization.data(withJSONObject: ["images": images, "info": info], options: [.prettyPrinted, .sortedKeys]).write(to: set.appendingPathComponent("Contents.json"))
    try JSONSerialization.data(withJSONObject: ["info": info], options: [.prettyPrinted, .sortedKeys]).write(to: catalog.appendingPathComponent("Contents.json"))
}
