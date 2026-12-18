import AppKit

/// Only capture the fixture's own window. Verify the outside of each round
/// corner in the composited output, including any hosted or Quick Look layers.
@MainActor
func capturePanel(_ window: NSWindow, named name: String, radius: CGFloat) throws {
    guard CommandLine.arguments.contains("--preview") else { return }
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.30))
    let output = URL(fileURLWithPath: ".build/\(name).png")
    let capture = Process()
    capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    capture.arguments = ["-x", "-o", "-l", String(window.windowNumber), output.path]
    try capture.run()
    capture.waitUntilExit()
    guard capture.terminationStatus == 0, let bitmap = NSBitmapImageRep(data: try Data(contentsOf: output))
    else { throw CocoaError(.fileReadUnknown) }
    let w = bitmap.pixelsWide, h = bitmap.pixelsHigh
    guard window.frame.width > 0 else { throw CocoaError(.fileReadUnknown) }
    let scale = CGFloat(w) / window.frame.width
    let r = radius * scale
    for x in 0..<Int(r) {
        for y in 0..<Int(r) where hypot(r - CGFloat(x + 1), r - CGFloat(y + 1)) > r + 1 {
            for i in [x, w - 1 - x] {
                for j in [y, h - 1 - y] {
                    let alpha = bitmap.colorAt(x: i, y: j)?.alphaComponent ?? 1
                    precondition(alpha < 0.04, "\(name) leaked at \(i), \(j) with alpha \(alpha)")
                }
            }
        }
    }
    print("PASS", name, w, h, "all four corners")
}
