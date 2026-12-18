import AppKit
import ApplicationServices

/// All split targets in this test are windows from a single disposable process.
/// No existing app is ever a candidate, a group member, or a write target.
@main
@MainActor
struct SplitSmoke {
    struct Failure: Error { let message: String }

    static func main() {
        do { try test() }
        catch { print("FAIL", error); exit(1) }
    }

    static func until(_ label: String, _ condition: () -> Bool) throws {
        let deadline = Date().addingTimeInterval(3)
        while !condition() {
            if Date() > deadline { throw Failure(message: label) }
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01))
        }
    }

    static func test() throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        guard AXIsProcessTrusted(), let screen = NSScreen.screens.first else { throw Failure(message: "no AX or screen") }
        let display = Display(frame: screen.frame, visible: screen.visibleFrame, primaryTop: screen.frame.maxY,
                              screenID: (screen.deviceDescription[.init("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0)
        let fixture = Process()
        fixture.executableURL = URL(fileURLWithPath: ".build/windowbar-smoke")
        fixture.arguments = ["--fixture", "--regular", "--split-fixture"]
        try fixture.run()
        defer { if fixture.isRunning { fixture.terminate() } }
        let pid = fixture.processIdentifier
        let index = WindowIndex()
        defer { index.stop() }
        index.reconcile(rescan: true)
        func windows() -> [TrackedWindow] { index.windows.filter { $0.pid == pid } }
        try until("fixture") {
            if !index.apps.contains(where: { $0.processIdentifier == pid }) { index.reconcile(rescan: true) }
            return windows().count == 2
        }
        let app = NSRunningApplication(processIdentifier: pid)!
        let keys = windows().map(\.id)
        let elements = windows().map(\.element)
        func frames() -> [CGRect] { elements.compactMap { AX.frame($0) } }
        let original = frames()
        guard original.count == 2 else { throw Failure(message: "initial frames") }
        let actions = WindowActions()
        let controller = SplitController(index: index, actions: actions, launcher: Launcher())
        let panel = TaskbarPanel.make(display: display)
        defer { controller.stop(); panel.close() }
        var order = WindowOrder<UUID>()
        order.reconcile(keys)
        controller.targets = { ids in
            ids.compactMap { key in
                guard let window = windows().first(where: { $0.id == key }) else { return nil }
                return WindowTarget(window: window, app: app)
            }
        }
        controller.group = { key in
            guard let slot = order.containing(key), slot.isGroup else { return nil }
            return slot.id
        }
        controller.join = { a,b in
            guard let first = order.containing(a), let second = order.containing(b) else { return }
            order.drop(second.id, on: first.id, action: .group)
        }
        controller.update(panels: [panel], enabled: true)
        func command(_ title: String, for members: [UUID]) throws {
            let menu = NSMenu()
            controller.addCommands(to: menu, for: members, on: display)
            let list = menu.item(withTitle: "分屏")?.submenu ?? menu
            guard let i = list.items.firstIndex(where: { $0.title == title }) else { throw Failure(message: title) }
            list.performActionForItem(at: i)
        }
        func find<T: NSView>(_ root: NSView?, where test: (T) -> Bool) -> T? {
            if let t = root as? T, test(t) { return t }
            for view in root?.subviews ?? [] {
                if let found = find(view, where: test) { return found }
            }
            return nil
        }
        func overlay<T: NSPanel>(_ type: T.Type) -> T? {
            NSApp.windows.compactMap { $0 as? T }.first(where: \.isVisible)
        }
        func pickerKey(_ code: UInt16, _ text: String) throws {
            guard let picker = overlay(SplitPicker.self), let key = NSEvent.keyEvent(with: .keyDown, location: .zero,
                  modifierFlags: [], timestamp: 0, windowNumber: picker.windowNumber, context: nil,
                  characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code) else {
                throw Failure(message: "picker unavailable")
            }
            picker.sendEvent(key)
        }
        // Feed pointer samples directly, without posting input into the user's
        // session. Use real cross-process window movement and WindowServer reads.
        func moveFixture(_ position: Int, to rect: CGRect) throws {
            guard let target = controller.targets([keys[position]]).first,
                  target.window.pid == pid, let from = AX.frame(target.window.element) else {
                throw Failure(message: "fixture identity")
            }
            var result: SplitResult?
            actions.placeSplit([SplitMove(target: target, from: from, to: rect)]) { result = $0 }
            try until("moving fixture") {
                result == .applied && WindowServer.surfaces()?.contains(where: {
                    $0.belongs(to: target.window) && $0.frame == rect
                }) == true
            }
        }
        func checkHit(_ button: NSButton) throws {
            let pt = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
            guard let content = button.window?.contentView, content.bounds.contains(pt),
                  let hit = content.hitTest(pt), hit == button || hit.isDescendant(of: button) else {
                throw Failure(message: "button not clickable")
            }
        }
        let half = SplitLayout(area: display.workArea)
        try command("靠左，选择搭档", for: [keys[0]])
        try until("picker visible") { overlay(SplitPicker.self) != nil }
        guard frames() == [half[.left], original[1]] else { throw Failure(message: "picker moved second window") }
        try pickerKey(53, "\u{1b}")
        guard frames() == [half[.left], original[1]], overlay(SplitPicker.self) == nil else { throw Failure(message: "cancel") }
        let anchor = controller.targets([keys[0]])[0]
        actions.perform(.restore, on: anchor.window, app: app) { _ in }
        try until("single restore") { frames() == original }
        try until("compositor settled") {
            WindowServer.surfaces()?.first(where: { $0.belongs(to: anchor.window) })?.frame == original[0]
        }
        let press = CGPoint(x: original[0].midX, y: original[0].minY + 16)
        let edge = CGPoint(x: screen.frame.minX + 2, y: display.workArea.midY)
        controller.beginDrag(at: press, native: false)
        controller.sample(at: edge, released: false)
        guard overlay(EdgePreview.self) == nil else { throw Failure(message: "stationary file drag") }
        try moveFixture(0, to: original[0].offsetBy(dx: edge.x - press.x, dy: edge.y - press.y))
        controller.sample(at: edge, released: false)
        guard overlay(EdgePreview.self) != nil else { throw Failure(message: "edge preview") }
        controller.sample(at: CGPoint(x: edge.x + 100, y: edge.y), released: false)
        guard overlay(EdgePreview.self) == nil else { throw Failure(message: "edge exit") }
        controller.sample(at: edge, released: false)
        guard overlay(EdgePreview.self) != nil else { throw Failure(message: "edge re-entry") }
        // A trackpad can move inwards between the last preview and mouse-up.
        let release = CGPoint(x: edge.x + 14, y: edge.y)
        try moveFixture(0, to: original[0].offsetBy(dx: release.x - press.x, dy: release.y - press.y))
        controller.sample(at: release, released: true)
        try until("second picker") { overlay(SplitPicker.self) != nil }
        guard let button: NSButton = find(overlay(SplitPicker.self)?.contentView, where: {
            $0.accessibilityIdentifier() == "split-choice-" + keys[1].uuidString
        }) else { throw Failure(message: "partner absent") }
        try checkHit(button)
        button.performClick(nil)
        try until("pair and divider") { frames() == [half[.left],half[.right]] && overlay(SplitDivider.self) != nil }
        guard order.slots.count == 2, let divider = overlay(SplitDivider.self) else { throw Failure(message: "unexpected group") }
        divider.handle.adjust?(display.workArea.minX + 120)
        try until("minimum width") { frames().first?.width == 280 && divider.frame.midX == display.workArea.minX + 280 }
        let changed = SplitLayout(area: display.workArea, boundary: display.workArea.midX + 118)
        for i in 1...118 { divider.handle.adjust?(display.workArea.midX + CGFloat(i)) }
        try until("resize to latest") { frames() == [changed[.left],changed[.right]] && divider.frame.midX == changed.boundary }
        guard let join: NSButton = find(overlay(SplitJoinButton.self)?.contentView, where: {
            $0.accessibilityLabel() == "与分屏搭档成组"
        }) else { throw Failure(message: "join button absent") }
        try checkHit(join)
        join.performClick(nil)
        guard order.slots.count == 1, order.slots[0].members == keys, frames() == [changed[.left],changed[.right]]
        else { throw Failure(message: "group moved windows") }
        controller.update(panels: [panel], enabled: true)
        order.dissolve(order.slots[0].id)
        controller.update(panels: [panel], enabled: true)
        divider.handle.adjust?(nil)
        try until("equalize after dissolve") { frames() == [half[.left],half[.right]] && divider.frame.midX == half.boundary }
        let other = controller.targets([keys[1]])[0]
        actions.perform(.minimize, on: other.window, app: app) { _ in }
        try until("suspend on minimize") { overlay(SplitDivider.self) == nil && AX.bool(elements[1], kAXMinimizedAttribute) == true }
        guard AX.frame(elements[0]) == half[.left] else { throw Failure(message: "peer changed on minimize") }
        actions.perform(.show, on: other.window, app: app) { _ in }
        try until("resume on show") { overlay(SplitDivider.self) != nil && frames() == [half[.left],half[.right]] }
        try command("还原分屏前布局", for: [keys[0]])
        try until("restore pair") {
            guard frames() == original, overlay(SplitDivider.self) == nil,
                  let surfaces = WindowServer.surfaces() else { return false }
            return zip(controller.targets(keys), original).allSatisfy { member, frame in
                !member.window.minimized && surfaces.first(where: { $0.belongs(to: member.window) })?.frame == frame
            }
        }
        controller.update(panels: [panel], enabled: true, edgeEnabled: false)
        controller.join(keys[0], keys[1])
        try command("靠右，选择搭档", for: [keys[0]])
        try until("grouped picker") { overlay(SplitPicker.self) != nil }
        try pickerKey(125, "\u{f701}")
        try pickerKey(36, "\r")
        try until("grouped pair") { frames() == [half[.right], half[.left]] && overlay(SplitDivider.self) != nil }
        guard overlay(SplitJoinButton.self) == nil else { throw Failure(message: "already grouped") }
        let left = half[.left]
        let grab = CGPoint(x: left.midX, y: left.minY + 16)
        let drop = CGPoint(x: grab.x + 110, y: grab.y + 80)
        controller.beginDrag(at: grab, native: false)
        try moveFixture(1, to: left.offsetBy(dx: 110, dy: 80))
        controller.sample(at: drop, released: false)
        guard overlay(SplitDivider.self) == nil else { throw Failure(message: "unlink on drag") }
        controller.sample(at: drop, released: true)
        let expected = SplitLayout.detached(original[1].size, at: drop, grab: CGPoint(x: 0.5, y: 16), in: display.workArea)
        try until("detach size") { frames() == [half[.right], expected] }
        guard order.slots.count == 1, order.slots[0].members == keys else { throw Failure(message: "group lost on drag") }
        try moveFixture(1, to: left)
        try until("left aligned after move") { frames() == [half[.right], left] && (WindowServer.surfaces() ?? []).contains {
            $0.belongs(to: controller.targets(keys)[1].window) && $0.frame == left
        } }
        let beforeHandoff = frames()
        guard !controller.resumePair(keys), controller.resumePair([keys[1],keys[0]]),
              !controller.resumePair([keys[1],keys[0]]), frames() == beforeHandoff else {
            throw Failure(message: "invalid live split handoff")
        }
        try until("live seam") { overlay(SplitDivider.self) != nil }
        let pairMenu = NSMenu()
        controller.addCommands(to: pairMenu, for: keys, on: display)
        guard pairMenu.item(withTitle: "还原分屏前布局") == nil, pairMenu.item(withTitle: "解除联动") != nil
        else { throw Failure(message: "unavailable previous layout") }
        print("PASS live split handoff without moving either window")
        print("PASS edge preview/exit, chooser, Esc, independent pair, minimum width, 118 resize requests, group, dissolve, equalize, minimize/resume, restore, menu with edges off, grouped split, drag away")
    }
}
