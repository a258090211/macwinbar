import AppKit
import ApplicationServices

/// Test the packaged non-activating panel. Use a PID-qualified synthetic title so no
/// button for a preexisting document can ever be pressed by this probe.
@main
struct PanelSmoke {
    enum Failure: Error { case failed(String) }

    static func until(_ label: String, timeout: Double = 2, _ ready: () -> Bool) throws {
        let start = ProcessInfo.processInfo.systemUptime
        while !ready() {
            if ProcessInfo.processInfo.systemUptime - start > timeout { throw Failure.failed(label) }
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.015))
        }
    }

    static func launch(_ path: String, args: [String] = []) throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = args
        try process.run()
        return process
    }

    static func buttons(_ parent: AXUIElement, depth: Int = 0) -> [AXUIElement] {
        if depth > 5 { return [] }
        if AX.get(parent, kAXRoleAttribute) as? String == kAXButtonRole { return [parent] }
        let children = AX.get(parent, kAXChildrenAttribute) as? [AXUIElement] ?? []
        return children.flatMap { buttons($0, depth: depth + 1) }
    }

    static func main() {
        do { try test() } catch { print("FAIL", error); exit(1) }
    }

    static func test() throws {
        _ = NSApplication.shared
        let live = CommandLine.arguments.contains("--live")
        let installed = NSRunningApplication.runningApplications(withBundleIdentifier: "local.fengmiao.WindowBar")
        guard AXIsProcessTrusted(), live ? installed.count == 1 : installed.isEmpty else {
            throw Failure.failed("Check Accessibility and use --live only for an already running copy")
        }
        let child = try launch(".build/windowbar-smoke", args: ["--fixture", "--regular"])
        defer { if child.isRunning { child.terminate() } }
        let pid = child.processIdentifier
        let target = AX.app(pid)
        try until("two test windows") { AX.snapshot(target, pid: pid)?.windows.count == 2 }
        let app = NSRunningApplication(processIdentifier: pid)!
        _ = AXUIElementSetAttributeValue(target, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        try until("test app active") { app.isActive }
        let started = live ? nil : try launch("build/WindowBar.app/Contents/MacOS/WindowBar")
        defer {
            if let started, started.isRunning {
                if let running = NSRunningApplication(processIdentifier: started.processIdentifier) { running.terminate() }
                else { started.terminate() }
            }
        }
        let panel = AX.app(started?.processIdentifier ?? installed[0].processIdentifier)
        AXUIElementSetMessagingTimeout(panel, 0.25)
        var matches: [Int: AXUIElement] = [:]
        try until("two distinct taskbar buttons", timeout: 4) {
            let surfaces = AX.get(panel, kAXWindowsAttribute) as? [AXUIElement] ?? []
            for button in surfaces.flatMap({ buttons($0) }) {
                let label = AX.get(button, kAXDescriptionAttribute) as? String ?? ""
                for index in 1...2 where label.hasSuffix("\(index) · WindowBar 测试 \(pid)") {
                    matches[index] = button
                }
            }
            return matches.count == 2
        }
        let initial = AX.snapshot(target, pid: pid)!.windows
        let expected = matches.mapValues { button in AX.get(button, kAXIdentifierAttribute) as? String ?? "" }
        func selected(_ index: Int) -> AXUIElement? {
            initial.first { "\(pid)-\(CFHash($0.element))" == expected[index] }?.element
        }
        let frames = initial.map { AX.frame($0.element) }
        func press(_ index: Int) throws {
            guard child.isRunning, (started?.isRunning ?? !installed[0].isTerminated), let button = matches[index],
                  let title = AX.get(button, kAXDescriptionAttribute) as? String,
                  title.hasSuffix("\(index) · WindowBar 测试 \(pid)"),
                  AXUIElementPerformAction(button, kAXPressAction as CFString) == .success else {
                throw Failure.failed("test button unavailable")
            }
        }
        guard let second = selected(2), let first = selected(1), second != first else { throw Failure.failed("button identifiers") }
        let pair = AX.child(target, kAXFocusedWindowAttribute) == second ? [1, 2] : [2, 1]
        for idx in pair + pair {
            try press(idx)
            try until("switch to window \(idx)") {
                app.isActive && AX.child(target, kAXFocusedWindowAttribute) == selected(idx)
            }
        }
        let other = try launch(".build/windowbar-smoke", args: ["--fixture"])
        defer { if other.isRunning { other.terminate() } }
        let otherTarget = AX.app(other.processIdentifier)
        try until("other windows") { AX.snapshot(otherTarget, pid: other.processIdentifier)?.windows.count == 2 }
        _ = AXUIElementSetAttributeValue(otherTarget, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        try until("second process activated") {
            NSRunningApplication(processIdentifier: other.processIdentifier)?.isActive == true
        }
        try press(2)
        try until("cross-app focus") {
            app.isActive && AX.child(target, kAXFocusedWindowAttribute) == second
        }
        try press(2)
        try until("minimize") { AX.bool(second, kAXMinimizedAttribute) == true }
        try press(2)
        try until("restore") {
            AX.bool(second, kAXMinimizedAttribute) == false &&
                AX.child(target, kAXFocusedWindowAttribute) == second
        }
        guard frames == initial.map({ AX.frame($0.element) }) else { throw Failure.failed("geometry changed") }
        print("PASS packaged bar: two same-title buttons, four switches, cross-app focus, minimize/restore, unchanged frames")
    }
}
