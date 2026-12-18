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

    static func main() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let display = NSScreen.screens[0]
        let panel = TaskbarPanel.make(display: Display(frame: display.frame,
            visible: display.visibleFrame.insetBy(dx: 30, dy: 115), primaryTop: display.frame.maxY))
        let view = panel.strip
        let suite = "local.windowbar.interaction." + UUID().uuidString
        let store = UserDefaults(suiteName: suite)!
        defer { store.removePersistentDomain(forName: suite) }
        let launcher = Launcher(defaults: store)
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
        var ungrouped = 0
        view.ungroup = { button in
            guard case let .task(id) = button.item.id else { return }
            model.dissolve(id)
            ungrouped += 1
        }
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
        let grouped = model
        for small in [true, false] {
            compact = small
            render()
            settle()
            let group = button(0)
            group.hovering = true
            let corner = group.convert(CGPoint(x: group.bounds.maxX - 8, y: group.isFlipped ? 8 : group.bounds.maxY - 8), to: nil)
            send(.leftMouseDown, corner)
            send(.leftMouseUp, center(0))
            ensure(model == grouped && clicks == 2, "corner release outside should cancel")
            send(.leftMouseDown, corner)
            send(.leftMouseUp, corner)
            ensure(model.slots.map(\.members) == [[3],[2],[1]] && clicks == 2, "corner must only ungroup")
            model.undo(grouped)
        }
        ensure(ungrouped == 2 && model == grouped, "undo split group")
        compact = true
        render()
        do {
            let popover = GroupPanel()
            let first = model.slots[0].id
            model.reconcile([1,2,3,4,5])
            model.form([4,5])
            let second = model.slots[1].id
            render()
            settle()
            let sample = [UUID(), UUID(), UUID()]
            let entries = sample.enumerated().map { i, id in
                GroupEntry(id: id, title: "同名文档 \(i+1)", detail: "测试", image: image, focused: i == 0, minimized: i == 2)
            }
            func present(hover: Bool = false) {
                popover.present(on: panel, id: first, entries: entries, hover: hover)
                settle()
            }
            var command: GroupPanel.Command?
            popover.handler = { command = $0 }
            present(hover: true)
            ensure(popover.isVisible && !popover.isKeyWindow && panel.showingMembers, "hover must not take focus")
            ensure(popover.frame.minY > panel.frame.maxY, "popover covers bar")
            present()
            try capturePanel(popover, named: "group-surface", radius: 19)
            let controls = descendants(popover.contentView!).compactMap { $0 as? NSButton }
            let cards = controls.compactMap { $0 as? GroupCard }
            ensure(cards.count == 3, "missing group cards")
            ensure(controls.allSatisfy { $0 is GroupCard || $0.isHidden || $0.title == "启用缩略图" },
                   "unexpected management actions")
            ensure(cards.allSatisfy { $0.subviews.isEmpty && $0.frame.width > 125 && $0.frame.height > 90 },
                   "preview space or nested controls")
            let card = cards[0]
            let centerRow = card.convert(CGPoint(x: card.bounds.midX, y: card.bounds.midY), to: nil)
            func event(_ type: NSEvent.EventType, _ location: CGPoint) {
                let evt = NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: popover.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
                popover.sendEvent(evt)
            }
            func ghost() -> GroupDragPreview? {
                NSApp.windows.compactMap { $0 as? GroupDragPreview }.first(where: \.isVisible)
            }
            event(.leftMouseDown, centerRow)
            event(.leftMouseDragged, CGPoint(x: centerRow.x + 2, y: centerRow.y))
            ensure(ghost() == nil, "preview before drag threshold")
            event(.leftMouseUp, centerRow)
            if case .show(let key) = command { ensure(key == sample[0], "wrong row") }
            else { ensure(false, "member select") }
            command = nil
            event(.leftMouseDown, centerRow)
            let target = popover.convertPoint(fromScreen: panel.convertPoint(toScreen: center(1)))
            event(.leftMouseDragged, target)
            settle(0.55)
            ensure(button(1).preview.count == 3 && popover.isDragging, "missing row merge preview")
            event(.leftMouseUp, target)
            if case let .drop(key, dest, action) = command {
                ensure(key == sample[0] && dest == second && action == .group, "move across groups")
            } else { ensure(false, "missing member move") }
            ensure(!view.isDragging && button(1).preview.isEmpty, "stale member preview")
            command = nil
            event(.leftMouseDown, centerRow)
            let outside = CGPoint(x: 90, y: popover.frame.height + 32)
            let beforeOutside = CGPoint(x: outside.x, y: outside.y - 26)
            event(.leftMouseDragged, beforeOutside)
            guard let shadow = ghost() else { ensure(false, "no member drag preview"); return }
            let firstOrigin = shadow.frame.origin
            ensure(shadow.card.entry == card.entry && shadow.card.preview == nil &&
                   shadow.level > popover.level && shadow.ignoresMouseEvents && !shadow.canBecomeKey &&
                   shadow.alphaValue > 0.4 && shadow.alphaValue < 1, "non-interactive icon fallback")
            event(.leftMouseDragged, outside)
            ensure(ghost() === shadow && shadow.frame.minY == firstOrigin.y + 26, "preview did not follow pointer")
            let screenFrame = panel.display.frame
            for point in [popover.convertPoint(toScreen: outside), popover.convertPoint(toScreen: target),
                          CGPoint(x: screenFrame.minX + 2, y: screenFrame.minY + 2),
                          CGPoint(x: screenFrame.maxX - 2, y: screenFrame.maxY - 2)] {
                event(.leftMouseDragged, popover.convertPoint(fromScreen: point))
                ensure(abs(shadow.frame.midX - point.x) <= 0.5 && abs(shadow.frame.midY - point.y) <= 0.5,
                       "preview should stay centered at the pointer, including at screen edges")
            }
            event(.leftMouseUp, outside)
            ensure(ghost() == nil && card.alphaValue == 1, "release left ghost behind")
            if case .extract(let key) = command { ensure(key == sample[0], "wrong extraction") }
            else { ensure(false, "drop out of panel") }
            command = nil
            event(.leftMouseDown, centerRow)
            event(.leftMouseDragged, outside)
            event(.leftMouseDragged, centerRow)
            event(.leftMouseUp, centerRow)
            ensure(command == nil && !popover.isDragging, "return to source cancels extraction")
            event(.leftMouseDown, centerRow)
            let nearEdge = CGPoint(x: 90, y: popover.frame.height + 5)
            event(.leftMouseDragged, nearEdge)
            event(.leftMouseUp, nearEdge)
            ensure(command == nil, "tiny overshoot must cancel")
            let after = cards[2].convert(CGPoint(x: cards[2].bounds.maxX - 14, y: 36), to: nil)
            event(.leftMouseDown, centerRow)
            event(.leftMouseDragged, after)
            event(.leftMouseUp, after)
            if case let .reorder(a, b, bottom) = command {
                ensure(a == sample[0] && b == sample[2] && bottom, "wrong reorder")
            } else { ensure(false, "reorder within list") }
            command = nil
            event(.leftMouseDown, centerRow)
            event(.leftMouseDragged, target)
            popover.cancelOperation(nil)
            event(.leftMouseUp, target)
            ensure(command == nil && !view.isDragging && button(1).preview.isEmpty && ghost() == nil, "drag cancelled")
            let originalNumber = popover.windowNumber
            var undone = 0
            popover.edited("已移出窗口组") { undone += 1 }
            popover.refresh(Array(entries.suffix(2)))
            popover.leave()
            settle(0.42)
            ensure(popover.isVisible && popover.windowNumber == originalNumber, "panel closed during edit")
            try capturePanel(popover, named: "group-resized", radius: 19)
            let buttons = descendants(popover.contentView!).compactMap { $0 as? NSButton }
            ensure(buttons.compactMap { $0 as? GroupCard }.map(\.entry.id) == Array(sample.suffix(2)), "stale cards")
            let undo = buttons.first { $0.title == "撤销" && !$0.isHidden }
            undo?.performClick(nil)
            ensure(undone == 1 && undo?.isHidden == true, "in-place undo")
            popover.refresh(entries)
            func key(_ code: UInt16) {
                let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: popover.windowNumber,
                    context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)!
                popover.sendEvent(event)
            }
            for code: UInt16 in [36, 76, 49] {
                key(code)
                if case .show(let id) = command { ensure(id == sample[0], "default member") }
                else { ensure(false, "first key must activate the default member") }
                command = nil
            }
            key(124); key(36)
            if case .show(let key) = command { ensure(key == sample[1], "keyboard selection") }
            else { ensure(false, "no keyboard selection") }
            command = nil
            view.groupDrop = { source, point, _ in
                guard source.item.id == .task(second), popover.incomingDrag(at: point, overButton: false) else { return nil }
                return first
            }
            var received = 0
            view.dropped = { from, to, action in
                if from == .task(second), to == .task(first), action == .group { received += 1 }
            }
            let into = panel.convertPoint(fromScreen: popover.convertPoint(toScreen: centerRow))
            send(.leftMouseDown, center(1))
            send(.leftMouseDragged, into)
            ensure(popover.incoming, "drag from taskbar into preview")
            send(.leftMouseUp, into)
            popover.endIncomingDrag()
            ensure(received == 1 && !view.isDragging, "incoming drop not committed exactly once")
            send(.leftMouseDown, center(1))
            send(.leftMouseDragged, into)
            view.cancelDrag()
            send(.leftMouseUp, into)
            popover.endIncomingDrag()
            ensure(received == 1 && !view.isDragging, "cancelled incoming drop")
            view.groupDrop = nil
            let many = (0..<19).map { GroupEntry(id: UUID(), title: "文稿 \($0)", detail: "测试", image: image) }
            popover.refresh(many)
            settle()
            let grid = descendants(popover.contentView!).compactMap { $0 as? GroupCard }
            ensure(grid.count == many.count && popover.frame.maxY <= panel.display.visible.maxY, "large grid sizing")
            for _ in 0..<9 { key(125) }
            key(36)
            if case .show(let key) = command { ensure(key == many.last!.id, "scrollable grid navigation") }
            else { ensure(false, "large grid keyboard") }
            key(53)
            ensure(!popover.isVisible, "Escape closes preview")
            if CGPreflightScreenCaptureAccess() {
                // Only ask for our own disposable windows. Use distinct aspect
                // ratios so a preview matched by title instead of ID would fail.
                let targets = [CGSize(width: 400, height: 180), CGSize(width: 180, height: 320)].map { size in
                    let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: 90, y: 150), size: size),
                                          styleMask: [.titled], backing: .buffered, defer: false)
                    window.title = "同名文稿"
                    window.orderFrontRegardless()
                    return window
                }
                defer { targets.forEach { $0.orderOut(nil) } }
                settle()
                let samples = targets.enumerated().map { i, target in
                    GroupEntry(id: sample[i], title: target.title, detail: "预览测试", image: image,
                        thumbnail: ThumbnailSource(id: sample[i], pid: getpid(), number: CGWindowID(target.windowNumber)))
                }
                popover.present(on: panel, id: first, entries: samples, hover: true)
                func previews() -> [GroupCard] {
                    descendants(popover.contentView!).compactMap { $0 as? GroupCard }
                }
                let deadline = Date().addingTimeInterval(3)
                while Date() < deadline && previews().filter({ $0.preview != nil }).count < 2 { settle() }
                let frames = previews().compactMap { $0.preview?.size }
                ensure(frames.count == 2 && frames[0].width > frames[0].height && frames[1].width < frames[1].height,
                       "same-title previews mismatched")
                let source = previews()[0]
                let grip = source.convert(CGPoint(x: 32, y: 32), to: nil)
                event(.leftMouseDown, grip)
                event(.leftMouseDragged, outside)
                ensure(ghost()?.card.preview === source.preview && ghost()?.card.entry.id == sample[0], "wrong drag image")
                popover.cancelOperation(nil)
                event(.leftMouseUp, outside)
                ensure(ghost() == nil, "escape left preview open")
                popover.refresh(Array(samples.reversed()))
                ensure(previews().compactMap { $0.preview?.size } == Array(frames.reversed()), "stale preview after reorder")
                var mismatch = samples[0]
                mismatch.thumbnail = ThumbnailSource(id: mismatch.id, pid: 0, number: CGWindowID(targets[0].windowNumber))
                popover.refresh([mismatch, samples[1]])
                settle(0.18)
                ensure(previews().first?.preview == nil, "wrong-process thumbnail")
                popover.dismiss()
                ensure(previews().isEmpty, "previews retained after dismissal")
                print("PASS isolated same-title snapshots, reorder, mismatched PID rejection and dismissal")
            }
            ensure(!panel.showingMembers, "autohide released")
            model.dissolve(first)
            model.dissolve(second)
            model.reconcile([1,2,3])
            render()
            print("PASS clicks, dwell, compact and regular ungroup, thumbnail grid, moving drag preview, selection, drag in/out, transfer, reorder, undo, scroll and Esc")
        }
        let entries = launcher.applications(running: []).filter { $0.url.path.hasPrefix("/System/Applications/") }
        store.set(entries.prefix(3).map { $0.url.path }, forKey: "launchpadFavorites")
        pad.toggle(from: panel, button: view, entries: entries)
        settle(0.15)
        ensure(pad.isVisible && pad.isKeyWindow, "launcher should have key focus")
        func descendants(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap(descendants) }
        try capturePanel(pad, named: "launch-surface", radius: Glass.launchpadRadius)
        let fields = descendants(pad.contentView!)
        let search = fields.compactMap { $0 as? NSSearchField }.first!
        let next = fields.compactMap { $0 as? NSButton }.first { $0.accessibilityLabel() == "下一页" }!
        let surface = fields.compactMap { $0 as? LaunchSurface }.first!
        var tiles: [AppTile] { descendants(pad.contentView!).compactMap { $0 as? AppTile } }
        func gridTiles() -> [AppTile] {
            tiles.filter { !$0.isHidden && $0.accessibilityIdentifier().hasPrefix("app:") == true }
        }
        func favorites() -> [AppTile] {
            tiles.filter { !$0.isHidden && $0.accessibilityIdentifier().hasPrefix("favorite:") == true }
        }
        ensure(favorites().count == 3, "favorite row")
        let first = gridTiles().first!.title
        next.performClick(nil)
        settle(0.22)
        let secondPage = gridTiles().first!.title
        ensure(secondPage != first && favorites().first?.title == entries[0].name, "paging")
        func type(_ value: String) {
            search.stringValue = value
            pad.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: search))
        }
        type("calculator")
        ensure(gridTiles().count == 1 && favorites().isEmpty, "launcher search")
        let editor = search.currentEditor() as! NSTextView
        type("no-results")
        editor.setMarkedText("cal'culator", selectedRange: NSRange(location: 11, length: 0),
                             replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        settle()
        ensure(gridTiles().count == 1 && gridTiles().first?.entry?.url.lastPathComponent == "Calculator.app",
               "marked text should update search before commit")
        ensure(editor.hasMarkedText() && !pad.control(search, textView: editor, doCommandBy: #selector(NSResponder.insertNewline(_:))),
               "input method should keep enter")
        editor.unmarkText()
        type("ca")
        ensure(gridTiles().count >= 2 && gridTiles()[0].selected, "ranked selection")
        _ = pad.control(search, textView: editor, doCommandBy: #selector(NSResponder.moveRight(_:)))
        ensure(gridTiles()[1].selected, "keyboard selection")
        type("missing-app-not-installed")
        ensure(gridTiles().isEmpty && !next.isEnabled, "empty search")
        let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                      windowNumber: pad.windowNumber, context:nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                      isARepeat:false, keyCode:53)!
        pad.sendEvent(key)
        settle()
        ensure(pad.isVisible && search.stringValue.isEmpty && gridTiles().first?.title == secondPage, "escape restores grid")
        let from = gridTiles()[1], name = from.title
        let to = favorites().first!
        from.beginDrag?()
        ensure(surface.drop?(to.convert(CGPoint(x: 8, y: 40), to: surface), true) == true, "drop into favorites")
        from.endDrag?(.move)
        ensure(favorites().first?.title == name, "new favorite")
        let destTile = gridTiles()[1]
        let backToGrid = favorites().first!
        backToGrid.beginDrag?()
        ensure(surface.drop?(destTile.convert(CGPoint(x: 9, y: 44), to: surface), true) == true, "return to grid")
        backToGrid.endDrag?(.move)
        ensure(gridTiles()[1].title == name, "saved drop position")
        pad.sendEvent(key)
        settle()
        ensure(!pad.isVisible, "escape")
        pad.toggle(from: panel, button: view, entries: entries)
        settle()
        ensure(gridTiles()[1].title == name, "order and page on reopen")
        pad.dismiss()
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
        try capturePanel(drawer, named: "drawer-surface", radius: Glass.launchpadRadius)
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
        let leftURL = entries[0].url, rightURL = entries[1].url
        let pins = [leftURL, rightURL].map { BarItem(id: .pin($0), title: launcher.name($0), icon: launcher.icon($0)) }
        let left = BarItem(id: .task(UUID()), title: "A", icon: pins[0].icon, active: true,
                           windowKeys: "123-1", caption: .icon, applications: [leftURL])
        let right = BarItem(id: .task(UUID()), title: "B", icon: pins[1].icon,
                            windowKeys: "124-1", caption: .icon, applications: [rightURL])
        func pinned(_ tasks: [BarItem]) {
            panel.render(pins: pins, tasks: tasks, needsPermission: false, clock: BarItem(id: .clock), compact: false)
            settle()
        }
        func pinButtons() -> [BarButton] {
            view.subviews.compactMap { $0 as? BarButton }.filter { $0.item.buttonID.draggable }
                .sorted { $0.frame.minX < $1.frame.minX }
        }
        pinned([])
        let idle = pinButtons()
        let idleWidth = panel.frame.width
        let centers = idle.map { $0.convert(CGPoint(x: $0.bounds.midX, y: $0.bounds.midY), to: nil) }
        var invoked: BarItem.ID?
        var rightClick = false
        view.invoke = { id, _, right in invoked = id; rightClick = right }
        view.dragEnded = nil
        func clickPin() {
            send(.leftMouseDown, centers[0])
            send(.leftMouseUp, centers[0])
        }
        clickPin()
        ensure(invoked == .pin(leftURL), "closed pin launch")
        pinned([right, left])
        ensure(pinButtons().count == 2 && idle[0] === pinButtons()[0] && idle[1] === pinButtons()[1],
               "reuse fixed buttons")
        ensure(panel.frame.width == idleWidth && idle[0].item.active && idle[0].accessibilityIdentifier() == "123-1",
               "fixed geometry and active window key")
        clickPin()
        ensure(invoked == left.id && !rightClick, "pinned window toggle")
        send(.rightMouseDown, centers[0])
        send(.rightMouseUp, centers[0])
        ensure(invoked == left.id && rightClick, "pinned window menu")
        var drop: (BarItem.ID, BarItem.ID, DropAction)?
        view.dropped = { drop = ($0, $1, $2) }
        send(.leftMouseDown, centers[0])
        send(.leftMouseDragged, centers[1])
        send(.leftMouseUp, centers[1])
        ensure(drop?.0 == .pin(leftURL) && drop?.1 == .pin(rightURL) && drop?.2 == .after, "live pin order")
        send(.leftMouseDown, centers[0])
        send(.leftMouseDragged, centers[1])
        settle(0.55)
        ensure(idle[1].preview.count == 2, "pinned group preview")
        send(.leftMouseUp, centers[1])
        ensure(drop?.0 == left.id && drop?.1 == right.id && drop?.2 == .group, "live pin group")
        pinned([])
        clickPin()
        ensure(invoked == .pin(leftURL) && !idle[0].item.active && idle[0].item.windowKeys == nil,
               "pin recovers after last window exits")
        print("PASS shared pin identity, clicks, right click, order, grouping, return to launch")
        panel.orderOut(nil)
        print("PASS launchpad focus, paging, search, IME, arrows, favorites, drag, escape, reopen")
    }
}
