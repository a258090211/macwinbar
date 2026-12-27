import AppKit
import Carbon
import Combine

struct InputSourceItem: Identifiable, Equatable {
    let id: String
    let name: String
    let shortBadge: String
    let isSelected: Bool
    let source: TISInputSource

    static func == (lhs: InputSourceItem, rhs: InputSourceItem) -> Bool {
        lhs.id == rhs.id && lhs.name == rhs.name && lhs.shortBadge == rhs.shortBadge && lhs.isSelected == rhs.isSelected
    }
}

/// Pure native Carbon TextInputSources (HIToolbox) controller — zero permissions, instant switching.
final class InputSourceController: ObservableObject {
    static let shared = InputSourceController()

    @Published private(set) var sources: [InputSourceItem] = []
    @Published private(set) var current: InputSourceItem? = nil

    private var selectedObserver: NSObjectProtocol?
    private var enabledObserver: NSObjectProtocol?

    private init() {
        refresh()
        let dist = DistributedNotificationCenter.default()
        selectedObserver = dist.addObserver(
            forName: NSNotification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refresh()
        }
        enabledObserver = dist.addObserver(
            forName: NSNotification.Name(kTISNotifyEnabledKeyboardInputSourcesChanged as String),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refresh()
        }
    }

    deinit {
        let dist = DistributedNotificationCenter.default()
        if let obs = selectedObserver { dist.removeObserver(obs) }
        if let obs = enabledObserver { dist.removeObserver(obs) }
    }

    func refresh() {
        let currentSource = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue()
        let currentID = currentSource.flatMap { Self.stringProp($0, kTISPropertyInputSourceID) }

        let filter: CFDictionary = [
            kTISPropertyInputSourceCategory as String: kTISCategoryKeyboardInputSource as Any,
            kTISPropertyInputSourceIsSelectCapable as String: kCFBooleanTrue as Any,
            kTISPropertyInputSourceIsEnabled as String: kCFBooleanTrue as Any
        ] as CFDictionary

        var result: [InputSourceItem] = []
        if let list = TISCreateInputSourceList(filter, false)?.takeRetainedValue() as? [TISInputSource] {
            var seen = Set<String>()
            for src in list {
                guard let id = Self.stringProp(src, kTISPropertyInputSourceID),
                      !id.isEmpty,
                      seen.insert(id).inserted else { continue }
                let name = Self.stringProp(src, kTISPropertyLocalizedName) ?? id
                let badge = Self.shortBadge(name: name, id: id)
                result.append(InputSourceItem(
                    id: id,
                    name: name,
                    shortBadge: badge,
                    isSelected: id == currentID,
                    source: src
                ))
            }
        }

        // Ensure current source is always represented even if macOS marks it differently
        if let currentSource, let currentID, !result.contains(where: { $0.id == currentID }) {
            let name = Self.stringProp(currentSource, kTISPropertyLocalizedName) ?? currentID
            result.insert(InputSourceItem(
                id: currentID,
                name: name,
                shortBadge: Self.shortBadge(name: name, id: currentID),
                isSelected: true,
                source: currentSource
            ), at: 0)
        }

        let active = result.first(where: \.isSelected) ?? result.first
        DispatchQueue.main.async {
            if self.sources != result { self.sources = result }
            if self.current != active { self.current = active }
        }
    }

    func select(id: String) {
        guard let target = sources.first(where: { $0.id == id }) else { return }
        TISSelectInputSource(target.source)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self] in
            self?.refresh()
        }
    }

    func cycleNext() {
        guard sources.count > 1 else {
            refresh()
            return
        }
        let idx = sources.firstIndex(where: \.isSelected) ?? 0
        let next = sources[(idx + 1) % sources.count]
        select(id: next.id)
    }

    func buildMenu() -> NSMenu {
        refresh()
        let menu = NSMenu()
        menu.autoenablesItems = false
        for item in sources {
            let menuItem = NSMenuItem(title: item.name, action: #selector(handleMenuSelect(_:)), keyEquivalent: "")
            menuItem.target = self
            menuItem.representedObject = item.id
            menuItem.state = item.isSelected ? .on : .off
            menu.addItem(menuItem)
        }
        if sources.count > 1 {
            menu.addItem(.separator())
            let nextItem = NSMenuItem(title: "切换到下一个输入法", action: #selector(handleMenuCycle), keyEquivalent: "")
            nextItem.target = self
            menu.addItem(nextItem)
        }
        return menu
    }

    @objc private func handleMenuSelect(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String {
            select(id: id)
        }
    }

    @objc private func handleMenuCycle() {
        cycleNext()
    }

    private static func stringProp(_ src: TISInputSource, _ key: CFString) -> String? {
        guard let ptr = TISGetInputSourceProperty(src, key) else { return nil }
        return Unmanaged<CFString>.fromOpaque(ptr).takeUnretainedValue() as String
    }

    static func shortBadge(name: String, id: String) -> String {
        let lowerName = name.lowercased()
        let lowerID = id.lowercased()
        if lowerName == "abc" || lowerID.hasSuffix(".abc") { return "A" }
        if lowerName.contains("u.s.") || lowerName.contains("english") || lowerID.contains("keylayout.us") { return "EN" }
        if lowerName.contains("微信") || lowerID.contains("wetype") { return "微" }
        if lowerName.contains("搜狗") || lowerID.contains("sogou") { return "搜" }
        if lowerName.contains("百度") || lowerID.contains("baidu") { return "百" }
        if lowerName.contains("鼠须管") || lowerName.contains("rime") || lowerID.contains("rime") { return "鼠" }
        if lowerName.contains("五笔") || lowerID.contains("wubi") { return "五" }
        if lowerName.contains("拼音") || lowerID.contains("pinyin") { return "拼" }
        if lowerName.contains("仓颉") || lowerName.contains("速成") { return "仓" }
        if lowerName.contains("注音") { return "注" }
        if lowerName.contains("平假名") || lowerName.contains("hiragana") || lowerID.contains("japanese") { return "あ" }
        if lowerName.contains("片假名") || lowerName.contains("katakana") { return "ア" }
        if lowerName.contains("韩") || lowerName.contains("korean") || lowerID.contains("korean") { return "한" }
        if let first = name.trimmingCharacters(in: .whitespacesAndNewlines).first {
            return String(first).uppercased()
        }
        return "A"
    }
}
