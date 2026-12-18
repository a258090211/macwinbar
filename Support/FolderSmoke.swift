import AppKit
import QuickLookUI

/// Exercises the real panel using only a disposable directory and private defaults.
@main @MainActor
struct FolderSmoke {
    struct Failure: Error {
        let message: String
        init(_ message: String) { self.message = message }
    }

    static func wait(_ duration: TimeInterval = 0.06) {
        RunLoop.current.run(until: Date(timeIntervalSinceNow: duration))
    }

    static func expect(_ message: String, _ condition: () -> Bool) throws {
        let until = Date(timeIntervalSinceNow: 4)
        while !condition() {
            if Date() > until { throw Failure(message) }
            wait(0.015)
        }
    }

    static func main() {
        do { try test() } catch { print("FAIL", error); exit(1) }
    }

    static func test() throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        let files = FileManager.default
        let base = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let root = base.appendingPathComponent("设计资料", isDirectory: true)
        let child = root.appendingPathComponent("交付文稿", isDirectory: true)
        let other = root.appendingPathComponent("参考图片", isDirectory: true)
        let suite = "local.windowbar.folders." + UUID().uuidString
        let store = UserDefaults(suiteName: suite)!
        store.set([String](), forKey: "pinnedApplications")
        defer {
            try? files.removeItem(at: base)
            store.removePersistentDomain(forName: suite)
        }
        for dir in [child, other] { try files.createDirectory(at: dir, withIntermediateDirectories: true) }
        let contents = "城市漫步 · 路线手册\n\n第一站  河畔公园\n第二站  城市美术馆\n第三站  湖滨书店"
        let text = "周末路线.txt"
        for dir in [root, child] {
            try contents.write(to: dir.appendingPathComponent(text), atomically: true, encoding: .utf8)
        }
        try contents.write(to: child.appendingPathComponent("交付清单.txt"), atomically: true, encoding: .utf8)
        let examples = ["01 启动台.png": "Launchpad.png", "02 窗口组.png": "GroupPreview.png",
                        "03 顶部分屏条.png": "SnapBar.png", "04 紧凑模式.png": "Compact.png",
                        "05 使用说明.md": "WindowGroupsAndSplit.md", "06 测试记录.md": "Verification.md"]
        for (name, source) in examples {
            try files.copyItem(at: URL(fileURLWithPath: "Docs/" + source), to: root.appendingPathComponent(name))
        }
        let total = 51 + examples.count
        for i in 1...48 {
            let file = root.appendingPathComponent("行程记录 \(i).txt")
            try contents.write(to: file, atomically: true, encoding: .utf8)
            try files.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -Double(i) * 3600)],
                                    ofItemAtPath: file.path)
        }
        let launcher = Launcher(defaults: store)
        guard launcher.accept(root, inDrawer: false) else { throw Failure("pin folder") }
        guard let screen = NSScreen.screens.first else { throw Failure("no display") }
        let d = Display(frame: screen.frame, visible: screen.visibleFrame.insetBy(dx: 28, dy: 70),
                        primaryTop: screen.frame.maxY)
        let bar = TaskbarPanel.make(display: d)
        let panel = FolderPanel(launcher: launcher, defaults: store)
        defer { panel.dismiss(); bar.orderOut(nil) }
        let item = BarItem(id: .pin(root), title: launcher.name(root), icon: launcher.icon(root))
        bar.render(pins: [item], tasks: [], needsPermission: false, clock: BarItem(id: .clock, title: "09:41"),
                   compact: false)
        bar.orderFrontRegardless()
        guard let button = bar.strip.subviews.compactMap({ $0 as? BarButton }).first(where: { $0.item.id == item.id })
        else { throw Failure("pin missing from taskbar") }
        var opened: [URL] = []
        panel.open = { opened.append($0) }
        func present(_ folder: URL) {
            panel.toggle(folder, on: bar, at: button)
            wait()
        }
        func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
        present(root)
        let ui = views(panel.contentView!)
        guard let table = ui.compactMap({ $0 as? NSTableView }).first,
              let search = ui.compactMap({ $0 as? NSSearchField }).first,
              let scope = ui.compactMap({ $0 as? NSButton }).first(where: { $0.title == "含子文件夹" })
        else { throw Failure("controls unavailable") }
        func key(_ code: UInt16, _ text: String = "", _ flags: NSEvent.ModifierFlags = []) {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)!
            panel.sendEvent(event)
            wait(0.02)
        }
        func query(_ value: String) {
            search.stringValue = value
            panel.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: search))
        }
        func click(_ row: Int, count: Int = 1) throws {
            table.scrollRowToVisible(row)
            wait()
            let rect = table.rect(ofRow: row)
            let point = table.convert(CGPoint(x: rect.minX + 95, y: rect.midY), to: nil)
            guard panel.contentView!.bounds.contains(point) else { throw Failure("row outside scroll area") }
            func mouse(_ type: NSEvent.EventType) -> NSEvent {
                NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                    context: nil, eventNumber: 1, clickCount: count, pressure: 1)!
            }
            NSApp.postEvent(mouse(.leftMouseUp), atStart: true)
            panel.sendEvent(mouse(.leftMouseDown))
            wait()
        }
        func shot(_ name: String) throws {
            try capturePanel(panel, named: "folder-" + name, radius: 19)
        }
        func hover(_ index: Int) throws {
            let rect = table.rect(ofRow: index)
            let point = table.convert(CGPoint(x: rect.midX, y: rect.midY), to: nil)
            let event = NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                context: nil, eventNumber: 1, clickCount: 0, pressure: 0)!
            panel.sendEvent(event)
            wait()
            guard hovered() == [index] else { throw Failure("hover \(index), got \(hovered())") }
        }
        func hovered() -> [Int] {
            var indexes: [Int] = []
            table.enumerateAvailableRowViews { row, index in
                if (row as? FolderRow)?.hovered == true { indexes.append(index) }
            }
            return indexes
        }
        func preview() -> QLPreviewView? { views(panel.contentView!).compactMap { $0 as? QLPreviewView }.first }
        try expect("complete listing") { panel.isKeyWindow && !panel.loading && panel.items.count == total }
        guard bar.showingLauncher, d.visible.contains(panel.frame), bar.frame.maxY < panel.frame.minY,
              table.numberOfRows == total else { throw Failure("panel positioning") }
        try shot("list")
        try hover(0)
        try hover(3)
        guard table.selectedRow == -1, opened.isEmpty, panel.directory == root else { throw Failure("hover activated item") }
        table.scroll(CGPoint(x: 0, y: 12 * table.rowHeight))
        wait()
        guard hovered() == [15] else { throw Failure("hover after scroll \(hovered())") }
        table.scroll(.zero)
        wait()
        try click(2)
        try hover(1)
        guard table.selectedRow == 2, panel.directory == root else { throw Failure("hover changed selection") }
        try shot("hover")
        key(49, " ")
        try expect("image preview") { preview()?.previewItem?.previewItemURL?.pathExtension == "png" }
        try hover(4)
        guard preview()?.previewItem?.previewItemURL == panel.items[2].url else { throw Failure("hover changed preview") }
        let exit = NSEvent.enterExitEvent(with: .mouseExited, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: panel.windowNumber, context: nil, eventNumber: 1, trackingNumber: 0, userData: nil)!
        table.mouseExited(with: exit)
        guard hovered().isEmpty, table.selectedRow == 2 else { throw Failure("pointer exit") }
        print("PASS hover on folders and files, scrolling, selection, Quick Look and exit")
        try shot("image")
        key(49, " ")
        guard preview() == nil else { throw Failure("toggle off") }
        try click(36)
        guard table.selectedRow == 36, opened.isEmpty else { throw Failure("single-click selection") }
        key(49, " ")
        try expect("space preview") { preview()?.previewItem?.previewItemURL == panel.items[36].url }
        try shot("preview")
        key(125)
        try expect("preview follow") { preview()?.previewItem?.previewItemURL == panel.items[37].url }
        key(53)
        guard preview() == nil, panel.isVisible else { throw Failure("escape preview") }
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let row = table.rect(ofRow: 37)
        guard table.verticalMotionCanBeginDrag,
              table.canDragRows(with: [37], at: CGPoint(x: row.midX, y: row.midY)),
              let cell = table.view(atColumn: 0, row: 37, makeIfNecessary: true) as? NSTableCellView,
              !cell.draggingImageComponents.isEmpty,
              let writer = table.dataSource?.tableView?(table, pasteboardWriterForRow: 37),
              pasteboard.writeObjects([writer]),
              let received = pasteboard.readObjects(forClasses: [NSURL.self],
                  options: [.urlReadingFileURLsOnly: true])?.first as? URL,
              received == panel.items[37].url, try String(contentsOf: received, encoding: .utf8) == contents
        else { throw Failure("drag file URL") }
        print("PASS complete list, scroll, single click, Quick Look, arrows, Esc and drag URL")
        key(3, "f", .command)
        query("路线")
        try expect("current folder only") { !panel.loading && panel.items.count == 1 }
        scope.performClick(nil)
        try expect("recursive search") { !panel.loading && panel.items.count == 2 }
        guard Set(panel.items.map(\.parent)) == ["", "交付文稿"] else { throw Failure("paths") }
        try shot("search")
        key(125)
        guard table.selectedRow == 0 else { throw Failure("down from search skipped first result") }
        key(49, " ")
        try expect("preview search result") { preview() != nil }
        key(53)
        key(3, "f", .command)
        query("交付文稿")
        try expect("find folder") { !panel.loading && panel.items.count == 1 }
        try click(0)
        try expect("single click enters") { !panel.loading && panel.directory?.lastPathComponent == child.lastPathComponent &&
            panel.items.count == 2 && search.stringValue.isEmpty }
        try click(0, count: 2)
        guard panel.isVisible, opened.isEmpty else { throw Failure("double click entered a file in the next folder") }
        key(126, "", .command)
        try expect("restore search and selection") {
            !panel.loading && panel.directory == root && search.stringValue == "交付文稿" && table.selectedRow == 0
        }
        key(53)
        try expect("escape search") { !panel.loading && search.stringValue.isEmpty && panel.items.count == total }
        print("PASS search scope, nested same names, navigation and history")
        panel.applySort(.modified)
        try expect("modified sort") { !panel.loading && panel.items.map { $0.modified ?? .distantPast } ==
            panel.items.compactMap(\.modified).sorted(by: >) }
        let new = root.appendingPathComponent("最新文稿.txt")
        try contents.write(to: new, atomically: true, encoding: .utf8)
        try expect("watch for creation") { !panel.loading && panel.items.first?.name == new.lastPathComponent }
        try click(0)
        try click(0, count: 2)
        try expect("double click opens") { !panel.isVisible && opened.map(\.lastPathComponent) == [new.lastPathComponent] }
        guard !bar.showingLauncher, panel.items.isEmpty else { throw Failure("dismissal cleanup") }
        present(root)
        try expect("remembered sort") { !panel.loading && panel.items.first?.name == new.lastPathComponent }
        try files.removeItem(at: new)
        try expect("watch for removal") { !panel.loading && panel.items.count == total }
        query("行程记录 47")
        try expect("query after reopening") { !panel.loading && panel.items.count == 1 }
        key(36, "\r")
        try expect("return opens match") { !panel.isVisible && opened.last?.lastPathComponent == "行程记录 47.txt" }
        present(root)
        scope.performClick(nil)
        query("行程")
        present(other)
        wait(0.35)
        guard panel.items.isEmpty, !panel.loading, panel.directory == other else { throw Failure("late search result") }
        present(other)
        guard !panel.isVisible else { throw Failure("toggle closes") }
        let deep = (1...13).reduce(other) { $0.appendingPathComponent("目录\($1)", isDirectory: true) }
        try files.createDirectory(at: deep, withIntermediateDirectories: true)
        for i in 1...2100 { try Data().write(to: other.appendingPathComponent("批量-\(i).txt")) }
        let latest = deep.appendingPathComponent("批量-最新.txt")
        try Data().write(to: latest)
        try files.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 60)], ofItemAtPath: latest.path)
        present(other)
        try expect("large folder") { !panel.loading && panel.items.count == 2101 }
        panel.applySort(.modified)
        query("批量")
        try expect("local search before expanding scope") { !panel.loading && panel.items.count == 2100 }
        scope.performClick(nil)
        try expect("all batches sorted by date") {
            !panel.loading && panel.items.count == 2101 && panel.items.first?.name == latest.lastPathComponent
        }
        query("批量-")
        query("批量-最新")
        try expect("new search supersedes earlier batches") {
            !panel.loading && panel.items.count == 1 && panel.items.first?.name == latest.lastPathComponent
        }
        panel.dismiss()
        print("PASS recursive search beyond 2,000 hits and 12 levels, global sort and query replacement")
        let narrowArea = CGRect(origin: d.visible.origin, size: CGSize(width: 660, height: 540))
        let narrow = TaskbarPanel.make(display: Display(frame: d.frame, visible: narrowArea, primaryTop: d.primaryTop))
        narrow.render(pins: [item], tasks: [], needsPermission: false, clock: BarItem(id: .clock), compact: true)
        narrow.orderFrontRegardless()
        defer { narrow.orderOut(nil) }
        panel.toggle(root, on: narrow, at: narrow.strip)
        try expect("narrow window list") { !panel.loading && !panel.items.isEmpty }
        query("周末路线")
        try expect("narrow search") { !panel.loading && panel.items.count == 1 }
        try click(0)
        key(49, " ")
        try expect("narrow preview") { preview() != nil && narrowArea.contains(panel.frame) && search.isHidden }
        try shot("narrow")
        key(53)
        guard preview() == nil && !search.isHidden && panel.isVisible else { throw Failure("return from narrow preview") }
        panel.dismiss()
        launcher.toggle(root)
        guard store.string(forKey: Launcher.folderSortKey(root)) == nil else { throw Failure("stale unpinned sort") }
        print("PASS sorting, directory changes, double click, Return, folder switching, cancellation and close")
    }
}
