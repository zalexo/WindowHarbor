import AppKit

// Original vector artwork: three window outlines on a cobalt macOS icon tile.
// Regenerate Resources/AppIcon.icns on macOS:
//   swift Tools/GenerateAppIcon.swift /tmp/WindowHarbor.iconset
//   iconutil -c icns /tmp/WindowHarbor.iconset -o Resources/AppIcon.icns
guard CommandLine.arguments.count == 2 else {
    fatalError("Usage: swift Tools/GenerateAppIcon.swift <output.iconset>")
}
let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

func drawIcon() {
    let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824),
                            xRadius: 182, yRadius: 182)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.20)
    shadow.shadowBlurRadius = 24
    shadow.shadowOffset = NSSize(width: 0, height: -12)
    shadow.set()
    NSColor(calibratedRed: 0.08, green: 0.30, blue: 0.73, alpha: 1).setFill()
    tile.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(starting: NSColor(calibratedRed: 0.07, green: 0.26, blue: 0.65, alpha: 1),
               ending: NSColor(calibratedRed: 0.19, green: 0.56, blue: 0.94, alpha: 1))!
        .draw(in: tile, angle: 90)
    NSColor.white.withAlphaComponent(0.18).setStroke()
    tile.lineWidth = 3
    tile.stroke()

    func window(_ rect: NSRect, front: Bool) {
        let outline = NSBezierPath(roundedRect: rect, xRadius: 28, yRadius: 28)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor(calibratedWhite: 0, alpha: 0.18)
        shadow.shadowBlurRadius = 20
        shadow.shadowOffset = NSSize(width: 0, height: -10)
        shadow.set()
        NSColor(calibratedRed: front ? 0.12 : 0.19, green: front ? 0.36 : 0.46,
                blue: front ? 0.76 : 0.82, alpha: 1).setFill()
        outline.fill()
        NSGraphicsContext.restoreGraphicsState()
        let ink = NSColor.white.withAlphaComponent(front ? 1 : 0.72)
        ink.setStroke()
        outline.lineWidth = 16
        outline.stroke()
        let headerY = rect.maxY - 70
        let divider = NSBezierPath()
        divider.move(to: NSPoint(x: rect.minX + 8, y: headerY))
        divider.line(to: NSPoint(x: rect.maxX - 8, y: headerY))
        divider.lineWidth = 12
        divider.stroke()
        ink.setFill()
        for index in 0..<3 {
            NSBezierPath(ovalIn: NSRect(x: rect.minX + 26 + CGFloat(index) * 26,
                                       y: headerY + 28, width: 12, height: 12)).fill()
        }
    }
    window(NSRect(x: 215, y: 438, width: 350, height: 300), front: false)
    window(NSRect(x: 459, y: 385, width: 350, height: 300), front: false)
    window(NSRect(x: 284, y: 260, width: 454, height: 344), front: true)
}

for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        try autoreleasepool {
            let pixels = points * scale
            let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels,
                pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
            NSGraphicsContext.current!.imageInterpolation = .high
            let transform = NSAffineTransform()
            transform.scale(by: CGFloat(pixels) / 1024)
            transform.concat()
            drawIcon()
            NSGraphicsContext.restoreGraphicsState()
            let suffix = scale == 2 ? "@2x" : ""
            let filename = "icon_\(points)x\(points)\(suffix).png"
            try bitmap.representation(using: .png, properties: [:])!
                .write(to: output.appendingPathComponent(filename))
        }
    }
}
print("Generated iconset: \(output.path)")
