import AppKit
private final class Scenario: NSObject, NSApplicationDelegate {
    var docs = [NSWindow]()
    func applicationDidFinishLaunching(_ notice: Notification) {
        for i in 0...1 {
            let window = NSWindow(contentRect: CGRect(x: 110, y: 195, width: 440, height: 192),
                                  styleMask: [.titled, .closable, .resizable, .miniaturizable],
                                  backing: .buffered, defer: false)
            window.title = "WindowBar tab \(i)"
            window.tabbingMode = .preferred
            window.tabbingIdentifier = "test"
            window.isReleasedWhenClosed = false
            if i == 1 { docs[0].addTabbedWindow(window, ordered: .above) }
            docs.append(window)
        }
        docs[0].makeKeyAndOrderFront(nil)
        NSApp.activate()
        for i in 1...4 {
            DispatchQueue.main.asyncAfter(deadline: .now()+Double(i)*0.42) { [self] in
                docs[0].tabGroup?.selectedWindow = docs[i%2]
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now()+3.5) { NSApp.terminate(nil) }
    }
}
@main
@MainActor
struct TabTest {
    static func main() throws {
        let app = NSApplication.shared
        if CommandLine.arguments.contains("--tab-owner") {
            let owner = Scenario()
            app.setActivationPolicy(.regular)
            app.delegate = owner
            withExtendedLifetime(owner) { app.run() }
            return
        }
        let p = Process()
        p.executableURL = Bundle.main.executableURL
        p.arguments = ["--tab-owner"]
        try p.run()
        defer { if p.isRunning {p.terminate()} }
        let pid = p.processIdentifier
        let start = ProcessInfo.processInfo.systemUptime
        while NSRunningApplication(processIdentifier: pid) == nil && ProcessInfo.processInfo.systemUptime-start < 1 {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02))
        }
        guard let fixture = NSRunningApplication(processIdentifier: pid) else { exit(1) }
        let ax = AX.app(pid)
        while AX.snapshot(ax, pid: pid)?.windows.isEmpty != false && ProcessInfo.processInfo.systemUptime - start < 1 {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01))
        }
        var ids = Set<UUID>()
        var observed = [CGWindowID]()
        var maxCount = 0
        let source = WindowSource(fixture) { snapshot in
            maxCount = max(maxCount, snapshot.windows.count)
            for window in snapshot.windows where window.available {
                ids.insert(window.id)
                if let number = window.number, observed.last != number { observed.append(number) }
            }
        }
        defer { source.stop() }
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 2.55))
        print("Native tabs: active handles", observed.count, "logical identities", ids.count, "peak buttons", maxCount)
        guard maxCount == 1, ids.count == 1, Set(observed).count == 2, observed.count >= 5 else { exit(1) }
        print("PASS native tabs, one stable button")
    }
}
