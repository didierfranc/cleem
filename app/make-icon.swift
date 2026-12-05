// Generates the Cleem icon: Resources/AppIcon.icns and the AppIcon in the App/Assets.xcassets catalog (macOS + iOS).
// `swift make-icon.swift Resources/AppIcon.icns App/Assets.xcassets/AppIcon.appiconset`
//
// Source: Resources/AppIcon-source.png, the user's drawing (polar bear in profile on a glacier-blue background).
// The image is already rounded with black corners: it is cropped to a slightly tighter rounding and the corners
// are filled with the background gradient, for a full square (iOS) or the macOS template (824 pt, ~185 corners, shadow).
import AppKit

func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(red: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
            blue: CGFloat(hex & 0xff) / 255, alpha: a)
}

let sourceURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Resources/AppIcon-source.png")
let source: CGImage = {
    guard let img = NSImage(contentsOf: sourceURL), let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
        fatalError("Source not found: \(sourceURL.path)")
    }
    return cg
}()

/// Full-frame drawing in `rect`: background gradient (corners), then the cropped source image.
func drawArt(_ ctx: CGContext, in rect: CGRect) {
    let space = CGColorSpaceCreateDeviceRGB()
    let bg = CGGradient(colorsSpace: space, colors: [rgb(0xC5F1FD), rgb(0x2AA8F8)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(bg, start: CGPoint(x: rect.minX, y: rect.maxY), end: CGPoint(x: rect.maxX, y: rect.minY), options: [])
    ctx.saveGState()
    // Enlarged by 8%: the original rounding falls under the system mask, with no edge line.
    let art = rect.insetBy(dx: -rect.width * 0.04, dy: -rect.width * 0.04)
    let r = art.width * 0.25, inset = art.width * 0.004
    ctx.addPath(CGPath(roundedRect: art.insetBy(dx: inset, dy: inset), cornerWidth: r, cornerHeight: r, transform: nil))
    ctx.clip()
    ctx.interpolationQuality = .high
    ctx.draw(source, in: art)
    ctx.restoreGState()
}

func render(_ size: CGFloat, fullBleed: Bool = false) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    let s = size / 1024
    let rect = fullBleed ? CGRect(x: 0, y: 0, width: size, height: size)
                         : CGRect(x: 100 * s, y: 100 * s, width: 824 * s, height: 824 * s)
    let shape = fullBleed ? CGPath(rect: rect, transform: nil)
                          : CGPath(roundedRect: rect, cornerWidth: 185 * s, cornerHeight: 185 * s, transform: nil)
    if !fullBleed {
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -10 * s), blur: 24 * s, color: rgb(0x000000, 0.35))
        ctx.addPath(shape); ctx.setFillColor(rgb(0x2AA8F8)); ctx.fillPath()
        ctx.restoreGState()
    }
    ctx.saveGState()
    ctx.addPath(shape); ctx.clip()
    drawArt(ctx, in: rect)
    ctx.restoreGState()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let fm = FileManager.default
let iconset = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("AppIcon.iconset")
try? fm.removeItem(at: iconset)
try! fm.createDirectory(at: iconset, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
        try! render(CGFloat(base * scale)).write(to: iconset.appendingPathComponent(name))
    }
}
let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Resources/AppIcon.icns")
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", iconset.path, "-o", out.path]
try! p.run(); p.waitUntilExit()
print("ok", out.path)

// Previews (macOS and iOS) next to the icns.
let previewDir = out.deletingLastPathComponent()
try! render(1024).write(to: previewDir.appendingPathComponent("AppIcon-preview-mac.png"))
try! render(1024, fullBleed: true).write(to: previewDir.appendingPathComponent("AppIcon-preview-ios.png"))

// Asset catalog for the universal Xcode project.
if CommandLine.arguments.count > 2 {
    let set = URL(fileURLWithPath: CommandLine.arguments[2])
    try? fm.createDirectory(at: set, withIntermediateDirectories: true)
    var images: [[String: String]] = [["filename": "ios-1024.png", "idiom": "universal", "platform": "ios", "size": "1024x1024"]]
    try! render(1024, fullBleed: true).write(to: set.appendingPathComponent("ios-1024.png"))
    for base in [16, 32, 128, 256, 512] {
        for scale in [1, 2] {
            let name = "mac-\(base)@\(scale)x.png"
            try! render(CGFloat(base * scale)).write(to: set.appendingPathComponent(name))
            images.append(["filename": name, "idiom": "mac", "scale": "\(scale)x", "size": "\(base)x\(base)"])
        }
    }
    let json: [String: Any] = ["images": images, "info": ["author": "xcode", "version": 1]]
    try! JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys])
        .write(to: set.appendingPathComponent("Contents.json"))
    let root = set.deletingLastPathComponent().appendingPathComponent("Contents.json")
    try! #"{ "info" : { "author" : "xcode", "version" : 1 } }"#.write(to: root, atomically: true, encoding: .utf8)
    print("ok", set.path)
}
