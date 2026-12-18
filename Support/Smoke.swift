import AppKit
import ApplicationServices

/// A disposable, separate AppKit process. Only its own two windows receive AX writes.
private final class Fixture: NSObject, NSApplicationDelegate {
    var windows: [NSWindow] = []
    func applicationDidFinishLaunching(_ notification: Notification) {
        let count = CommandLine.arguments.contains("--four") ? 4 : 2
        for offset in 0..<count {
            let bounds = NSRect(x: 110 + offset * 385, y: 185 + offset * 70, width: 340, height: 180)
            let window = NSWindow(contentRect: bounds, styleMask: [.titled, .closable, .resizable, .miniaturizable],
                                  backing: .buffered, defer: false)
            if CommandLine.arguments.contains("--split-fixture") {
                window.minSize = NSSize(width: 280, height: 150)
            }
            if CommandLine.arguments.contains("--fixed") {
                window.styleMask.remove(.resizable)
                window.minSize = window.frame.size
                window.maxSize = window.frame.size
            }
            window.title = "WindowBar 测试 " + String(getpid())
            window.isReleasedWhenClosed = false
            window.makeKeyAndOrderFront(nil)
            windows.append(window)
        }
        NSApp.activate()
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { NSApp.terminate(nil) }
    }
}

private struct Failed: Error { let message: String }

@main
@MainActor
struct Smoke {
    static func main() {
        if CommandLine.arguments.contains("--fixture") {
            let app = NSApplication.shared
            let delegate = Fixture()
            app.setActivationPolicy(CommandLine.arguments.contains("--regular") ? .regular : .accessory)
            app.delegate = delegate
            withExtendedLifetime(delegate) { app.run() }
            return
        }
        do { try run() }
        catch { print("FAIL", error); exit(1) }
    }

    static func check(_ ok: Bool, _ message: String) throws {
        if !ok { throw Failed(message: message) }
    }

    static func until(_ timeout: TimeInterval = 1.6, _ predicate: () -> Bool) -> Bool {
        let start = ProcessInfo.processInfo.systemUptime
        while ProcessInfo.processInfo.systemUptime - start < timeout {
            if predicate() { return true }
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.004))
        }
        return predicate()
    }

    static func run() throws {
        try check(AXIsProcessTrusted(), "CLI lacks Accessibility access")
        _ = NSApplication.shared
        let child = Process()
        child.executableURL = Bundle.main.executableURL!
        let fixed = CommandLine.arguments.contains("--fixed")
        let regular = CommandLine.arguments.contains("--regular")
        child.arguments = fixed ? ["--fixture", "--fixed"] : ["--fixture"]
        if regular { child.arguments?.append("--regular") }
        try child.run()
        defer { if child.isRunning { child.terminate() } }
        let pid = child.processIdentifier
        let owner = AX.app(pid)
        try check(until { AX.snapshot(owner, pid: pid)?.windows.count == 2 }, "fixture didn't open two windows")
        guard let app = NSRunningApplication(processIdentifier: pid),
              let snapshot = AX.snapshot(owner, pid: pid) else { throw Failed(message: "missing fixture") }
        if regular {
            // A just-started executable changes its activation policy during launch.
            try check(until { app.isFinishedLaunching && app.activationPolicy == .regular }, "fixture launch")
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.20))
        }
        let targets = snapshot.windows
        try check(targets.count == 2 && targets[0].title == targets[1].title && targets[0].element != targets[1].element,
                  "duplicate titles should have distinct identities")
        let initial = targets.map { AX.frame($0.element) }
        var observed: WindowSnapshot?
        let source = WindowSource(app) { observed = $0 }
        defer { source.stop() }
        try check(until { observed?.windows.count == 2 }, "missing initial observer snapshot")
        let actions = WindowActions()
        if fixed {
            let screen = NSScreen.screens[0]
            let display = Display(frame: screen.frame, visible: screen.visibleFrame, primaryTop: screen.frame.maxY)
            var result: Bool?
            actions.perform(.arrange(.right, display), on: targets[0], app: app) { result = $0 }
            try check(until { result != nil } && result == false, "fixed window accepted a resize")
            try check(initial == targets.map { AX.frame($0.element) }, "fixed window moved before rejection")
            try check(!actions.canRestore(targets[0]), "unexpected restore history")
            print("Fixed-size window rejected before moving OK")
            return
        }
        func perform(_ command: WindowCommand, _ target: TrackedWindow) throws {
            try check(target.pid == child.processIdentifier && child.isRunning, "foreign window")
            var result: Bool?
            actions.perform(command, on: target, app: app) { result = $0 }
            try check(until { result != nil } && result == true, "command failed: \(command)")
        }
        func focused(_ target: TrackedWindow) -> Bool {
            AX.child(owner, kAXFocusedWindowAttribute) == target.element &&
                AX.bool(target.element, kAXMinimizedAttribute) == false
        }
        print("Fixture ready. Two windows, one title. Active:", app.isActive)
        try perform(.show, targets[0])
        try check(until { focused(targets[0]) && app.isActive }, "first activation")
        var ms: [Double] = []
        for index in 1...20 {
            let target = targets[index % 2]
            let start = ProcessInfo.processInfo.systemUptime
            try perform(.toggle, target)
            if !until(1.6, { focused(target) }) {
                print("target failed", index, app.isActive, AX.child(owner, kAXFocusedWindowAttribute).flatMap { e in targets.firstIndex { $0.element == e } } as Any, targets.map { AX.bool($0.element, kAXMinimizedAttribute) as Any })
                throw Failed(message: "wrong target at step \(index)")
            }
            ms.append((ProcessInfo.processInfo.systemUptime - start) * 1000)
            try check(targets.map { AX.frame($0.element) } == initial, "unexpected change in window geometry")
            try check(AX.bool(targets[(index + 1) % 2].element, kAXMinimizedAttribute) == false, "sibling minimized")
        }
        try perform(.show, targets[1])
        try check(until { observed?.focused == targets[1].element }, "observer did not report second window")
        try perform(.show, targets[0])
        try check(until { observed?.focused == targets[0].element }, "observer did not report first window")
        print("Observer focus notifications OK")
        ms.sort()
        print(String(format: "20/20 focus changes, frames unchanged. median %.1f ms, p95 %.1f ms", ms[9], ms[18]))
        let target = targets[0]
        try perform(.toggle, target)
        try check(until { AX.bool(target.element, kAXMinimizedAttribute) == true }, "minimize active window")
        try perform(.toggle, target)
        try check(until { focused(target) }, "unminimize")
        try check(targets.map { AX.frame($0.element) } == initial, "minimize cycle changed geometry")
        print("Minimize and restore OK")
        let screen = NSScreen.screens[0]
        let display = Display(frame: screen.frame, visible: screen.visibleFrame, primaryTop: screen.frame.maxY)
        try perform(.arrange(.right, display), target)
        let expected = display.target(.right, current: initial[0]!)
        try check(until { AX.frame(target.element) == expected }, "right half layout")
        try perform(.arrange(.left, display), target)
        try check(until { AX.frame(target.element) == display.target(.left, current: expected) }, "left half layout")
        try perform(.restore, target)
        try check(until { targets.map { AX.frame($0.element) } == initial }, "original frame restore")
        if regular {
            let other = Process()
            other.executableURL = child.executableURL
            other.arguments = ["--fixture", "--regular"]
            try other.run()
            defer { if other.isRunning { other.terminate() } }
            let otherOwner = AX.app(other.processIdentifier)
            try check(until { AX.snapshot(otherOwner, pid: other.processIdentifier)?.windows.count == 2 }, "second fixture")
            let peer = NSRunningApplication(processIdentifier: other.processIdentifier)!
            let peerRows = AX.snapshot(otherOwner, pid: other.processIdentifier)!.windows
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.6))
            for n in 0..<8 {
                let pick = n.isMultiple(of: 2) ? app : peer
                let row = (pick == app ? targets : peerRows)[(n/2)%2]
                var ok: Bool?
                actions.perform(.show, on: row, app: pick) { ok = $0 }
                let correct = until {
                    ok == true && pick.isActive && AX.child(AX.app(row.pid), kAXFocusedWindowAttribute) == row.element
                }
                if !correct {
                    print("response", ok as Any, "active", pick.isActive, "frontmost", AX.bool(AX.app(row.pid), kAXFrontmostAttribute) as Any, "focused", AX.child(AX.app(row.pid), kAXFocusedWindowAttribute).flatMap { e in (pick == app ? targets : peerRows).firstIndex { $0.element == e } } as Any)
                }
                try check(correct, "cross-process focus round \(n)")
                try check(AX.frame(row.element) == row.frame, "cross-process moved a window")
            }
            try perform(.show, target)
            try check(until { app.isActive && focused(target) }, "focus back after other fixture")
            print("PASS eight cross-process same-title switches")
            try check(WindowServer.number(target.element) != nil && WindowServer.supportsFocus, "missing targeted focus support")
            let expanded = Display(frame: screen.frame,
                               visible: CGRect(x: target.frame!.minX, y: display.primaryTop - target.frame!.maxY,
                                               width: target.frame!.width, height: target.frame!.height),
                               primaryTop: display.primaryTop)
            // Treat the fixture's own rectangle as a small synthetic screen.
            actions.fitMaximized([(WindowTarget(window: target, app: app), expanded)])
            try check(until { AX.frame(target.element) == expanded.workArea }, "avoid maximized")
            actions.restoreAvoidance()
            try check(until { AX.frame(target.element) == initial[0] }, "restore avoided window")
            actions.fitMaximized([(WindowTarget(window: target, app: app), expanded)])
            try check(until { AX.frame(target.element) == expanded.workArea }, "avoid again")
            try perform(.arrange(.left, display), target)
            try check(until { AX.frame(target.element) == display.target(.left, current: expected) }, "manual resize")
            actions.restoreAvoidance()
            var drained = false
            actions.drain { drained = true }
            try check(until { drained }, "drain avoidance changes")
            try check(AX.frame(target.element) == display.target(.left, current: expected), "undid manual resize")
            print("PASS targeted focus, maximized avoidance, opt-out restore, manual override")
        }
        try perform(.close, target)
        try check(until { AX.snapshot(owner, pid: pid)?.windows.map(\.element) == [targets[1].element] }, "wrong window closed")
        try check(until { observed?.windows.map(\.element) == [targets[1].element] }, "missing close notification")
        print("Right / left / restore / close exactly one window OK")
    }
}
