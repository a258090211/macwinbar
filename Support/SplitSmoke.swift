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
        fixture.arguments = ["--fixture", "--regular", "--split-fixture", "--four"]
        try fixture.run()
        defer { if fixture.isRunning { fixture.terminate() } }
        let pid = fixture.processIdentifier
        let index = WindowIndex()
        defer { index.stop() }
        index.reconcile(rescan: true)
        func windows() -> [TrackedWindow] { index.windows.filter { $0.pid == pid } }
        try until("fixture") {
            if !index.apps.contains(where: { $0.processIdentifier == pid }) { index.reconcile(rescan: true) }
            return windows().count == 4
        }
        let app = NSRunningApplication(processIdentifier: pid)!
        let allKeys = windows().map(\.id)
        let keys = Array(allKeys.prefix(2))
        let elements = windows().prefix(2).map(\.element)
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
        controller.grouping = { order.splitGroupPlan($0) }
        controller.join = { order.groupSplitWindows($0) }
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
        func covered(_ mask: SplitResizePreview, area: CGRect, count: Int) -> Bool {
            guard mask.frame == display.flipped(area), mask.isOpaque, mask.backgroundColor.alphaComponent == 1,
                  let tiles = mask.contentView?.subviews.compactMap({ $0 as? NSVisualEffectView }) else { return false }
            return tiles.count == count && tiles.allSatisfy { $0.blendingMode == .withinWindow }
        }
        // Exercise the real AppKit drag path without moving the user's mouse.
        // Grab two points off-center to check that the grip offset is preserved.
        func send(_ type: NSEvent.EventType, to divider: SplitDivider, at point: CGPoint? = nil, clicks: Int = 1) {
            let screen = point.map { CGPoint(x: $0.x, y: display.primaryTop - $0.y) }
                ?? CGPoint(x: divider.frame.midX, y: divider.frame.midY)
            let local = divider.convertPoint(fromScreen: CGPoint(x: screen.x + 2, y: screen.y - 2))
            divider.sendEvent(NSEvent.mouseEvent(with: type, location: local, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: divider.windowNumber,
                context: nil, eventNumber: 1, clickCount: clicks, pressure: 1)!)
        }
        func drain() throws {
            var done = false
            actions.drain { done = true }
            try until("window commands drained") { done }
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
        func moveFixture(_ position: Int, to rect: CGRect, presentedAt final: CGRect? = nil) throws {
            guard let target = controller.targets([allKeys[position]]).first,
                  target.window.pid == pid, let from = AX.frame(target.window.element) else {
                throw Failure(message: "fixture identity")
            }
            var result: SplitResult?
            actions.placeSplit([SplitMove(target: target, from: from, to: rect)]) { result = $0 }
            try until("window \(position) presented at \(final ?? rect)") {
                result == .applied && WindowServer.surfaces()?.contains(where: {
                    $0.belongs(to: target.window) && $0.frame == (final ?? rect)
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
        let bar = SnapBarLayout(on: display)
        func hit(_ template: SnapTemplate, _ index: Int) -> CGPoint {
            let r = bar.tiles.first { $0.zone == SnapZone(template: template, index: index) }!.rect
            return CGPoint(x: r.midX, y: r.midY)
        }
        func verifyPreview(_ template: SnapTemplate, _ index: Int) throws {
            let pt = hit(template, index)
            controller.sample(at: pt, released: false)
            let rect = display.flipped(template.frames(in: display.workArea)[index]).insetBy(dx: 5, dy: 5)
            guard overlay(SnapBar.self)?.frame == display.flipped(bar.frame),
                  overlay(SnapBar.self)?.ignoresMouseEvents == true,
                  overlay(SnapPreview.self)?.ignoresMouseEvents == true,
                  overlay(SnapPreview.self)?.frame == rect else {
                throw Failure(message: "preview mismatch for \(template) \(index), expected \(rect), got \(String(describing: overlay(SnapPreview.self)?.frame))")
            }
        }
        let top = CGPoint(x: display.workArea.midX, y: display.flipped(display.frame).minY + 2)
        let outside = CGPoint(x: screen.frame.minX + 2, y: display.workArea.midY)
        controller.detach(keys[0])
        controller.beginDrag(at: press)
        controller.sample(at: top, released: false)
        guard overlay(SnapBar.self) == nil else { throw Failure(message: "stationary file drag") }
        let during = original[0].offsetBy(dx: 0, dy: -120)
        try moveFixture(0, to: during)
        controller.sample(at: outside, released: false)
        guard overlay(SnapBar.self) == nil else { throw Failure(message: "left edge") }
        controller.sample(at: top, released: false)
        for tile in bar.tiles {
            try verifyPreview(tile.zone.template, tile.zone.index)
            guard frames() == [during, original[1]] else { throw Failure(message: "resized before release") }
        }
        controller.sample(at: outside, released: false)
        guard overlay(SnapPreview.self) == nil, overlay(SnapBar.self) == nil else { throw Failure(message: "top exit") }
        controller.sample(at: top, released: false)
        try verifyPreview(.quarters, 3)
        controller.sample(at: bar.frame.origin, released: true)
        guard overlay(SnapPreview.self) == nil, overlay(SnapBar.self) == nil, frames() == [during, original[1]] else {
            throw Failure(message: "released over background")
        }
        try moveFixture(0, to: original[0])
        controller.beginDrag(at: press)
        try moveFixture(0, to: during)
        controller.sample(at: top, released: false)
        try verifyPreview(.wideRight, 1)
        controller.sample(at: hit(.halves, 0), released: true)
        try until("first placement") { frames() == [half[.left], original[1]] }
        guard overlay(SplitPicker.self) == nil, overlay(SnapBar.self) == nil, overlay(SnapPreview.self) == nil else {
            throw Failure(message: "unexpected automatic picker")
        }
        try command("靠左，选择搭档", for: [keys[0]])
        try until("second picker") { overlay(SplitPicker.self) != nil }
        guard let button: NSButton = find(overlay(SplitPicker.self)?.contentView, where: {
            $0.accessibilityIdentifier() == "split-choice-" + keys[1].uuidString
        }) else { throw Failure(message: "partner absent") }
        try checkHit(button)
        button.performClick(nil)
        try until("pair and divider") { frames() == [half[.left],half[.right]] && overlay(SplitDivider.self) != nil }
        guard order.slots.count == 2, let divider = overlay(SplitDivider.self) else { throw Failure(message: "unexpected group") }
        let narrow = CGPoint(x: display.workArea.minX + 120, y: display.workArea.midY)
        send(.leftMouseDown, to: divider)
        send(.leftMouseDragged, to: divider, at: narrow)
        try drain()
        guard let mask = overlay(SplitResizePreview.self), mask.ignoresMouseEvents, !mask.canBecomeKey,
              covered(mask, area: display.workArea, count: 2), frames() == [half[.left],half[.right]],
              divider.frame.midX == half.boundary else { throw Failure(message: "changed windows during preview") }
        divider.handle.cancelOperation(nil)
        send(.leftMouseUp, to: divider, at: narrow)
        try drain()
        guard !mask.isVisible, !divider.handle.dragging, frames() == [half[.left],half[.right]]
        else { throw Failure(message: "cancelled resize committed") }
        send(.leftMouseDown, to: divider)
        send(.leftMouseDragged, to: divider, at: narrow)
        send(.leftMouseUp, to: divider)
        guard overlay(SplitResizePreview.self) == nil, frames() == [half[.left],half[.right]]
        else { throw Failure(message: "returning to the start left a mask") }
        send(.leftMouseDown, to: divider)
        send(.leftMouseDragged, to: divider, at: narrow)
        send(.leftMouseUp, to: divider, at: narrow)
        try until("minimum width") {
            frames().first?.width == 280 && divider.frame.midX == display.workArea.minX + 280 && overlay(SplitResizePreview.self) == nil
        }
        let clamped = frames()
        let changed = SplitLayout(area: display.workArea, boundary: display.workArea.midX + 118)
        send(.leftMouseDown, to: divider)
        for i in 0..<118 {
            send(.leftMouseDragged, to: divider, at: CGPoint(x: display.workArea.midX + CGFloat(i), y: display.workArea.midY))
        }
        try drain()
        guard let moving = overlay(SplitResizePreview.self), frames() == clamped,
              let tiles = moving.contentView?.subviews.compactMap({ $0 as? NSVisualEffectView }),
              let leftTile = tiles.min(by: { $0.frame.minX < $1.frame.minX }),
              leftTile.frame.maxX + 2 == display.workArea.midX.rounded() + 117 - display.workArea.minX
        else { throw Failure(message: "mask did not follow pointer independently of windows") }
        send(.leftMouseUp, to: divider, at: CGPoint(x: changed.boundary, y: display.workArea.midY))
        guard moving.isVisible else { throw Failure(message: "mask vanished before the resize completed") }
        try until("resize to latest") {
            frames() == [changed[.left],changed[.right]] && divider.frame.midX == changed.boundary && !moving.isVisible
        }
        print("PASS opaque resize mask through handover, cancel, return to origin, 118 drag samples, exact release")
        guard let join: NSButton = find(overlay(SplitJoinButton.self)?.contentView, where: {
            $0.accessibilityIdentifier() == "split-join" && $0.title == "成组"
        }) else { throw Failure(message: "join button absent") }
        try checkHit(join)
        join.performClick(nil)
        guard order.slots.count == 1, order.slots[0].members == keys, frames() == [changed[.left],changed[.right]]
        else { throw Failure(message: "group moved windows") }
        controller.update(panels: [panel], enabled: true)
        order.dissolve(order.slots[0].id)
        controller.update(panels: [panel], enabled: true)
        send(.leftMouseDown, to: divider, clicks: 2)
        send(.leftMouseUp, to: divider, clicks: 2)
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
        controller.update(panels: [panel], enabled: true, topEnabled: false)
        controller.join(keys)
        try command("靠右，选择搭档", for: [keys[0]])
        try until("grouped picker") { overlay(SplitPicker.self) != nil }
        try pickerKey(125, "\u{f701}")
        try pickerKey(126, "\u{f700}")
        try pickerKey(36, "\r")
        try until("grouped pair") { frames() == [half[.right], half[.left]] && overlay(SplitDivider.self) != nil }
        guard overlay(SplitJoinButton.self) == nil else { throw Failure(message: "already grouped") }
        let left = half[.left]
        let grab = CGPoint(x: left.midX, y: left.minY + 16)
        let drop = CGPoint(x: grab.x + 110, y: grab.y + 80)
        controller.beginDrag(at: grab)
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
        print("PASS top preview/exit, all zones, release, chooser, Esc, independent pair, minimum width, group, dissolve, equalize, minimize/resume, restore, menu with bar off, grouped split, drag away")

        controller.update(panels: [panel], enabled: true)
        order.reconcile(allKeys)
        let groupID = order.slots[0].id
        let allElements = controller.targets(allKeys).map(\.window.element)
        func allFrames() -> [CGRect] { allElements.compactMap { AX.frame($0) } }
        func dropFixture(_ i: Int, _ template: SnapTemplate, _ slot: Int) throws {
            let item = controller.targets([allKeys[i]])[0]
            let rect = allFrames()[i]
            let start = CGPoint(x: rect.midX, y: rect.minY + 16)
            guard item.window.pid == pid else { throw Failure(message: "unsafe fixture") }
            _ = AXUIElementPerformAction(item.window.element, kAXRaiseAction as CFString)
            // AX can expose a completed placement while the compositor
            // still shows an intermediate position at the previous size.
            try until("title hit with settled frame") {
                guard let hit = WindowServer.surfaces()?.first(where: { $0.frame.contains(start) }) else { return false }
                return hit.belongs(to: item.window) && hit.frame == rect
            }
            controller.beginDrag(at: start)
            let dx: CGFloat = start.x > display.workArea.midX ? -80 : 80
            let dragged = rect.offsetBy(dx: dx, dy: rect.minY > display.workArea.minY + 60 ? -60 : 0)
            try moveFixture(i, to: dragged)
            controller.sample(at: CGPoint(x: start.x + dx, y: top.y), released: false)
            try verifyPreview(template, slot)
            controller.sample(at: hit(template, slot), released: true)
        }
        func visibleDividers() -> [SplitSeam: SplitDivider] {
            let shown = NSApp.windows.compactMap { $0 as? SplitDivider }.filter(\.isVisible)
            return Dictionary(uniqueKeysWithValues: shown.map { ($0.handle.seam, $0) })
        }
        let area = display.workArea
        func verifyGrid(_ grid: SplitGrid) -> Bool {
            let handles = grid.handles(occupied: Set(grid.frames.indices))
            let dividers = visibleDividers()
            let actual = allFrames()
            return grid.frames.allSatisfy(actual.contains) && dividers.count == handles.count &&
                handles.allSatisfy { dividers[$0.key]?.frame == display.flipped($0.value) }
        }
        func resize(_ grid: SplitGrid, _ seam: SplitSeam, _ point: CGPoint?,
                    minimums: [Int: CGSize] = [:]) throws -> SplitGrid {
            try until("ready \(grid.template) \(seam)") { verifyGrid(grid) }
            let before = allFrames()
            let next = grid.resized(seam, to: point, minimums: minimums)
            let expected = before.map { frame in grid.frames.firstIndex(of: frame).map { next.frames[$0] } ?? frame }
            guard let divider = visibleDividers()[seam] else { throw Failure(message: "absent \(seam)") }
            if let point {
                send(.leftMouseDown, to: divider)
                send(.leftMouseDragged, to: divider, at: point)
                let cells = grid.affected(by: seam)
                let area = cells.reduce(CGRect.null) { $0.union(grid.frames[$1]) }
                guard let mask = overlay(SplitResizePreview.self), covered(mask, area: area, count: cells.count),
                      allFrames() == before else { throw Failure(message: "bad mask for \(grid.template) \(seam)") }
                send(.leftMouseUp, to: divider, at: point)
            } else {
                send(.leftMouseDown, to: divider, clicks: 2)
                send(.leftMouseUp, to: divider, clicks: 2)
            }
            try until("resize \(grid.template) \(seam) to \(String(describing: point))") {
                verifyGrid(next) && allFrames() == expected && overlay(SplitResizePreview.self) == nil
            }
            return next
        }
        let upLeft = CGPoint(x: area.midX - 106, y: area.midY - 87)
        let downRight = CGPoint(x: area.midX + 89, y: area.midY + 115)
        let limits = Dictionary(uniqueKeysWithValues: (0..<4).map { ($0, CGSize(width: 280, height: 150)) })
        // Distinct originals catch swaps or reuse of another member's size.
        try moveFixture(2, to: allFrames()[2].insetBy(dx: -23, dy: -16))
        try moveFixture(3, to: allFrames()[3].insetBy(dx: -39, dy: -32))
        let previous = allFrames()
        let thirds = SnapTemplate.thirds.frames(in: display.workArea)
        try dropFixture(2, .thirds, 1)
        try until("reflow only known pair") {
            allFrames() == [thirds[2], thirds[0], thirds[1], previous[3]] && verifyGrid(SplitGrid(.thirds, in: area))
        }
        guard order.slot(groupID)?.members == Array(allKeys.prefix(3)), overlay(SplitJoinButton.self) == nil else {
            throw Failure(message: "third participant did not join existing pair")
        }
        var columns = try resize(SplitGrid(.thirds, in: area), .column, upLeft)
        columns = try resize(columns, .secondColumn, CGPoint(x: area.minX, y: 0), minimums: limits)
        try command("三列等分", for: [keys[0]])
        try until("three equal columns") { verifyGrid(SplitGrid(.thirds, in: area)) }
        order.dissolve(groupID)
        controller.update(panels: [panel], enabled: true)
        for template in [SnapTemplate.mainLeft, .mainRight] {
            try dropFixture(2, template, 1)
            try until("three-window grouping affordance") { verifyGrid(SplitGrid(template, in: area)) }
            guard order.slots.count == 4, let control: NSButton = find(overlay(SplitJoinButton.self)?.contentView, where: {
                $0.accessibilityIdentifier() == "split-join" && $0.title == "成组"
            }) else { throw Failure(message: "missing explicit three-window grouping") }
            if template == .mainRight {
                let framesBefore = allFrames()
                try checkHit(control)
                control.performClick(nil)
                guard order.slots.count == 2, let slot = order.containing(keys[0]),
                      Set(slot.members) == Set(allKeys.prefix(3)), allFrames() == framesBefore else {
                    throw Failure(message: "manual grouping did not include exactly three")
                }
            }
            var main = try resize(SplitGrid(template, in: area), .column, upLeft)
            main = try resize(main, .row, downRight)
            main = try resize(main, .row, nil)
            _ = try resize(main, .column, nil)
        }
        print("PASS both third cuts, middle minimum, main-left and main-right vertical and short horizontal dividers")
        let grid = SnapTemplate.quarters.frames(in: display.workArea)
        let priorGroup = order.containing(keys[0])!
        try dropFixture(3, .quarters, 3)
        try until("fill all four") {
            let actual = allFrames()
            return actual[3] == grid[3] && grid.allSatisfy(actual.contains)
        }
        try until("fourth participant joins same group") {
            order.slot(priorGroup.id)?.members == priorGroup.members + [allKeys[3]] && overlay(SplitJoinButton.self) == nil
        }
        print("PASS auto-join third and fourth, explicit three-window grouping, no regroup on resize")
        var four = try resize(SplitGrid(.quarters, in: area), .row, upLeft)
        four = try resize(four, .column, downRight)
        four = try resize(four, .center, CGPoint(x: area.minX + 92, y: area.maxY - 80), minimums: limits)
        four = try resize(four, .center, downRight)
        _ = try resize(four, .center, nil)
        print("PASS four-way row/column/center drag, two-axis limits and reset")
        let occupied = allFrames()
        let swap = grid.firstIndex(of: occupied[2])!
        order.dissolve(priorGroup.id)
        controller.update(panels: [panel], enabled: true)
        try dropFixture(3, .quarters, swap)
        try until("swap occupied tile without disturbing neighbors") {
            var expected = occupied
            expected.swapAt(2, 3)
            return allFrames() == expected
        }
        try until("explicit four-window group") { overlay(SplitJoinButton.self) != nil && order.slots.count == 4 }
        try command("将 4 扇分屏窗口成组", for: [keys[0]])
        guard order.slots.count == 1, Set(order.slots[0].members) == Set(allKeys) else {
            throw Failure(message: "four-way context menu")
        }
        // Pull a corner into the free space of its own cell. The remaining
        // row and column must still have usable handles, with no center grip.
        let cell = grid[swap]
        let title = CGPoint(x: cell.midX, y: cell.minY + 16)
        let loose = CGPoint(x: title.x + 40, y: title.y + 68)
        try until("settled corner") {
            guard let hit = WindowServer.surfaces()?.first(where: { $0.frame.contains(title) }) else { return false }
            return hit.pid == pid && hit.frame == cell && hit.belongs(to: controller.targets([allKeys[3]])[0].window)
        }
        controller.beginDrag(at: title)
        try moveFixture(3, to: cell.offsetBy(dx: 40, dy: cell.minY == area.minY ? 68 : -68))
        let travel = CGPoint(x: title.x + 40, y: title.y + (cell.minY == area.minY ? 68 : -68))
        controller.sample(at: travel, released: false)
        controller.sample(at: loose, released: true)
        try until("keep remaining dividers") {
            allFrames()[3].size == previous[3].size && Set(visibleDividers().keys) == [.row, .column]
        }
        let detached = allFrames()[3]
        let adjusted = SplitGrid(.quarters, in: area).resized(.column, to: upLeft)
        guard let remaining = visibleDividers()[.column] else { throw Failure(message: "surviving divider missing") }
        send(.leftMouseDown, to: remaining)
        send(.leftMouseDragged, to: remaining, at: upLeft)
        guard let partial = overlay(SplitResizePreview.self), covered(partial, area: area, count: 3)
        else { throw Failure(message: "gap in partial grid mask") }
        send(.leftMouseUp, to: remaining, at: upLeft)
        try until("surviving column remains linked") {
            let actual = allFrames()
            return !partial.isVisible && actual[3] == detached && adjusted.frames.indices.allSatisfy {
                $0 == swap || actual.contains(adjusted.frames[$0])
            }
        }
        print("PASS drag a corner out, preserve remaining row and column, resize without moving the detached window")
        let priorThree = allFrames()
        let third = priorThree[2]
        let handle = CGPoint(x: third.midX, y: third.minY + 16)
        let thirdTarget = controller.targets([allKeys[2]])[0]
        _ = AXUIElementPerformAction(thirdTarget.window.element, kAXRaiseAction as CFString)
        try until("settled third participant") {
            let hit = WindowServer.surfaces()?.first(where: { $0.frame.contains(handle) })
            return hit?.belongs(to: thirdTarget.window) == true && hit?.frame == third
        }
        let position = CGPoint(x: handle.x - 44, y: handle.y + (third.minY == area.minY ? 72 : -72))
        controller.beginDrag(at: handle)
        // Release before the compositor presents the first movement sample.
        controller.sample(at: position, released: true)
        let expectedThird = SplitLayout.detached(previous[2].size, at: position, grab: CGPoint(x: 0.5, y: 16), in: area)
        // The controller can already have restored the original size by the
        // next poll. Verify the write and the final composited frame.
        try moveFixture(2, to: third.offsetBy(dx: -44, dy: third.minY == area.minY ? 72 : -72), presentedAt: expectedThird)
        try until("third original after reflow and swap") {
            var wanted = priorThree
            wanted[2] = expectedThird
            return allFrames() == wanted && order.slots.count == 1
        }
        print("PASS distinct original sizes for third and fourth after reflow, swap, resize and immediate release")
        let wide = SnapTemplate.wideLeft.frames(in: display.workArea)
        try dropFixture(2, .wideLeft, 0)
        try until("link uneven columns") {
            allFrames()[2] == wide[0] && allFrames().contains(wide[1]) &&
            overlay(SplitDivider.self)?.frame.midX == wide[0].maxX
        }
        print("PASS linked pair to thirds, ordinary window untouched, four-way grid, occupied slot swap, uneven columns with divider")

        // A minimized partner is never raised to fill a hole. A manual
        // change to a participant's frame also opts it out of future fills.
        let joined = allFrames()
        let peerIndex = joined.firstIndex(of: wide[1])!
        let peer = controller.targets([allKeys[peerIndex]])[0]
        actions.perform(.minimize, on: peer.window, app: app) { _ in }
        try until("hidden peer") {
            AX.bool(peer.window.element, kAXMinimizedAttribute) == true && overlay(SplitDivider.self) == nil
        }
        let free = allKeys.indices.filter { $0 != 2 && $0 != peerIndex }
        let rows = SnapTemplate.rows.frames(in: display.workArea)
        try dropFixture(free[0], .rows, 0)
        try until("skip minimized") { allFrames()[free[0]] == rows[0] && allFrames()[2] == rows[1] }
        var stacked = try resize(SplitGrid(.rows, in: area), .row, upLeft)
        stacked = try resize(stacked, .row, CGPoint(x: 0, y: area.minY + 60), minimums: limits)
        stacked = try resize(stacked, .row, CGPoint(x: 0, y: area.maxY - 80), minimums: limits)
        _ = try resize(stacked, .row, nil)
        print("PASS top and bottom height limits and double-click reset")
        let manual = rows[1].insetBy(dx: 45, dy: 40)
        try moveFixture(2, to: manual)
        try dropFixture(free[1], .thirds, 1)
        try until("skip manual") {
            [thirds[0], thirds[2]].contains(allFrames()[free[0]]) && allFrames()[free[1]] == thirds[1]
        }
        guard allFrames()[2] == manual, AX.bool(peer.window.element, kAXMinimizedAttribute) == true else {
            throw Failure(message: "unexpected automatic change")
        }
        print("PASS minimized and manually resized windows excluded from auto-fill")

        controller.stop()
        controller.update(panels: [panel], enabled: true)
        let independent = free[1]
        for tile in bar.tiles {
            let expected = tile.zone.frame(in: display.workArea)
            let prior = allFrames()
            try dropFixture(independent, tile.zone.template, tile.zone.index)
            try until("apply " + String(describing: tile.zone)) {
                var wanted = prior
                wanted[independent] = expected
                return allFrames() == wanted && overlay(SnapBar.self) == nil && overlay(SnapPreview.self) == nil
            }
        }
        print("PASS all", bar.tiles.count, "zones applied to a single window with every other frame unchanged")
    }
}
