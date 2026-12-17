import AppKit
import ApplicationServices

/// Every target comes from one of our three disposable child processes. No live desktop
/// windows are passed as peers to selectGroup, including when an assertion fails.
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
        let scope = UUID()
        func frames() -> [CGRect?] { windows.map { AX.frame($0.window.element) } }
        let original = frames()
        func minimized() -> [Int] {
            windows.indices.filter { AX.bool(windows[$0].window.element,kAXMinimizedAttribute) == true }
        }
        func expect(_ closed: [Int]) throws {
            do { try until("minimized set \(closed)") { minimized() == closed } }
            catch { print("Actual", minimized()); throw error }
            guard frames() == original else { throw Problem(message: "window moved") }
        }
        func switchTo(_ indices: [Int], sample: () -> Void = {}) throws {
            guard processes.allSatisfy({ $0.isRunning }) else { throw Problem(message: "expired fixture") }
            var result: Bool?
            actions.selectGroup(indices.map { windows[$0] }, others: windows, scope: scope) { result = $0 }
            try until("group switch did not complete") { sample(); return result != nil }
            if result != true { throw Problem(message: "cannot show members \(indices)") }
        }
        if split {
            let a = UUID(), b = UUID()
            let first = [0, 2, 4, 6, 7], second = [1, 3, 5]
            for i in windows.indices { windows[i].groupID = first.contains(i) ? a : b }
            let pids = Set(windows.map { $0.window.pid })
            func onScreen() -> [pid_t: [CGRect]] {
                let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], 0)
                    as? [[String: Any]] ?? []
                var result: [pid_t: [CGRect]] = [:]
                for row in rows {
                    guard let pid = row[kCGWindowOwnerPID as String] as? pid_t, pids.contains(pid),
                          row[kCGWindowLayer as String] as? Int == 0,
                          let bounds = row[kCGWindowBounds as String] as? [String: Any],
                          let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary)
                    else { continue }
                    result[pid, default: []].append(frame)
                }
                return result
            }
            func visible(_ indices: [Int]) -> Bool {
                let actual = onScreen()
                return actual.values.flatMap { $0 }.count == indices.count && indices.allSatisfy { index in
                    let window = windows[index].window
                    return actual[window.pid]?.contains(original[index]!) == true
                }
            }
            try until("all initial frames") { visible(Array(windows.indices)) }
            for turn in 0..<7 {
                let selected = turn.isMultiple(of: 2) ? first : second
                let start = ProcessInfo.processInfo.systemUptime
                var smallestScale: CGFloat = 1
                var emptyAt: TimeInterval?, blank: TimeInterval = 0
                func sample() {
                    let scene = onScreen()
                    let now = ProcessInfo.processInfo.systemUptime
                    if scene.isEmpty { emptyAt = emptyAt ?? now }
                    else if let from = emptyAt { blank += now - from; emptyAt = nil }
                    for (pid, rects) in scene {
                        guard let source = windows.first(where: { $0.window.pid == pid })?.window.frame else { continue }
                        for rect in rects { smallestScale = min(smallestScale, rect.width / source.width) }
                    }
                }
                try switchTo(selected, sample: sample)
                try until("visible subset \(selected)") { sample(); return visible(selected) }
                guard smallestScale > 0.85 else { throw Problem(message: "sampled Dock animation during split switch") }
                try expect(selected == first ? second : [0, 2, 4])
                guard windows[6].app.isHidden == (selected == second) else {
                    throw Problem(message: "wrong companion state")
                }
                let lead = windows[selected[0]]
                do { try until("frontmost and focused group member") {
                    lead.app.isActive && AX.child(AX.app(lead.window.pid), kAXFocusedWindowAttribute) == lead.window.element
                }
                } catch {
                    print("active", lead.app.isActive, "focused", windows.firstIndex(where: { $0.window.element == AX.child(AX.app(lead.window.pid), kAXFocusedWindowAttribute) }) as Any, "wanted", selected[0])
                    throw error
                }
                print("split", turn, Int((ProcessInfo.processInfo.systemUptime-start)*1000),
                      "ms, empty", Int(blank * 1000), "ms, minimum width", Int(smallestScale*100), "%")
            }
            // Rapid repeated clicks must not leave an earlier retry in charge of the desktop.
            var replies = [Bool]()
            for chosen in [second, first, second, first] {
                actions.selectGroup(chosen.map { windows[$0] }, others: windows, scope: scope) { replies.append($0) }
            }
            try until("rapid requests") { replies.count == 4 }
            guard replies.allSatisfy({ $0 }) else { throw Problem(message: "rapid request rejected") }
            try until("last selection wins") { visible(first) }
            try expect(second)
            var hidden: Bool?
            actions.minimizeGroup(first.map { windows[$0] }, scope: scope) { hidden = $0 }
            try until("active group should disappear") { hidden == true && onScreen().isEmpty }
            try switchTo(second)
            try until("only second after whole app hide") { visible(second) }
            try switchTo(first)
            try until("only first after whole app hide") { visible(first) }
            var done = false
            actions.restoreGroupWindows(scope: scope) { done = true }
            try until("restore every automatically tucked member") { done && visible(Array(windows.indices)) }
            try expect([])
            print("PASS split applications, synchronized group toggle, original geometry, restore")
            return
        }
        if regular {
            let a = UUID(), b = UUID()
            for i in windows.indices { windows[i].groupID = i < 4 ? a : b }
            let first = [0, 1, 2, 3]
            let second = [4, 5]
            func visibility(_ hidden: [Int]) throws {
                try until("hidden group \(hidden)") {
                    windows.indices.filter { windows[$0].app.isHidden } == hidden
                }
                try expect([])
            }
            try switchTo(first)
            try visibility(second)
            try switchTo(second)
            try visibility(first)
            try switchTo(first)
            try visibility(second)
            var done: Bool?
            actions.minimizeGroup(first.map { windows[$0] }, scope: scope) { done = $0 }
            try until("manual group collapse") { done == true }
            try visibility(first + second)
            var restored = false
            actions.restoreGroupWindows(scope: scope) { restored = true }
            try until("restore only automatically hidden windows") { restored }
            try visibility(first)
            try switchTo(first + second)
            try visibility([])
            // With one window of each app still needed, the others must minimize independently.
            try switchTo([0, 2, 4])
            try expect([1, 3, 5])
            guard windows.allSatisfy({ !$0.app.isHidden }) else { throw Problem(message: "hid a sibling") }
            try switchTo(first + second)
            try expect([])
            // A previously minimized document must stay minimized across an app hide/unhide.
            let separate = windows[5]
            var manual: Bool?
            actions.perform(.minimize, on: separate.window, app: separate.app) { manual = $0 }
            try until("manual sibling minimize") { manual == true }
            try expect([5])
            try switchTo(first)
            try until("app with minimized sibling should hide") { separate.app.isHidden }
            try expect([5])
            try switchTo(first + [4])
            try until("app with minimized sibling should return") { !separate.app.isHidden }
            try expect([5])
            try switchTo(first + second)
            try expect([])
            actions.setFastSwitching(false)
            done = nil
            actions.minimizeGroup(second.map { windows[$0] }, scope: scope) { done = $0 }
            try until("native minimize") { done == true }
            try expect(second)
            guard !windows[4].app.isHidden else { throw Problem(message: "fast mode still active") }
            print("PASS fast A/B/A, six windows, manual vs. automatic hide, split app isolation, native opt-out")
            return
        }
        _ = AXUIElementSetAttributeValue(windows[5].window.element, kAXMinimizedAttribute as CFString,kCFBooleanTrue)
        try expect([5])
        try switchTo([0,2])
        try expect([1,3,4,5])
        try switchTo([1,3])
        try expect([0,2,4,5])
        try switchTo([0,2])
        try expect([1,3,4,5])
        try switchTo([0,1,2])
        try expect([3,4,5])
        var restored = false
        actions.restoreGroupWindows(scope: scope) { restored = true }
        try until("restore callback") { restored }
        try expect([5])
        print("PASS six test windows, cross-app A/B/A, three members, frames unchanged, manual minimize preserved")
    }
}
