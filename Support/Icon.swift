import AppKit

guard CommandLine.arguments.count > 1 else {
    fputs("Usage: swift Support/Icon.swift <output-iconset-dir>\n", stderr)
    exit(1)
}
let directory = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
for side in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = side * scale
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = NSSize(width: 512, height: 512)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        func shape(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> NSBezierPath {
            NSBezierPath(roundedRect: NSRect(x: x, y: y, width: w, height: h), xRadius: r, yRadius: r)
        }
        let blue = NSGradient(starting: NSColor(srgbRed: 0.05, green: 0.22, blue: 0.77, alpha: 1),
                              ending: NSColor(srgbRed: 0.12, green: 0.68, blue: 1, alpha: 1))!
        blue.draw(in: shape(50, 50, 412, 412, 54), angle: 72)
        NSColor.white.withAlphaComponent(0.55).setFill()
        shape(110, 212, 134, 148, 12).fill()
        NSColor.white.setFill()
        shape(266, 212, 136, 148, 12).fill()
        shape(110, 144, 292, 46, 7).fill()
        NSColor(srgbRed: 0.05, green: 0.32, blue: 0.83, alpha: 1).setFill()
        shape(275, 157, 106, 20, 4).fill()
        NSGraphicsContext.restoreGraphicsState()
        let file = "icon_\(side)x\(side)\(scale == 2 ? "@2x" : "").png"
        try rep.representation(using: .png, properties: [:])!.write(to: directory.appendingPathComponent(file))
    }
}
