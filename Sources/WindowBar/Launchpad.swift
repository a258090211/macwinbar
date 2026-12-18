import AppKit

final class Launchpad: NSPanel, NSSearchFieldDelegate {
    private typealias Entry = Launcher.Entry
    private let launcher: Launcher
    private let field = NSSearchField()
    private let surface = LaunchSurface()
    private let grid = FlippedView()
    private let shelf = FlippedView()
    private let hint = NSTextField(labelWithString: "⌘ F")
    private let commonTitle = NSTextField(labelWithString: "常用")
    private let appsTitle = NSTextField(labelWithString: "应用")
    private let emptyShelf = NSTextField(labelWithString: "将应用拖到这里，添加到常用")
    private let empty = NSTextField(labelWithString: "没有找到应用")
    private let shortcuts = NSTextField(labelWithString: "← →  选择       ↩  打开       esc  返回")
    private let options = NSButton()
    private let previousPage = NSButton()
    private let nextPage = NSButton()
    private let marker = NSView()
    private var tiles: [AppTile] = []
    private var favorites: [AppTile] = []
    private var dots: [PageDot] = []
    private var all: [Entry] = []
    private var sections = LaunchLibrary.Sections(favorites: [], apps: [])
    private var results: [Entry] = []
    private var visibleEntries: [Entry] = []
    private var columns = LaunchLibrary.maxFavorites
    private var rows = 4
    private let cell = CGSize(width: 92, height: 88)
    private var page = 0
    private var browsingPage = 0
    private var displayedQuery = ""
    private var selected: Int?
    private var searching: Bool { !field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var allowsShelf: Bool { rows >= 2 && launcher.library.showFavorites }
    private var showsShelf: Bool { allowsShelf && !searching }
    private var shelfCount: Int { showsShelf ? sections.favorites.count : 0 }
    private var pageSize: Int { columns * (rows - (showsShelf ? 1 : 0)) }
    private var pages: Int { max(1, (results.count + pageSize - 1) / pageSize) }
    private var gesture = PageGesture()
    private var contextOpen = false
    private var dragging: Entry?
    private var dragPoint: CGPoint = .zero
    private var edgeTimer: Timer?
    private var edgeDirection = 0
    private weak var host: TaskbarPanel?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init(launcher: Launcher) {
        self.launcher = launcher
        super.init(contentRect: CGRect(x: 0, y: 0, width: 588, height: 510),
                   styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        if #available(macOS 26, *) { hasShadow = false } else { hasShadow = true }
        title = "启动台"
        level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        animationBehavior = .none
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        collectionBehavior = [.transient, .ignoresCycle, .moveToActiveSpace]
        surface.frame = CGRect(origin: .zero, size: frame.size)
        contentView = Glass.wrap(surface, radius: Glass.launchpadRadius)
        field.placeholderString = "搜索应用"
        field.setAccessibilityLabel("搜索应用")
        field.sendsSearchStringImmediately = true
        field.delegate = self
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 14)
        field.controlSize = .large
        field.bezelStyle = .roundedBezel
        hint.font = .systemFont(ofSize: 11, weight: .medium)
        hint.textColor = .secondaryLabelColor
        for label in [commonTitle, appsTitle] {
            label.font = .systemFont(ofSize: 13, weight: .semibold)
            label.textColor = .secondaryLabelColor
        }
        shortcuts.font = .systemFont(ofSize: 12)
        for label in [empty, emptyShelf, shortcuts] {
            label.alignment = .center
            label.textColor = .secondaryLabelColor
        }
        grid.wantsLayer = true
        grid.layer?.masksToBounds = true
        for view in [field, hint, grid, shelf, commonTitle, appsTitle, empty, emptyShelf, shortcuts] as [NSView] {
            surface.addSubview(view)
        }
        configure(options, "ellipsis.circle", "整理启动台", #selector(organize))
        configure(previousPage, "chevron.left", "上一页", #selector(turn(_:)))
        configure(nextPage, "chevron.right", "下一页", #selector(turn(_:)))
        marker.wantsLayer = true
        marker.layer?.cornerRadius = 1.5
        marker.isHidden = true
        surface.addSubview(marker)
        surface.registerForDraggedTypes([.fileURL])
        surface.drop = { [weak self] in self?.drop(at: $0, commit: $1) ?? false }
        surface.exit = { [weak self] in self?.clearDrop() }
    }

    private func configure(_ button: NSButton, _ symbol: String, _ label: String, _ action: Selector) {
        button.target = self
        button.action = action
        button.isBordered = false
        button.refusesFirstResponder = true
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)?
            .withSymbolConfiguration(.init(pointSize: button === options ? 16 : 11, weight: .medium))
        button.contentTintColor = .secondaryLabelColor
        button.setAccessibilityLabel(label)
        button.toolTip = label
        surface.addSubview(button)
    }

    func toggle(from panel: TaskbarPanel, button: NSView, entries: [Launcher.Entry]) {
        if isVisible { let same = host === panel; dismiss(); if same { return } }
        let area = panel.display.visible
        host = panel
        panel.setLauncher(self, visible: true)
        columns = max(1, min(LaunchLibrary.maxFavorites, Int((area.width - 60) / cell.width)))
        rows = max(1, min(4, Int((area.maxY - panel.frame.maxY - 180) / cell.height)))
        let width = CGFloat(columns) * cell.width + 36
        let height = CGFloat(rows) * cell.height + 158
        let anchor = panel.convertToScreen(button.convert(button.bounds, to: nil))
        let x = min(max(area.minX + 12, floor(anchor.midX - width / 2)), area.maxX - width - 12)
        let y = min(area.maxY - height, panel.frame.maxY + 10)
        let rect = CGRect(x: x, y: y, width: width, height: height)
        setFrame(rect, display: false)
        surface.frame = CGRect(origin: .zero, size: rect.size)
        let optionsX = width - 51
        let maxFieldRight = optionsX - 8
        let fieldWidth = min(max(1, min(max(60, width - 96), maxFieldRight - 16)), 314)
        let fieldX = min(floor((width - fieldWidth) / 2), max(16, maxFieldRight - fieldWidth))
        let box = CGRect(x: fieldX, y: 16, width: fieldWidth, height: 34)
        field.frame = box
        hint.frame = CGRect(x: box.maxX - 37, y: box.minY + 9, width: 34, height: 16)
        options.frame = CGRect(x: optionsX, y: 16, width: 32, height: 34)
        commonTitle.frame = CGRect(x: 26, y: 55, width: 110, height: 18)
        shelf.frame = CGRect(x: 18, y: 77, width: width - 36, height: cell.height)
        emptyShelf.frame = CGRect(x: 18, y: shelf.frame.midY - 10, width: width - 36, height: 20)
        empty.frame = CGRect(x: 0, y: height/2 - 10, width: width, height: 22)
        shortcuts.frame = CGRect(x: 0, y: height - 36, width: width, height: 20)
        all = entries
        field.stringValue = ""
        gesture = PageGesture()
        reloadSections()
        makeKeyAndOrderFront(nil)
        makeFirstResponder(field)
        if let storage = (field.currentEditor() as? NSTextView)?.textStorage {
            NotificationCenter.default.addObserver(self, selector: #selector(compositionChanged(_:)),
                                                   name: NSTextStorage.didProcessEditingNotification, object: storage)
        }
    }

    func dismiss() {
        NotificationCenter.default.removeObserver(self, name: NSTextStorage.didProcessEditingNotification, object: nil)
        clearDrop()
        dragging = nil
        host?.setLauncher(self, visible: false)
        host = nil
        if isVisible { orderOut(nil) }
    }

    override func resignKey() {
        super.resignKey()
        if !contextOpen && isVisible {
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, !self.isKeyWindow, !self.contextOpen, self.dragging == nil else { return }
                    self.dismiss()
                }
            }
        }
    }

    private func reloadSections() {
        sections = launcher.library.sections(all, pins: launcher.visiblePins, capacity: rows >= 2 ? columns : 0)
        filter()
    }

    func controlTextDidChange(_ obj: Notification) { filter() }

    // NSSearchField may withhold its delegate callback until an IME commits.
    // Wait until text storage finishes editing, then read without changing it.
    @objc private func compositionChanged(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.isVisible, self.displayedQuery != self.field.stringValue else { return }
                self.filter()
            }
        }
    }

    private func filter() {
        displayedQuery = field.stringValue
        results = searching ? launcher.library.search(all, query: field.stringValue) : sections.apps
        selected = searching && !results.isEmpty ? 0 : nil
        page = searching ? 0 : min(browsingPage, pages - 1)
        shelf.isHidden = !showsShelf
        commonTitle.isHidden = !showsShelf
        emptyShelf.isHidden = !showsShelf || shelfCount > 0
        hint.isHidden = !field.stringValue.isEmpty || field.frame.width < 180
        surface.divider = showsShelf ? 174 : nil
        let singleRow = searching && results.count <= columns
        let width = surface.bounds.width
        let top: CGFloat = showsShelf ? 210 : singleRow ? floor((surface.bounds.height - cell.height) * 0.43) : 86
        appsTitle.stringValue = searching ? "搜索结果  \(results.count)" : "应用"
        appsTitle.isHidden = searching && results.isEmpty
        appsTitle.alignment = singleRow ? .center : .left
        appsTitle.frame = CGRect(x: 26, y: top - 27, width: width - 52, height: 18)
        let gridWidth = singleRow ? cell.width * CGFloat(results.count) : width - 36
        grid.frame = CGRect(x: (width - gridWidth)/2, y: top, width: gridWidth,
                            height: singleRow ? cell.height : cell.height * CGFloat(pageSize / columns))
        shortcuts.isHidden = !searching || pages > 1
        shortcuts.stringValue = results.isEmpty ? "试试应用名称、拼音或首字母" : "← →  选择       ↩  打开       esc  返回"
        drawPage()
    }

    private func launch(_ entry: Entry) {
        launcher.library.recordLaunch(entry.url)
        dismiss()
        launcher.open(entry.url)
    }

    private func present(_ menu: NSMenu, at view: NSView) {
        contextOpen = true
        menu.popUp(positioning: nil, at: CGPoint(x: view.bounds.midX, y: view.bounds.midY), in: view)
        contextOpen = false
        if isVisible { makeKey(); makeFirstResponder(field) }
    }

    @objc private func organize() {
        let menu = NSMenu()
        let shelf = menu.command("显示常用应用", symbol: "star") { [weak self] in
            self?.launcher.library.showFavorites.toggle()
            self?.browsingPage = 0
            self?.reloadSections()
        }
        shelf.state = launcher.library.showFavorites ? .on : .off
        shelf.isEnabled = rows >= 2
        menu.addItem(.separator())
        menu.command("恢复按名称排列", symbol: "textformat.abc") { [weak self] in
            self?.launcher.library.resetOrder()
            self?.browsingPage = 0
            self?.reloadSections()
        }.isEnabled = launcher.library.hasCustomOrder
        menu.command("恢复自动推荐常用应用", symbol: "arrow.counterclockwise") { [weak self] in
            self?.launcher.library.resetFavorites()
            self?.reloadSections()
        }.isEnabled = launcher.library.hasCustomFavorites
        present(menu, at: options)
    }

    private func menu(_ entry: Entry, at view: NSView) {
        let menu = NSMenu()
        if allowsShelf {
            let favorite = sections.favorites.contains(entry)
            menu.command(favorite ? "移出常用" : "加入常用", symbol: favorite ? "star.slash" : "star") { [weak self] in
                guard let self else { return }
                self.launcher.library.move(entry, in: self.sections, toFavorites: !favorite, at: 0, capacity: self.columns)
                self.reloadSections()
            }
        }
        let pinned = launcher.isPinned(entry.url) && !launcher.inDrawer(entry.url)
        menu.command(pinned ? "取消固定到任务栏" : "固定到任务栏", symbol: pinned ? "pin.slash" : "pin") {
            [weak self] in
            guard let self else { return }
            if pinned { self.launcher.toggle(entry.url) }
            else { _ = self.launcher.accept(entry.url, inDrawer: false) }
            self.reloadSections()
        }
        menu.addItem(.separator())
        menu.command("在访达中显示", symbol: "folder") { [weak self] in
            self?.dismiss()
            NSWorkspace.shared.activateFileViewerSelecting([entry.url])
        }
        present(menu, at: view)
    }

    private func drawPage() {
        let slice = Array(results.dropFirst(page * pageSize).prefix(pageSize))
        visibleEntries = Array(sections.favorites.prefix(shelfCount)) + slice
        func fill(_ buttons: inout [AppTile], parent: NSView, entries: [Entry], offset: Int) {
            while buttons.count < entries.count {
                let tile = AppTile()
                parent.addSubview(tile)
                buttons.append(tile)
            }
            for (index, tile) in buttons.enumerated() {
                let hidden = index >= entries.count
                if tile.isHidden != hidden { tile.isHidden = hidden }
                guard !hidden else { continue }
                let entry = entries[index]
                let targetFrame = CGRect(x: CGFloat(index % columns) * cell.width, y: CGFloat(index / columns) * cell.height,
                                         width: cell.width, height: cell.height)
                if tile.entry != entry {
                    tile.title = entry.name
                    tile.image = launcher.icon(entry.url)
                    tile.toolTip = entry.name
                    tile.entry = entry
                    tile.hovered = false
                    tile.setAccessibilityLabel(entry.name)
                    tile.setAccessibilityIdentifier((parent === shelf ? "favorite:" : "app:") + entry.url.lastPathComponent)
                    tile.launch = { [weak self] in self?.launch(entry) }
                    tile.context = { [weak self] in self?.menu(entry, at: $0) }
                    tile.beginDrag = { [weak self, weak tile] in self?.dragging = entry; tile?.dim = true }
                    tile.endDrag = { [weak self] operation in
                        guard let self else { return }
                        self.dragging = nil
                        self.clearDrop()
                        if operation.contains(.copy) { self.dismiss() }
                        else { self.drawPage(); if self.isVisible { self.makeKey() } }
                    }
                } else if tile.frame != targetFrame {
                    tile.hovered = false
                }
                if tile.frame != targetFrame { tile.frame = targetFrame }
                tile.selected = index + offset == selected
                tile.dim = entry == dragging
            }
        }
        fill(&favorites, parent: shelf, entries: Array(sections.favorites.prefix(shelfCount)), offset: 0)
        fill(&tiles, parent: grid, entries: slice, offset: shelfCount)
        empty.isHidden = !visibleEntries.isEmpty || !searching
        drawPager()
    }

    private func drawPager() {
        previousPage.isHidden = pages < 2
        nextPage.isHidden = pages < 2
        previousPage.isEnabled = page > 0
        nextPage.isEnabled = page + 1 < pages
        let span = pages < 2 ? 0 : min(pages, max(1, Int((surface.bounds.width - 110) / 19)))
        let first = max(0, min(page - span / 2, pages - span))
        let x = surface.bounds.midX - CGFloat(span)*9.5
        let y = surface.bounds.height - 34
        previousPage.frame = CGRect(x: x - 36, y: y, width: 29, height: 28)
        nextPage.frame = CGRect(x: x + CGFloat(span)*19 + 7, y: y, width: 29, height: 28)
        while dots.count < span {
            let dot = PageDot()
            dot.isBordered = false
            dot.refusesFirstResponder = true
            dot.target = self
            dot.action = #selector(turn(_:))
            surface.addSubview(dot)
            dots.append(dot)
        }
        for (i, dot) in dots.enumerated() {
            dot.isHidden = i >= span
            guard !dot.isHidden else { continue }
            dot.frame = CGRect(x: x + CGFloat(i)*19, y: y, width: 19, height: 28)
            dot.tag = first + i
            dot.current = dot.tag == page
            dot.setAccessibilityLabel("第 \(dot.tag + 1) 页" + (dot.current ? "，当前页" : ""))
        }
    }

    @objc private func turn(_ button: NSButton) {
        go(to: button === previousPage ? page-1 : button === nextPage ? page+1 : button.tag)
    }

    @discardableResult
    private func go(to number: Int, selecting index: Int? = nil) -> Bool {
        guard number >= 0, number < pages, number != page else { return false }
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion && dragging == nil {
            let transition = CATransition()
            transition.type = .push
            transition.subtype = number > page ? .fromRight : .fromLeft
            transition.duration = 0.15
            transition.timingFunction = CAMediaTimingFunction(name: .easeOut)
            grid.layer?.add(transition, forKey: "page")
        }
        page = number
        if !searching { browsingPage = page }
        selected = index
        drawPage()
        return true
    }

    private func clearDrop() {
        marker.isHidden = true
        edgeTimer?.invalidate()
        edgeTimer = nil
        edgeDirection = 0
    }

    private func drop(at point: CGPoint, commit: Bool) -> Bool {
        guard let dragging, !searching, point.y >= 52 else { clearDrop(); return false }
        dragPoint = point
        let toFavorites = showsShelf && point.y < 175
        let target = toFavorites ? shelf : grid
        let local = target.convert(point, from: surface)
        let edge = toFavorites ? 0 : point.x < 20 ? -1 : point.x > surface.bounds.width - 20 ? 1 : 0
        if edge != edgeDirection {
            clearDrop()
            edgeDirection = edge
            if edge != 0 {
                let timer = Timer(timeInterval: 0.55, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self, self.dragging != nil else { self?.clearDrop(); return }
                        if !self.go(to: self.page + edge) {
                            self.edgeTimer?.invalidate()
                            self.edgeTimer = nil
                            return
                        }
                        _ = self.drop(at: self.dragPoint, commit: false)
                    }
                }
                RunLoop.main.add(timer, forMode: .common)
                edgeTimer = timer
            }
        }
        let row = max(0, min(Int(local.y / cell.height), toFavorites ? 0 : pageSize / columns - 1))
        let column = max(0, min(columns, Int((local.x / cell.width).rounded())))
        let count = toFavorites ? shelfCount : visibleEntries.count - shelfCount
        let gap = min(row * columns + column, count)
        let line = min(row, gap / columns)
        let origin = target.convert(CGPoint(x: CGFloat(gap - line * columns) * cell.width,
                                            y: CGFloat(line) * cell.height), to: surface)
        marker.frame = CGRect(x: origin.x - 1.5, y: origin.y + 12, width: 3, height: cell.height - 24)
        marker.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
        marker.isHidden = false
        if commit {
            clearDrop()
            launcher.library.move(dragging, in: sections, toFavorites: toFavorites,
                                  at: (toFavorites ? 0 : page * pageSize) + gap, capacity: columns)
            reloadSections()
        }
        return true
    }

    override func scrollWheel(with event: NSEvent) {
        let d = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) ? event.scrollingDeltaX : event.scrollingDeltaY
        let step = gesture.step(delta: d, time: event.timestamp, phased: !event.phase.isEmpty,
                                began: event.phase.contains(.began), momentum: !event.momentumPhase.isEmpty)
        if step != 0 { go(to: page + step) }
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .scrollWheel { scrollWheel(with: event); return }
        if event.type == .keyDown, (field.currentEditor() as? NSTextView)?.hasMarkedText() != true {
            if event.keyCode == 53 { cancelOperation(nil); return }
            let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
            if modifiers == .command {
                switch event.charactersIgnoringModifiers?.lowercased() {
                case "f":
                    makeFirstResponder(field)
                    field.selectText(nil)
                    return
                case "z":
                    if let editor = field.currentEditor() as? NSTextView {
                        editor.undoManager?.undo()
                        return
                    }
                default: break
                }
            }
            if event.keyCode == 116 || event.keyCode == 121 {
                go(to: page + (event.keyCode == 116 ? -1 : 1))
                return
            }
        }
        super.sendEvent(event)
    }

    override func cancelOperation(_ sender: Any?) {
        if !field.stringValue.isEmpty {
            field.stringValue = ""
            filter()
            makeFirstResponder(field)
        } else { dismiss() }
    }

    private func moveSelection(_ delta: Int) {
        guard !visibleEntries.isEmpty else { return }
        let start = selected ?? 0
        var next = selected == nil ? 0 : start + delta
        // A partially filled favorites row still occupies a whole visual row.
        if delta == columns && selected != nil && start < shelfCount {
            next = shelfCount + start
        } else if delta == -columns && start >= shelfCount && start < shelfCount + columns && shelfCount > 0 {
            next = min(shelfCount - 1, start - shelfCount)
        }
        if next >= visibleEntries.count, page + 1 < pages {
            let count = min(pageSize, results.count - (page + 1) * pageSize)
            go(to: page + 1, selecting: shelfCount + min(count - 1, next - visibleEntries.count))
        } else if next < 0 && page > 0 {
            go(to: page - 1, selecting: max(shelfCount, shelfCount + pageSize + next))
        } else {
            selected = min(visibleEntries.count - 1, max(0, next))
            for (i, tile) in (favorites.prefix(shelfCount) + tiles.prefix(visibleEntries.count - shelfCount)).enumerated() {
                tile.selected = i == selected
            }
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        guard !textView.hasMarkedText() else { return false }
        switch command {
        case #selector(NSResponder.cancelOperation(_:)): cancelOperation(nil)
        case #selector(NSResponder.insertNewline(_:)):
            if visibleEntries.indices.contains(selected ?? 0) { launch(visibleEntries[selected ?? 0]) }
        case #selector(NSResponder.moveDown(_:)): moveSelection(columns)
        case #selector(NSResponder.moveUp(_:)): moveSelection(-columns)
        case #selector(NSResponder.moveLeft(_:)): moveSelection(-1)
        case #selector(NSResponder.moveRight(_:)): moveSelection(1)
        default: return false
        }
        return true
    }
}
