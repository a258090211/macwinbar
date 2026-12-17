import AppKit
import UniformTypeIdentifiers

private final class CommandItem: NSMenuItem {
    let handler: () -> Void
    init(_ title: String, _ handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func run() { handler() }
}

extension NSMenu {
    @discardableResult
    func command(_ title: String, symbol: String? = nil, icon: NSImage? = nil,
                 _ handler: @escaping () -> Void) -> NSMenuItem {
        let item = CommandItem(title, handler)
        if let icon, let small = icon.copy() as? NSImage {
            small.size = NSSize(width: 18, height: 18)
            item.image = small
        } else if let symbol {
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        }
        addItem(item)
        return item
    }

    func header(_ title: String) {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        addItem(item)
    }

    func above(_ button: NSView) {
        guard let window = button.window else { return }
        let rect = window.convertToScreen(button.convert(button.bounds, to: nil))
        let x = button is TaskbarView ? NSEvent.mouseLocation.x : rect.minX
        popUp(positioning: nil, at: CGPoint(x: x, y: rect.maxY + 10 + size.height), in: nil)
    }
}

final class Launcher {
    private let defaults: UserDefaults
    private let key = "pinnedApplications"
    private let workspace = NSWorkspace.shared
    private let icons = NSCache<NSURL, NSImage>()
    private(set) var pinned: [URL]
    private(set) var drawer: [URL]
    var changed: () -> Void = {}

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        drawer = (defaults.stringArray(forKey: "drawerApps") ?? []).map { URL(fileURLWithPath: $0) }
            .filter { $0.pathExtension.lowercased() == "app" && FileManager.default.fileExists(atPath: $0.path) }
        icons.countLimit = 96
        if let stored = defaults.stringArray(forKey: key) {
            pinned = stored.map { URL(fileURLWithPath: $0) }
        } else {
            let finder = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.finder")
            let browser = NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://example.com")!)
            pinned = [finder, browser].compactMap { $0 }
        }
        pinned = pinned.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    func icon(_ url: URL) -> NSImage {
        if let existing = icons.object(forKey: url as NSURL) { return existing }
        let image = workspace.icon(forFile: url.path)
        icons.setObject(image, forKey: url as NSURL)
        return image
    }

    func name(_ url: URL) -> String {
        let label = FileManager.default.displayName(atPath: url.path)
        return label.hasSuffix(".app") ? String(label.dropLast(4)) : label
    }

    func open(_ url: URL) {
        guard Self.isApplication(url) else {
            if !workspace.open(url) { NSSound.beep() }
            return
        }
        workspace.openApplication(at: url, configuration: .init()) { _, error in
            if error != nil { DispatchQueue.main.async { NSSound.beep() } }
        }
    }

    static func isApplication(_ url: URL) -> Bool { url.pathExtension.lowercased() == "app" }

    var visiblePins: [URL] { pinned.filter { !inDrawer($0) } }
    func inDrawer(_ url: URL) -> Bool { drawer.contains { $0.path == url.path } }

    func store(_ url: URL, inDrawer hide: Bool) {
        guard Self.isApplication(url), hide != inDrawer(url) else { return }
        if hide { drawer.append(url) } else { drawer.removeAll { $0.path == url.path } }
        defaults.set(drawer.map(\.path), forKey: "drawerApps")
        changed()
    }

    func isPinned(_ url: URL) -> Bool { pinned.contains { $0.path == url.path } }

    func toggle(_ url: URL) {
        if isPinned(url) { pinned.removeAll { $0.path == url.path } }
        else {
            if inDrawer(url) { store(url, inDrawer: false) }
            pinned.append(url)
        }
        defaults.set(pinned.map(\.path), forKey: key)
        changed()
    }

    func choosePin(folder: Bool = false, inDrawer: Bool = false) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = folder
        panel.canChooseFiles = !folder
        if !folder { panel.allowedContentTypes = [.applicationBundle] }
        panel.directoryURL = folder ? FileManager.default.homeDirectoryForCurrentUser : URL(fileURLWithPath: "/Applications")
        panel.prompt = inDrawer ? "收纳到抽屉" : "固定到任务栏"
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        store(url, inDrawer: inDrawer)
        if !inDrawer && !isPinned(url) { toggle(url) }
    }

    func accept(_ url: URL, inDrawer: Bool) -> Bool {
        guard url.isFileURL, let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey]),
              values.isDirectory == true, Self.isApplication(url) || (!inDrawer && values.isPackage != true),
              url.standardizedFileURL != Bundle.main.bundleURL.standardizedFileURL else { return false }
        store(url, inDrawer: inDrawer)
        if !inDrawer && !isPinned(url) { toggle(url) }
        return true
    }

    func folderMenu(_ url: URL) -> NSMenu {
        let menu = NSMenu()
        menu.command("在访达中打开「" + name(url) + "」", symbol: "folder") { [weak self] in self?.open(url) }
        if let iterator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil,
                  options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants]) {
            var items: [URL] = []
            while items.count <= 16, let entry = iterator.nextObject() as? URL { items.append(entry) }
            menu.addItem(.separator())
            if items.isEmpty { menu.header("文件夹为空") }
            for file in items.prefix(16).sorted(by: { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }) {
                menu.command(String(name(file).prefix(48)), icon: icon(file)) { [weak self] in self?.open(file) }
            }
            if items.count > 16 {
                menu.command("查看全部…", symbol: "ellipsis") { [weak self] in self?.open(url) }
            }
        }
        return menu
    }

    func move(_ source: URL, to target: URL, after: Bool) {
        guard source != target, let old = pinned.firstIndex(of: source), let new = pinned.firstIndex(of: target) else { return }
        pinned.remove(at: old)
        pinned.insert(source, at: new - (old < new ? 1 : 0) + (after ? 1 : 0))
        defaults.set(pinned.map(\.path), forKey: key)
        changed()
    }

    struct Entry: Equatable {
        let url: URL
        let name: String
        let running: Bool

        func matches(_ query: String) -> Bool {
            query.isEmpty || name.localizedStandardContains(query) ||
                url.deletingPathExtension().lastPathComponent.localizedStandardContains(query)
        }
    }

    func applications(running: [NSRunningApplication]) -> [Entry] {
        let opened = Set(running.compactMap { $0.bundleURL?.path })
        var seen = Set<String>()
        var results: [Entry] = []
        func append(_ url: URL) {
            guard url.pathExtension.lowercased() == "app", url.path != Bundle.main.bundlePath,
                  seen.insert(url.path).inserted else { return }
            results.append(Entry(url: url, name: name(url), running: opened.contains(url.path)))
        }
        pinned.forEach(append)
        let pinnedCount = results.count
        for path in ["/Applications", "/System/Applications", "/System/Applications/Utilities",
                     "/Applications/Utilities", NSHomeDirectory() + "/Applications"] {
            let urls = (try? FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: path),
                            includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
            urls.forEach(append)
        }
        running.compactMap(\.bundleURL).forEach(append)
        return results.prefix(pinnedCount) + results.dropFirst(pinnedCount).sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }
}
