import AppKit
import ApplicationServices

/// Only the disposable child processes can receive window commands.
@main
struct GroupSmoke {
    struct Problem: Error { let message: String }

    static func until(_ message: String, _ ok: () -> Bool) throws {
        let start = ProcessInfo.processInfo.systemUptime
        while !ok() {
            if ProcessInfo.processInfo.systemUptime - start > 2.5 { throw Problem(message: message) }
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.005))
        }
    }

    static func main() {
        do { try test() }
        catch { print("FAIL", error); exit(1) }
    }

    static func test() throws {
        _ = NSApplication.shared
        guard AXIsProcessTrusted() else { throw Problem(message: "Terminal needs Accessibility") }
        let split = CommandLine.arguments.contains("--split")
        let regular = split || CommandLine.arguments.contains("--regular")
        var processes: [Process] = []
        defer { for process in processes where process.isRunning { process.terminate() } }
        var windows: [WindowTarget] = []
        for index in 0..<3 {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: ".build/windowbar-smoke")
            process.arguments = regular ? ["--fixture", "--regular"] : ["--fixture"]
            let extra = split && index == 0
            if extra { process.arguments?.append("--four") }
            try process.run()
            processes.append(process)
            let pid = process.processIdentifier
            let owner = AX.app(pid)
            try until("test windows") { AX.snapshot(owner, pid: pid)?.windows.count == (extra ? 4 : 2) }
            let app = NSRunningApplication(processIdentifier: pid)!
            windows += AX.snapshot(owner, pid: pid)!.windows.map { WindowTarget(window: $0, app: app) }
        }
        let actions = WindowActions()
        actions.setFastSwitching(!CommandLine.arguments.contains("--native"))
        let first = split ? [0, 1, 4] : [0, 2, 4]
        let second = split ? [3, 5] : [1, 3]
        let single = split ? 2 : 5
        let screen = NSScreen.screens[0]
        let display = Display(frame: screen.frame, visible: screen.visibleFrame, primaryTop: screen.frame.maxY)
        func settle(_ duration: Double = 0.12) { RunLoop.current.run(until: Date(timeIntervalSinceNow: duration)) }
        settle(0.4)
        func perform(_ command: WindowCommand, _ i: Int) throws {
            let target = windows[i]
            guard target.live else { throw Problem(message: "expired fixture") }
            var result: Bool?
            actions.perform(command, on: target.window, app: target.app) { result = $0 }
            try until("failed \(command) on \(i)") { result == true }
        }
        func group(_ command: GroupCommand, _ indices: [Int]) throws {
            var result: GroupResult?
            actions.group(command, members: indices.map { windows[$0] }) { result = $0 }
            try until("group timed out \(command)") { result != nil }
            if let result, result.cancelled || !result.failed.isEmpty {
                let failed = indices.filter { result.failed.contains(windows[$0].window.id) }
                throw Problem(message: "failed \(command) on \(failed)")
            }
        }
        func minimized(_ i: Int) -> Bool? { AX.bool(windows[i].window.element, kAXMinimizedAttribute) }
        func visible(_ indices: [Int], _ expected: Bool) -> Bool {
            guard let rows = WindowServer.surfaces() else { return false }
            return indices.allSatisfy { i in
                !windows[i].app.isHidden && minimized(i) == !expected &&
                rows.contains(where: { $0.belongs(to: windows[i].window) }) == expected
            }
        }
        func geometry() -> [CGRect?] { first.map { AX.frame(windows[$0].window.element) } }
        try perform(.arrange(.fill, display), first[0])
        settle()
        let original = geometry()
        try group(.show, first)
        try until("only group raised") { visible(Array(windows.indices), true) }
        try group(.minimize, second)
        try until("second group minimized independently") { visible(second, false) && visible(first, true) }
        try perform(.minimize, single)
        try until("single minimized") { visible([single], false) }
        try group(.show, first)
        try until("group front") {
            WindowServer.groupIsInFront(first.map { windows[$0].window }, surfaces: WindowServer.surfaces() ?? [])
        }
        try group(regular ? .toggle : .minimize, first)
        try until("manual group collapse") { visible(first, false) && visible(second, false) }
        try perform(.show, single)
        try until("independent shown") { visible([single], true) }
        try perform(.arrange(.fill, display), single)
        settle()
        guard visible(first + second, false) else { throw Problem(message: "group returned behind maximized single") }
        try perform(.minimize, single)
        try until("single gone") { visible([single], false) }
        settle(0.42)
        guard visible(first + second, false), geometry() == original else { throw Problem(message: "revival or resize") }
        try group(.show, first)
        try until("explicit restore") { visible(first, true) && visible(second, false) }
        try perform(.show, single)
        try until("covered but open") { visible(first + [single], true) }
        try perform(.minimize, single)
        try until("uncovered naturally") { visible(first, true) && visible(second + [single], false) }
        try perform(.minimize, first.last!)
        try until("one member minimized") { visible([first.last!], false) }
        try group(.toggle, first)
        try until("partial group restored") { visible(first, true) }
        try group(.minimize, first)
        try until("second collapse") { visible(first, false) }
        try perform(.show, first[0])
        try until("single member only") { visible([first[0]], true) && visible(Array(first.dropFirst()), false) }
        try group(.show, first)
        try group(.show, second)
        try until("two open groups") { visible(first + second, true) }
        try group(.minimize, second)
        try until("only second collapsed") { visible(first, true) && visible(second + [single], false) }
        var replies = 0
        for i in 0..<15 {
            actions.group(.show, members: (i.isMultiple(of: 2) ? first : second).map { windows[$0] }) { _ in replies += 1 }
        }
        try perform(.show, single)
        try until("no late focus changes") {
            replies == 15 && AX.child(AX.app(windows[single].window.pid), kAXFocusedWindowAttribute) == windows[single].window.element
        }
        guard geometry() == original else { throw Problem(message: "unexpected resize") }
        print("PASS groups, independent minimize and cover, member-only and partial restore, two groups, rapid requests, original frames", CommandLine.arguments.dropFirst())
    }
}
