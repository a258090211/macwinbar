import AppKit
import QuickLookUI

private final class FolderButton: NSButton {
    var hovered = false {
        didSet {
            guard oldValue != hovered else { return }
            updateTint()
            needsDisplay = true
        }
    }
    private var tracking: NSTrackingArea?

    override var title: String {
        didSet { imagePosition = title.isEmpty ? .imageOnly : .imageLeading }
    }

    override var isEnabled: Bool {
        didSet {
            if !isEnabled { hovered = false }
            updateTint()
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        if isEnabled { hovered = true }
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
    }

    override func viewDidHide() {
        super.viewDidHide()
        hovered = false
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { hovered = false }
    }

    override func highlight(_ flag: Bool) {
        super.highlight(flag)
        updateTint()
        needsDisplay = true
    }

    func syncHover() {
        guard isEnabled, let window, !isHidden else { hovered = false; return }
        hovered = bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
    }

    private func updateTint() {
        contentTintColor = isEnabled && (hovered || isHighlighted) ? .labelColor : .secondaryLabelColor
    }

    override func draw(_ dirtyRect: NSRect) {
        if isEnabled && (hovered || isHighlighted) {
            let alpha: CGFloat = isHighlighted
                ? (Glass.accessible ? 0.22 : 0.14)
                : (Glass.accessible ? 0.16 : 0.085)
            NSColor.labelColor.withAlphaComponent(alpha).setFill()
            let insetY: CGFloat = bounds.height > 30 ? 2 : 1
            NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: insetY), xRadius: 8, yRadius: 8).fill()
        }
        super.draw(dirtyRect)
    }
}

final class FolderRow: NSTableRowView {
    var hovered = false {
        didSet { if oldValue != hovered { needsDisplay = true } }
    }
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }

    private func fill(_ color: NSColor) {
        color.setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 1), xRadius: 9, yRadius: 9).fill()
    }

    override func drawBackground(in dirtyRect: NSRect) {
        super.drawBackground(in: dirtyRect)
        if hovered && !isSelected {
            fill(NSColor.labelColor.withAlphaComponent(Glass.accessible ? 0.16 : 0.085))
        }
    }

    override func drawSelection(in dirtyRect: NSRect) {
        let opacity: CGFloat = Glass.accessible ? 0.28 : 0.19
        fill(NSColor.controlAccentColor.withAlphaComponent(opacity + (hovered ? 0.08 : 0)))
    }
}

private final class FolderCell: NSTableCellView {
    static let reuse = NSUserInterfaceItemIdentifier("folder-item")
    private let icon = NSImageView()
    private let filename = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    private let timestamp = NSTextField(labelWithString: "")
    private let next = NSImageView()
    private static let dates: DateFormatter = {
        let date = DateFormatter()
        date.doesRelativeDateFormatting = true
        date.dateStyle = .short
        date.timeStyle = .short
        return date
    }()

    init() {
        super.init(frame: .zero)
        identifier = Self.reuse
        filename.font = .systemFont(ofSize: 13, weight: .medium)
        filename.lineBreakMode = .byTruncatingMiddle
        for label in [detail, timestamp] {
            label.textColor = .secondaryLabelColor
            label.font = .systemFont(ofSize: 11)
            label.lineBreakMode = .byTruncatingMiddle
        }
        timestamp.alignment = .right
        next.image = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 10, weight: .semibold))
        next.contentTintColor = .tertiaryLabelColor
        for view in [icon, filename, detail, timestamp, next] as [NSView] { addSubview(view) }
        imageView = icon
        textField = filename
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    func configure(_ entry: FolderEntry, image: NSImage, sort: FolderSort) {
        icon.image = image
        filename.stringValue = entry.name
        let info = entry.bytes.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) }
            ?? (entry.isFolder ? "文件夹" : "项目")
        detail.stringValue = entry.parent.isEmpty ? info : entry.parent + "  ·  " + info
        let date = sort == .created ? entry.created : entry.modified
        timestamp.stringValue = date.map(Self.dates.string) ?? ""
        next.isHidden = !entry.isFolder
        toolTip = entry.url.path
        setAccessibilityLabel([entry.name, detail.stringValue, timestamp.stringValue].joined(separator: "，"))
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let width = bounds.width
        icon.frame = CGRect(x: 10, y: 7, width: 32, height: 32)
        next.frame = CGRect(x: width - 23, y: 15, width: 12, height: 16)
        timestamp.isHidden = width < 348
        let dateWidth = timestamp.isHidden ? 0 : min(155, ceil(timestamp.attributedStringValue.size().width) + 10)
        timestamp.frame = CGRect(x: width - 31 - dateWidth, y: 15, width: dateWidth, height: 16)
        filename.frame = CGRect(x: 50, y: 5, width: max(1, timestamp.frame.minX - 59), height: 18)
        detail.frame = CGRect(x: 50, y: 24, width: filename.frame.width, height: 16)
    }
}

private final class FolderTable: NSTableView {
    var options: ((Int) -> NSMenu?)?
    private var pointer: NSPoint?
    private weak var hotRow: FolderRow?

    // Keep the point in window coordinates so scrolling can move a different
    // row under a stationary pointer without changing the selection.
    func trackPointer(_ point: NSPoint?) {
        pointer = point
        refreshHover()
    }

    @objc func clipDidScroll(_ notification: Notification) { refreshHover() }

    private func refreshHover() {
        var next: FolderRow?
        if let pointer, !isHiddenOrHasHiddenAncestor {
            let local = convert(pointer, from: nil)
            if visibleRect.contains(local) {
                let index = row(at: local)
                if index >= 0 { next = rowView(atRow: index, makeIfNecessary: false) as? FolderRow }
            }
        }
        guard hotRow !== next else { return }
        hotRow?.hovered = false
        hotRow = next
        next?.hovered = true
    }

    override func mouseEntered(with event: NSEvent) { trackPointer(event.locationInWindow) }
    override func mouseExited(with event: NSEvent) { trackPointer(nil) }

    override func layout() {
        super.layout()
        // Visible row views may be created after the clip view scrolled.
        if pointer != nil { refreshHover() }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let index = row(at: convert(event.locationInWindow, from: nil))
        guard index >= 0 else { return nil }
        selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        return options?(index)
    }
}

/// Browse a pinned directory without activating WindowBar or changing the
/// foreground document. The listing and any Quick Look view live only here.
final class FolderPanel: NSPanel, NSTableViewDelegate, NSTableViewDataSource, NSSearchFieldDelegate, NSMenuDelegate {
    private struct Location {
        let directory: URL
        var query = ""
        var recursive = false
        var selected: URL?
        var offset: CGFloat = 0
    }

    private weak var host: TaskbarPanel?
    private weak var anchor: NSView?
    private let launcher: Launcher
    private let defaults: UserDefaults
    private let surface = GlassSurface(radius: 19, flipped: true)
    private let back = FolderButton()
    private let emblem = NSImageView()
    private let heading = NSTextField(labelWithString: "")
    private let order = FolderButton()
    private let search = NSSearchField()
    private let scope = NSButton(checkboxWithTitle: "含子文件夹", target: nil, action: nil)
    private let scroll = NSScrollView()
    private let table = FolderTable()
    private let message = NSTextField(wrappingLabelWithString: "")
    private let status = NSTextField(labelWithString: "")
    private let finder = FolderButton()
    private let preview = FolderButton()
    private let separator = NSBox()
    private let previewTitle = NSTextField(labelWithString: "")
    private let closePreview = FolderButton()
    private var quickLook: QLPreviewView?
    private var history = [Location]()
    private var snapshot: (contents: FolderContents, sort: FolderSort)?
    private var load: Task<Void, Never>?
    private var loadID = UUID()
    private var showingBatch = false
    private var canUseRows: Bool { !loading || showingBatch }
    private var monitor: DispatchSourceFileSystemObject?
    private var refresh: DispatchWorkItem?
    private var contextOpen = false
    private var dragging = false
    private var clickedFile: URL?
    private var lastQuery = ""
    private var sort: FolderSort = .name
    private(set) var root: URL?
    private(set) var directory: URL?
    private(set) var items = [FolderEntry]()
    private(set) var loading = false
    var open: ((URL) -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init(launcher: Launcher, defaults: UserDefaults = .standard) {
        self.launcher = launcher
        self.defaults = defaults
        super.init(contentRect: CGRect(x: 0, y: 0, width: 460, height: 546),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        title = "固定文件夹"
        acceptsMouseMovedEvents = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isOpaque = false
        isMovable = false
        backgroundColor = .clear
        animationBehavior = .none
        level = .init(rawValue: NSWindow.Level.floating.rawValue + 1)
        collectionBehavior = [.transient, .ignoresCycle, .moveToActiveSpace, .fullScreenNone]
        surface.frame = CGRect(origin: .zero, size: frame.size)
        contentView = Glass.wrap(surface, radius: 19)
        heading.font = .systemFont(ofSize: 15, weight: .semibold)
        heading.lineBreakMode = .byTruncatingMiddle
        search.font = .systemFont(ofSize: 13)
        search.placeholderString = "搜索文件和文件夹"
        search.setAccessibilityLabel("搜索文件和文件夹")
        search.sendsSearchStringImmediately = true
        search.target = self
        search.action = #selector(searchChanged)
        search.delegate = self
        search.focusRingType = .none
        search.controlSize = .large
        scope.target = self
        scope.action = #selector(scopeChanged)
        scope.font = .systemFont(ofSize: 12)
        scope.refusesFirstResponder = true
        scope.toolTip = "搜索时同时查找子文件夹中的项目"
        for label in [message, status] { label.textColor = .secondaryLabelColor }
        message.alignment = .center
        status.font = .systemFont(ofSize: 12)
        status.lineBreakMode = .byTruncatingTail
        previewTitle.font = .systemFont(ofSize: 13, weight: .medium)
        previewTitle.lineBreakMode = .byTruncatingMiddle
        separator.boxType = .separator
        for view in [heading, emblem, search, scope, scroll, message, status, separator, previewTitle] as [NSView] {
            surface.addSubview(view)
        }
        control(back, "chevron.left", "返回上一级", #selector(goBack))
        control(order, "arrow.up.arrow.down", "排序方式", #selector(sortMenu))
        control(finder, "arrow.up.forward.square", "在访达中打开", #selector(openDirectory), text: "在访达中打开")
        control(preview, "eye", "空格预览", #selector(togglePreview), text: "预览")
        control(closePreview, "xmark.circle.fill", "关闭预览", #selector(togglePreview))
        let column = NSTableColumn(identifier: .init("file"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .plain
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.intercellSpacing = .zero
        table.rowHeight = 46
        table.backgroundColor = .clear
        table.focusRingType = .none
        table.allowsMultipleSelection = false
        table.target = self
        table.action = #selector(clicked)
        table.doubleAction = #selector(doubleClicked)
        table.delegate = self
        table.dataSource = self
        table.options = { [weak self] in self?.itemMenu(at: $0) }
        table.setAccessibilityLabel("文件夹内容")
        table.verticalMotionCanBeginDrag = true
        table.setDraggingSourceOperationMask(.copy, forLocal: false)
        table.setDraggingSourceOperationMask(.copy, forLocal: true)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        scroll.documentView = table
        table.addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect,
            .mouseEnteredAndExited, .mouseMoved], owner: table, userInfo: nil))
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(table, selector: #selector(FolderTable.clipDidScroll(_:)),
            name: NSView.boundsDidChangeNotification, object: scroll.contentView)
    }

    deinit {
        load?.cancel()
        monitor?.cancel()
        refresh?.cancel()
        quickLook?.previewItem = nil
        quickLook?.close()
    }

    private var actionButtons: [FolderButton] { [back, order, finder, preview, closePreview] }

    private func control(_ button: FolderButton, _ symbol: String, _ label: String, _ action: Selector, text: String = "") {
        button.target = self
        button.action = action
        button.isBordered = false
        button.showsBorderOnlyWhileMouseInside = false
        button.focusRingType = .none
        button.refusesFirstResponder = true
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .medium))
        button.imagePosition = text.isEmpty ? .imageOnly : .imageLeading
        button.imageHugsTitle = true
        button.title = text
        button.font = .systemFont(ofSize: 12, weight: .medium)
        button.contentTintColor = .secondaryLabelColor
        button.setAccessibilityLabel(label)
        button.toolTip = label
        surface.addSubview(button)
    }

    func toggle(_ url: URL, on panel: TaskbarPanel, at button: NSView) {
        if isVisible && root?.path == url.path && host === panel { dismiss(); return }
        show(url, on: panel, at: button)
    }

    func show(_ url: URL, on panel: TaskbarPanel, at button: NSView) {
        if isVisible && root?.path == url.path && host === panel {
            anchor = button
            layoutPanel()
            makeKeyAndOrderFront(nil)
            return
        }
        dismiss()
        host = panel
        anchor = button
        root = url
        sort = FolderSort(rawValue: defaults.string(forKey: Launcher.folderSortKey(url)) ?? "") ?? .name
        panel.setLauncher(self, visible: true)
        layoutPanel()
        makeKeyAndOrderFront(nil)
        visit(Location(directory: url))
        makeFirstResponder(search)
    }

    private func layoutPanel() {
        guard let host else { return }
        let button = anchor ?? host.strip
        let screen = host.display.visible
        let y = host.frame.maxY + 9
        let height = min(132 + 9 * table.rowHeight, max(180, screen.maxY - y - 10))
        let width = min(460, screen.width - 20)
        let extra: CGFloat = quickLook == nil ? 0 : min(520, screen.width - width - 20)
        let sideBySide = extra >= 320
        let panelWidth = width + (sideBySide ? extra : 0)
        let center = host.convertToScreen(button.convert(button.bounds, to: nil)).midX
        let x = min(screen.maxX - panelWidth - 10, max(screen.minX + 10, floor(center - width / 2)))
        let rect = CGRect(x: x, y: y, width: panelWidth, height: height)
        if frame != rect { setFrame(rect, display: false); invalidateShadow() }
        surface.frame = CGRect(origin: .zero, size: rect.size)
        back.isHidden = history.isEmpty
        back.frame = CGRect(x: 8, y: 10, width: 30, height: 30)
        emblem.frame = CGRect(x: history.isEmpty ? 16 : 40, y: 12, width: 26, height: 26)
        order.frame = CGRect(x: width - 108, y: 9, width: 96, height: 32)
        let titleX = emblem.frame.maxX + 7
        heading.frame = CGRect(x: titleX, y: 14, width: max(1, order.frame.minX - titleX), height: 22)
        search.frame = CGRect(x: 16, y: 49, width: width - 136, height: 30)
        scope.frame = CGRect(x: width - 111, y: 52, width: 100, height: 24)
        scroll.frame = CGRect(x: 7, y: 88, width: width - 14, height: height - 132)
        table.frame.size.width = scroll.contentSize.width
        table.tableColumns.first?.width = scroll.contentSize.width
        message.frame = CGRect(x: 20, y: scroll.frame.midY - 22, width: width - 40, height: 44)
        separator.frame = CGRect(x: 15, y: height - 43, width: width - 30, height: 1)
        status.frame = CGRect(x: 18, y: height - 30, width: width - 211, height: 20)
        preview.frame = CGRect(x: width - 194, y: height - 37, width: 64, height: 30)
        finder.frame = CGRect(x: width - 127, y: height - 37, width: 116, height: 30)
        let compact = quickLook != nil && !sideBySide
        for view in [back, emblem, heading, order, search, scope, scroll, status, preview, finder, separator] as [NSView] {
            view.isHidden = compact || (view === back && history.isEmpty)
        }
        message.isHidden = compact || message.stringValue.isEmpty
        previewTitle.isHidden = quickLook == nil
        closePreview.isHidden = quickLook == nil
        if let quickLook {
            let start = sideBySide ? width : 0
            previewTitle.frame = CGRect(x: start + 14, y: 15, width: panelWidth - start - 68, height: 20)
            closePreview.frame = CGRect(x: panelWidth - 43, y: 10, width: 30, height: 30)
            quickLook.frame = CGRect(x: start + 8, y: 48, width: panelWidth - start - 16, height: height - 56)
        }
        if isVisible { table.trackPointer(mouseLocationOutsideOfEventStream) }
    }

    private var selection: FolderEntry? {
        items.indices.contains(table.selectedRow) ? items[table.selectedRow] : nil
    }

    private func currentLocation() -> Location? {
        guard let directory else { return nil }
        return Location(directory: directory, query: search.stringValue, recursive: scope.state == .on,
                        selected: selection?.url, offset: scroll.contentView.bounds.minY)
    }

    private func visit(_ location: Location) {
        hidePreview()
        stopWatching()
        items.removeAll()
        clickedFile = nil
        directory = location.directory
        snapshot = nil
        heading.stringValue = launcher.name(location.directory)
        heading.toolTip = location.directory.path
        emblem.image = launcher.icon(location.directory)
        scope.state = location.recursive ? .on : .off
        search.stringValue = location.query
        layoutPanel()
        read(restoring: location)
        watch(location.directory)
    }

    @objc private func goBack() {
        guard let prior = history.popLast() else { return }
        visit(prior)
        makeFirstResponder(table)
    }

    private func watch(_ url: URL) {
        let fd = Darwin.open(url.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd,
            eventMask: [.write, .rename, .delete, .revoke], queue: .main)
        source.setCancelHandler { Darwin.close(fd) }
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.directory == url else { return }
                self.refresh?.cancel()
                let action = DispatchWorkItem { [weak self] in
                    MainActor.assumeIsolated { self?.reload() }
                }
                self.refresh = action
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: action)
            }
        }
        monitor = source
        source.resume()
    }

    private func stopWatching() {
        monitor?.cancel()
        monitor = nil
        refresh?.cancel()
        refresh = nil
    }

    private func reload() {
        guard !dragging, let current = currentLocation() else { return }
        snapshot = nil
        read(restoring: current)
    }

    func controlTextDidChange(_ obj: Notification) {
        searchChanged()
    }

    @objc private func searchChanged() {
        guard directory != nil, lastQuery != search.stringValue else { return }
        hidePreview()
        read()
    }

    @objc private func scopeChanged() {
        hidePreview()
        read()
        makeFirstResponder(search)
    }

    private func read(restoring location: Location? = nil) {
        guard let directory else { return }
        load?.cancel()
        let request = UUID()
        loadID = request
        showingBatch = false
        let query = search.stringValue
        lastQuery = query
        let nested = scope.state == .on && !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let cached = snapshot
        let sort = sort
        order.title = sort.title
        order.toolTip = "按" + sort.title + "排序"
        if let cached, !nested, cached.sort == sort, cached.contents.items.count <= 1000 {
            loading = false
            display(cached.contents.matching(query), incomplete: cached.contents.incomplete, restoring: location)
            return
        }
        loading = true
        let keepCurrent = cached != nil && !nested
        if !keepCurrent && (items.isEmpty || location?.selected == nil) {
            items = []
            table.reloadData()
            preview.isEnabled = false
        }
        message.stringValue = items.isEmpty ? (nested ? "正在搜索子文件夹…" : "正在读取…") : ""
        message.isHidden = message.stringValue.isEmpty
        status.stringValue = ""
        status.toolTip = nil
        load = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                var listing: FolderContents
                if nested {
                    try await Task.sleep(nanoseconds: 220_000_000)
                    listing = try FolderContents.read(directory, query: query, recursive: true) { [weak self] batch in
                        // A reload with a selection keeps its current rows until the final sort.
                        guard location?.selected == nil else { return }
                        DispatchQueue.main.async { [weak self] in
                            self?.appendMatches(batch, request: request)
                        }
                    }
                } else {
                    listing = try cached?.contents ?? FolderContents.read(directory)
                }
                try Task.checkCancellation()
                if nested || cached?.sort != sort {
                    try listing.items.sort {
                        try Task.checkCancellation()
                        return sort.precedes($0, $1)
                    }
                }
                let matches = nested ? listing.items : listing.matching(query)
                try Task.checkCancellation()
                await self?.display(matches, snapshot: nested ? nil : listing,
                                    incomplete: listing.incomplete, restoring: location)
            } catch {
                guard !Task.isCancelled else { return }
                await self?.display([], error: FolderContents.failureMessage(error))
            }
        }
    }

    private func appendMatches(_ batch: [FolderEntry], request: UUID) {
        // A cancelled scan may already have queued a delivery on the main thread.
        guard loading, loadID == request else { return }
        showingBatch = true
        items.append(contentsOf: batch)
        table.noteNumberOfRowsChanged()
        message.stringValue = ""
        message.isHidden = true
        status.stringValue = "搜索中 · 已找到 \(items.count) 项"
        status.toolTip = status.stringValue
        if !dragging { table.trackPointer(mouseLocationOutsideOfEventStream) }
    }

    private func display(_ result: [FolderEntry], snapshot: FolderContents? = nil, incomplete: Bool = false,
                         restoring location: Location? = nil, error: String? = nil) {
        guard !Task.isCancelled, directory != nil else { return }
        let batchSelection = showingBatch ? selection?.url : nil
        let offset = showingBatch ? scroll.contentView.bounds.minY : (location?.offset ?? 0)
        showingBatch = false
        if let snapshot { self.snapshot = (snapshot, sort) }
        items = result
        table.reloadData()
        let hasQuery = !lastQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if let url = batchSelection ?? location?.selected, let index = items.firstIndex(where: { $0.url == url }) {
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        } else if !items.isEmpty, hasQuery {
            table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        } else { table.deselectAll(nil) }
        table.scroll(CGPoint(x: 0, y: min(offset, max(0, table.bounds.height - scroll.contentSize.height))))
        if batchSelection != nil && table.selectedRow >= 0 { table.scrollRowToVisible(table.selectedRow) }
        let empty = hasQuery ? "没有找到匹配的项目" : "文件夹为空"
        message.stringValue = error ?? (items.isEmpty ? empty : "")
        message.isHidden = message.stringValue.isEmpty
        status.stringValue = error == nil ? "\(items.count) 项" + (incomplete ? " · 部分内容无法读取" : "") : "⌘R  重试"
        status.toolTip = status.stringValue
        loading = false
        updateSelection()
        table.trackPointer(mouseLocationOutsideOfEventStream)
    }

    @objc private func sortMenu() {
        let menu = NSMenu()
        for method in FolderSort.allCases {
            let label = method.title + (method == .name ? "（文件夹优先）" : "（最新在前）")
            let item = menu.command(label) { [weak self] in self?.applySort(method) }
            item.state = method == sort ? .on : .off
        }
        menu.addItem(.separator())
        menu.command("刷新", symbol: "arrow.clockwise") { [weak self] in self?.reload() }
        menu.delegate = self
        menu.popUp(positioning: nil, at: CGPoint(x: 0, y: order.bounds.maxY), in: order)
    }

    func menuWillOpen(_ menu: NSMenu) { contextOpen = true }
    func menuDidClose(_ menu: NSMenu) {
        contextOpen = false
        if isVisible {
            makeKey()
            actionButtons.forEach { $0.syncHover() }
        }
    }

    func applySort(_ method: FolderSort) {
        guard let root, method != sort else { return }
        sort = method
        defaults.set(method.rawValue, forKey: Launcher.folderSortKey(root))
        hidePreview()
        read()
    }

    // Only visible rows acquire an icon. NSTableView recycles their views.
    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard items.indices.contains(row) else { return nil }
        let cell = tableView.makeView(withIdentifier: FolderCell.reuse, owner: self) as? FolderCell ?? FolderCell()
        let entry = items[row]
        cell.configure(entry, image: launcher.fileIcon(entry.url), sort: sort)
        return cell
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let id = NSUserInterfaceItemIdentifier("folder-row")
        let view = tableView.makeView(withIdentifier: id, owner: self) as? FolderRow ?? FolderRow()
        view.identifier = id
        return view
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        if canUseRows { updateSelection() }
    }

    private func updateSelection() {
        preview.isEnabled = selection != nil
        guard let quickLook else { return }
        guard let entry = selection else { hidePreview(); return }
        previewTitle.stringValue = entry.name
        if quickLook.previewItem?.previewItemURL != entry.url {
            quickLook.previewItem = entry.url as NSURL
        }
    }

    @objc private func clicked() {
        guard canUseRows, let entry = selection else { return }
        clickedFile = entry.isFolder ? nil : entry.url
        if entry.isFolder { activate(entry) }
        else { makeFirstResponder(table) }
    }

    @objc private func doubleClicked() {
        // A first click on a folder may already have replaced the entire list.
        guard canUseRows, let entry = selection, clickedFile == entry.url else { return }
        activate(entry)
    }

    private func activate(_ entry: FolderEntry) {
        if entry.isFolder, let current = currentLocation() {
            history.append(current)
            visit(Location(directory: entry.url, recursive: current.recursive))
            makeFirstResponder(search)
        } else {
            launch(entry.url)
        }
    }

    private func launch(_ url: URL) {
        dismiss()
        if let open { open(url) } else { launcher.open(url) }
    }

    @objc private func openDirectory() {
        if let directory { launch(directory) }
    }

    private func itemMenu(at index: Int) -> NSMenu? {
        guard canUseRows, items.indices.contains(index) else { return nil }
        let entry = items[index]
        let menu = NSMenu()
        menu.delegate = self
        menu.command(entry.isFolder ? "进入文件夹" : "打开", symbol: "arrow.up.forward") { [weak self] in
            self?.activate(entry)
        }
        let previewing = quickLook != nil
        menu.command(previewing ? "关闭预览" : "快速预览", symbol: previewing ? "eye.slash" : "eye") { [weak self] in
            self?.togglePreview()
        }
        menu.command("在访达中显示", symbol: "folder") { [weak self] in
            self?.dismiss()
            NSWorkspace.shared.activateFileViewerSelecting([entry.url])
        }
        menu.command("复制路径", symbol: "doc.on.doc") {
            let board = NSPasteboard.general
            board.clearContents()
            board.setString(entry.url.path, forType: .string)
        }
        if entry.isFolder && !launcher.isPinned(entry.url) {
            menu.addItem(.separator())
            menu.command("固定到任务栏", symbol: "pin") { [weak self] in
                _ = self?.launcher.accept(entry.url, inDrawer: false)
            }
        }
        return menu
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard canUseRows, items.indices.contains(row) else { return nil }
        return items[row].url as NSURL
    }

    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession,
                   willBeginAt screenPoint: NSPoint, forRowIndexes rowIndexes: IndexSet) {
        dragging = true
        table.trackPointer(nil)
        session.animatesToStartingPositionsOnCancelOrFail = true
    }

    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession,
                   endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        dragging = false
        if !operation.isEmpty { dismiss() }
        else if isVisible { makeKey(); reload() }
    }

    @objc private func togglePreview() {
        if quickLook != nil { hidePreview(); return }
        guard canUseRows, selection != nil, let view = QLPreviewView(frame: .zero, style: .normal) else { return }
        view.shouldCloseWithWindow = false
        view.autostarts = false
        Glass.clip(view, radius: 12)
        quickLook = view
        surface.addSubview(view)
        layoutPanel()
        makeFirstResponder(table)
        updateSelection()
    }

    private func hidePreview() {
        guard let view = quickLook else { return }
        quickLook = nil
        view.previewItem = nil
        view.close()
        view.removeFromSuperview()
        previewTitle.stringValue = ""
        layoutPanel()
    }

    private func select(_ delta: Int) {
        guard !items.isEmpty, canUseRows else { return }
        let fromSearch = search.currentEditor() != nil
        let index = fromSearch || table.selectedRow < 0 ? 0 : min(items.count - 1, max(0, table.selectedRow + delta))
        makeFirstResponder(table)
        table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        table.scrollRowToVisible(index)
    }

    override func sendEvent(_ event: NSEvent) {
        // Cell subviews and the search field editor can receive mouseMoved
        // instead of the table. Track the whole row before dispatching it.
        if event.type == .mouseMoved, !dragging { table.trackPointer(event.locationInWindow) }
        if event.type == .keyDown, (search.currentEditor() as? NSTextView)?.hasMarkedText() != true {
            let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
            if modifiers == .command {
                // The accessory app has no main Edit menu to forward these actions.
                if let editor = search.currentEditor() as? NSTextView {
                    switch event.charactersIgnoringModifiers?.lowercased() {
                    case "a": editor.selectAll(nil); return
                    case "c": editor.copy(nil); return
                    case "x": editor.cut(nil); return
                    case "v": editor.pasteAsPlainText(nil); return
                    case "z": editor.undoManager?.undo(); return
                    default: break
                    }
                }
                switch event.keyCode {
                case 3: makeFirstResponder(search); search.selectText(nil); return  // ⌘F
                case 15: reload(); return                                           // ⌘R
                case 126, 33: goBack(); return                                     // ⌘↑ / ⌘[
                default: break
                }
            } else if modifiers.isEmpty {
                switch event.keyCode {
                case 53: cancelOperation(nil); return
                case 125: select(1); return
                case 126: select(-1); return
                case 36, 76:
                    if canUseRows, let entry = selection ?? (loading ? nil : items.first) { activate(entry) }
                    return
                case 49 where search.currentEditor() == nil: togglePreview(); return
                case 51 where search.currentEditor() == nil: goBack(); return
                default: break
                }
            }
        }
        super.sendEvent(event)
    }

    override func cancelOperation(_ sender: Any?) {
        if quickLook != nil { hidePreview(); makeFirstResponder(table) }
        else if !search.stringValue.isEmpty {
            search.stringValue = ""
            read()
            makeFirstResponder(search)
        } else { dismiss() }
    }

    override func resignKey() {
        super.resignKey()
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.isKeyWindow, !self.contextOpen, !self.dragging else { return }
                self.dismiss()
            }
        }
    }

    func dismiss() {
        guard host != nil || isVisible else { return }
        load?.cancel()
        load = nil
        loading = false
        showingBatch = false
        stopWatching()
        hidePreview()
        host?.setLauncher(self, visible: false)
        host = nil
        anchor = nil
        root = nil
        directory = nil
        if isVisible { orderOut(nil) }
        actionButtons.forEach { $0.hovered = false }
        table.trackPointer(nil)
        history.removeAll()
        clickedFile = nil
        snapshot = nil
        items.removeAll()
        table.reloadData()
        heading.stringValue = ""
        heading.toolTip = nil
        search.stringValue = ""
        lastQuery = ""
        emblem.image = nil
    }
}
