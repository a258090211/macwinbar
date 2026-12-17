import AppKit

/// Deliver AppKit events directly to an isolated taskbar with sample items.
@main
struct InteractionSmoke {
    static func ensure(_ ok: Bool, _ message: String) {
        if !ok { print("FAIL", message); exit(1) }
    }
    static func settle(_ duration: Double = 0.06) {
        RunLoop.current.run(until: Date(timeIntervalSinceNow: duration))
    }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let display = NSScreen.screens[0]
        let panel = TaskbarPanel.make(display: Display(frame: display.frame,
            visible: display.visibleFrame.insetBy(dx: 30, dy: 115), primaryTop: display.frame.maxY))
        let view = panel.strip
        let launcher = Launcher()
        let pad = Launchpad(launcher: launcher)
        var model = WindowOrder<Int>()
        model.reconcile([1,2,3])
        let image = NSImage(systemSymbolName: "app.fill", accessibilityDescription: nil)!
        var compact = false
        var clicks = 0
        func render() {
            let items = model.slots.map {
                BarItem(id: .task($0.id), title: String($0.members[0]), icon: image,
                        members: $0.isGroup ? Array(repeating: image, count: $0.members.count) : [])
            }
            panel.render(pins: [], tasks: items, needsPermission: false,
                         clock: BarItem(id: .clock, title: "11:53"), compact: compact)
        }
        view.dropped = { from, to, action in
            if case let .task(a) = from, case let .task(b) = to { model.drop(a, on: b, action: action) }
        }
        view.dragEnded = { render() }
        view.dissolve = { id in model.dissolve(id); render() }
        view.invoke = { _,_,_ in clicks += 1 }
        render()
        panel.orderFrontRegardless()
        settle()
        let width = panel.frame.width
        func button(_ index: Int) -> BarButton {
            view.subviews.compactMap { $0 as? BarButton }.first { $0.item.id == .task(model.slots[index].id) }!
        }
        func center(_ index: Int) -> CGPoint {
            let b = button(index)
            return b.convert(CGPoint(x:b.bounds.midX,y:b.bounds.midY),to:nil)
        }
        func send(_ event: NSEvent.EventType, _ point: CGPoint) {
            let mouse = NSEvent.mouseEvent(with: event, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            panel.sendEvent(mouse)
        }
        func drag(_ from: Int, _ to: Int, _ wait: Double) {
            let start = center(from), dest = center(to)
            send(.leftMouseDown, start)
            send(.leftMouseDragged, dest)
            settle(wait)
            ensure(view.isDragging, "mouse drag not captured")
            if wait > 0.5 { ensure(button(to).preview.count > 1, "missing hover preview") }
            send(.leftMouseUp, dest)
            settle()
        }
        send(.leftMouseDown, center(0))
        send(.leftMouseUp, center(0))
        ensure(clicks == 1, "window click")
        drag(0, 2, 0.08)
        ensure(model.slots.map(\.members) == [[2],[3],[1]], "reorder")
        drag(0, 1, 0.56)
        ensure(model.slots.map(\.members) == [[3,2],[1]], "first merge")
        ensure(button(0).bounds.width == 48 && button(1).bounds.width == button(1).item.preferredWidth, "mixed widths")
        compact = true
        render()
        settle()
        ensure(panel.frame.width < width * 0.7, "small taskbar")
        drag(1, 0, 0.56)
        ensure(model.slots.map(\.members) == [[3,2,1]], "adding to existing group")
        send(.leftMouseDown, center(0))
        send(.leftMouseUp, center(0))
        ensure(clicks == 2 && model.slots.count == 1, "compact group center must not dissolve")
        let group = button(0)
        group.hovering = true
        let close = group.convert(CGPoint(x: group.bounds.maxX - 8, y: group.isFlipped ? 8 : group.bounds.maxY - 8), to: nil)
        send(.leftMouseDown, close)
        send(.leftMouseUp, close)
        settle()
        ensure(model.slots.map(\.members) == [[3],[2],[1]] && clicks == 2, "dissolve only")
        print("PASS clicks, reorder, hover, release, compact mode, add to group, dissolve")
        let entries = launcher.applications(running: []).filter { $0.url.path.hasPrefix("/System/Applications/") }
        pad.toggle(from: panel, button: view, entries: entries)
        settle(0.15)
        ensure(pad.isVisible && pad.isKeyWindow, "launcher should have key focus")
        func descendants(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap(descendants) }
        let fields = descendants(pad.contentView!)
        let search = fields.compactMap { $0 as? NSSearchField }.first!
        let next = fields.compactMap { $0 as? NSButton }.first { $0.accessibilityLabel() == "下一页" }!
        let names = Set(entries.map(\.name))
        let tiles = fields.compactMap { $0 as? NSButton }.filter { names.contains($0.title) }
        let first = tiles.first!.title
        next.performClick(nil)
        settle()
        ensure(tiles.first!.title != first, "paging")
        search.stringValue = "calculator"
        pad.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: search))
        ensure(tiles.filter { !$0.isHidden }.count == 1, "launcher search")
        let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                      windowNumber: pad.windowNumber, context:nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                      isARepeat:false, keyCode:53)!
        pad.sendEvent(key)
        settle()
        ensure(!pad.isVisible, "escape")
        ensure(!panel.canBecomeKey && !panel.canBecomeMain, "bar stole focus")
        if Glass.useDock { ensure(view.nativeGlass && !panel.hasShadow, "Dock glass or shadow") }
        let tray = view.subviews.compactMap { $0 as? BarButton }.first { $0.item.id == .drawer }!
        var stored = false
        view.dropped = { _, destination, _ in stored = destination == .drawer }
        let dest = tray.convert(CGPoint(x:tray.bounds.midX,y:tray.bounds.midY),to:nil)
        send(.leftMouseDown, center(1))
        send(.leftMouseDragged, dest)
        send(.leftMouseUp, dest)
        ensure(stored, "did not drop on drawer")
        let drawer = Drawer()
        let entry = DrawerEntry(url: entries[0].url, task: button(0).item.id, title: "任务", detail: "示例",
                                image: image, badge: "12")
        drawer.toggle(from: panel, at: tray, entries: [entry])
        settle(0.1)
        ensure(drawer.isVisible && drawer.isKeyWindow, "drawer focus")
        var didReturn = false
        drawer.putBack = { row, point in didReturn = row.task == entry.task && point == nil }
        let back = descendants(drawer.contentView!).compactMap { $0 as? NSButton }
            .first(where: { $0.accessibilityLabel()?.contains("移出抽屉") == true })
        back?.performClick(nil)
        settle()
        ensure(didReturn && !drawer.isVisible, "remove from drawer")
        drawer.toggle(from: panel, at: tray, entries: [])
        settle()
        drawer.cancelOperation(nil)
        ensure(!drawer.isVisible && !panel.showingLauncher, "empty drawer dismissal")
        var row = BarItem(id: .task(UUID()), title: "单窗口", icon: image, caption: .icon, badge: "12")
        let second = BarItem(id: .task(UUID()), title: "多窗口", icon: image)
        panel.render(pins: [], tasks: [row, second], needsPermission: false, clock: BarItem(id: .clock), compact: false)
        let single = view.subviews.compactMap { $0 as? BarButton }.first { $0.item.id == row.id }!
        ensure(single.bounds.width == 40 && single.accessibilityLabel()?.contains("12") == true, "smart icon count")
        row.caption = .label("单窗口", fixed: false)
        row.badge = nil
        panel.render(pins: [], tasks: [row, second], needsPermission: false, clock: BarItem(id: .clock), compact: false)
        ensure(single.bounds.width == row.preferredWidth && single.bounds.width > 40 && single.accessibilityLabel() == "单窗口", "title update")
        panel.appearance = NSAppearance(named: .darkAqua)
        settle()
        if Glass.useDock { ensure(single.hasGlassTitle, "dark title material") }
        let point = single.convert(NSPoint(x: single.bounds.midX, y: single.bounds.midY), to: nil)
        send(.leftMouseDown, point)
        send(.leftMouseUp, point)
        ensure(clicks == 3, "title glass must not take clicks")
        row.caption = .initial("单")
        panel.render(pins: [], tasks: [row], needsPermission: false, clock: BarItem(id: .clock), compact: false)
        ensure(single.bounds.width == 40 && !single.hasGlassTitle, "icon transition")
        if #available(macOS 26, *) {
            ensure(!view.subviews.contains { $0 is NSGlassEffectView }, "orphaned title glass")
        }
        panel.appearance = NSAppearance(named: .aqua)
        panel.render(pins: [], tasks: [second], needsPermission: false, clock: BarItem(id: .clock), compact: false)
        settle()
        ensure(!view.subviews.compactMap { $0 as? BarButton }.contains { $0.hasGlassTitle }, "light title material")
        print("PASS native material, light/dark titles, click-through, badge updates, tray drop, return, dismiss")
        panel.orderOut(nil)
        print("PASS launchpad focus, next page, filtering, escape")
    }
}
