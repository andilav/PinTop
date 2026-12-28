#!/usr/bin/env swift
// Generates AppIcon.icns for PinTop: rounded square with gradient and a white pin.
import AppKit

func render(px: Int) -> NSBitmapImageRep {
    let s = CGFloat(px)
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil,
                                     pixelsWide: px, pixelsHigh: px,
                                     bitsPerSample: 8, samplesPerPixel: 4,
                                     hasAlpha: true, isPlanar: false,
                                     colorSpaceName: .deviceRGB,
                                     bytesPerRow: 0, bitsPerPixel: 0) else {
        fatalError("bitmap")
    }
    rep.size = NSSize(width: s, height: s)
    NSGraphicsContext.saveGraphicsState()
    let ctx = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = ctx
    let cg = ctx.cgContext
    cg.clear(CGRect(x: 0, y: 0, width: s, height: s))

    let inset = s * 0.085
    let rect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let radius = rect.width * 0.2237
    let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)

    // Background gradient (top lighter, bottom deeper)
    cg.saveGState()
    cg.addPath(path)
    cg.clip()
    let top = NSColor(calibratedRed: 0.42, green: 0.56, blue: 1.00, alpha: 1).cgColor
    let bottom = NSColor(calibratedRed: 0.15, green: 0.25, blue: 0.78, alpha: 1).cgColor
    if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                             colors: [top, bottom] as CFArray,
                             locations: [0, 1]) {
        cg.drawLinearGradient(grad,
                              start: CGPoint(x: 0, y: rect.maxY),
                              end: CGPoint(x: 0, y: rect.minY),
                              options: [])
    }
    // Soft highlight in the upper part
    let hi = NSColor.white.withAlphaComponent(0.20).cgColor
    let clear = NSColor.white.withAlphaComponent(0.0).cgColor
    if let g2 = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                           colors: [hi, clear] as CFArray,
                           locations: [0, 1]) {
        cg.drawLinearGradient(g2,
                              start: CGPoint(x: 0, y: rect.maxY),
                              end: CGPoint(x: 0, y: rect.midY),
                              options: [])
    }
    cg.restoreGState()

    // Subtle inner border
    cg.saveGState()
    cg.addPath(path)
    cg.setStrokeColor(NSColor.white.withAlphaComponent(0.22).cgColor)
    cg.setLineWidth(max(1, s * 0.008))
    cg.strokePath()
    cg.restoreGState()

    // White pin (SF Symbol)
    let cfg = NSImage.SymbolConfiguration(pointSize: rect.width * 0.46, weight: .semibold)
        .applying(NSImage.SymbolConfiguration(paletteColors: [NSColor.white]))
    if let sym = NSImage(systemSymbolName: "pin.fill", accessibilityDescription: nil)?
        .withSymbolConfiguration(cfg) {
        let sz = sym.size
        let maxSide = rect.width * 0.50
        let scale = min(maxSide / max(sz.width, 1), maxSide / max(sz.height, 1))
        let w = sz.width * scale
        let h = sz.height * scale
        let drawRect = CGRect(x: rect.midX - w / 2, y: rect.midY - h / 2, width: w, height: h)
        cg.saveGState()
        cg.setShadow(offset: CGSize(width: 0, height: -s * 0.012),
                     blur: s * 0.045,
                     color: NSColor.black.withAlphaComponent(0.35).cgColor)
        sym.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1.0)
        cg.restoreGState()
    }

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let dir = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let iconset = dir.appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: iconset)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

let entries: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024)
]

var cache: [Int: Data] = [:]
for (name, px) in entries {
    let data: Data
    if let cached = cache[px] {
        data = cached
    } else {
        let rep = render(px: px)
        guard let png = rep.representation(using: .png, properties: [:]) else {
            fatalError("png")
        }
        cache[px] = png
        data = png
    }
    try data.write(to: iconset.appendingPathComponent(name))
}

let icns = dir.appendingPathComponent("AppIcon.icns")
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", iconset.path, "-o", icns.path]
try p.run()
p.waitUntilExit()
guard p.terminationStatus == 0 else {
    fatalError("iconutil failed")
}
print("AppIcon.icns created")
