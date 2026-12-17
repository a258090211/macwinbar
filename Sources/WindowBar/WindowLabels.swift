import Foundation

enum TitleMode: String, CaseIterable {
    case automatic, fixedWidth, iconOnly, always

    var name: String {
        switch self {
        case .automatic: return "自动（同一应用多窗口时显示）"
        case .fixedWidth: return "固定宽度"
        case .iconOnly: return "仅图标（多窗口显示首字）"
        case .always: return "始终显示完整标题"
        }
    }

    static func load(_ defaults: UserDefaults) -> Self {
        if let value = defaults.string(forKey: "titleMode"), let mode = Self(rawValue: value) { return mode }
        // An explicitly disabled smart title preference used to mean all windows had labels.
        return defaults.object(forKey: "smartTitles") as? Bool == false ? .always : .automatic
    }
}

enum WindowCaption: Equatable {
    case original
    case icon
    case initial(String)
    case label(String, fixed: Bool)
}

/// Only the strip uses shortened/stabilized titles. Menus, tooltips and AX keep live text.
struct WindowLabels {
    struct Input {
        let id: UUID
        let application: String
        let name: String
        let title: String
        let display: Int
    }

    private struct History {
        var latest: String
        var visible: String
        var changes: [TimeInterval] = []
        var release: TimeInterval?

        mutating func update(_ title: String, now: TimeInterval) {
            if let release, release <= now {
                visible = latest
                self.release = nil
            }
            guard latest != title else { return }
            latest = title
            changes.removeAll { $0 < now - 6 }
            changes.append(now)
            if changes.count >= 4 || release != nil {
                release = now + 2
                changes = Array(changes.suffix(3))
            } else {
                visible = title
            }
        }
    }

    private var history: [UUID: History] = [:]
    private(set) var nextRefresh: TimeInterval?

    mutating func resolve(_ windows: [Input], mode: TitleMode, now: TimeInterval) -> [UUID: WindowCaption] {
        nextRefresh = nil
        var next: [UUID: History] = [:]
        var result: [UUID: WindowCaption] = [:]
        // Count the logical windows across displays. Compare text only with neighbours
        // from the same application on the same strip.
        for app in Dictionary(grouping: windows, by: \.application).values {
            if mode == .always || app.count == 1 {
                for window in app { result[window.id] = mode == .always ? .original : .icon }
                continue
            }
            for peers in Dictionary(grouping: app, by: \.display).values {
                let titles = peers.map { window -> String in
                    let raw = window.title.trimmingCharacters(in: .whitespacesAndNewlines)
                    let title = raw.isEmpty ? window.name : raw
                    var state = history[window.id] ?? History(latest: title, visible: title)
                    state.update(title, now: now)
                    next[window.id] = state
                    if let release = state.release { nextRefresh = min(nextRefresh ?? release, release) }
                    return Self.withoutApplication(state.visible, name: window.name)
                }
                let shortened = Self.trim(Self.trim(titles, leading: true), leading: false)
                for (item, title) in zip(peers, shortened) {
                    result[item.id] = mode == .iconOnly ? .initial(Self.initials(title))
                        : .label(title, fixed: mode == .fixedWidth)
                }
            }
        }
        history = next
        return result
    }

    private static func withoutApplication(_ title: String, name: String) -> String {
        let app = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !app.isEmpty, title.hasSuffix(app) else { return title }
        let head = title.dropLast(app.count)
        let separators = [" - ", " — ", " – ", " | ", " · ", "-", "—", "–", "|"]
        guard let separator = separators.first(where: { head.hasSuffix($0) }) else { return title }
        let rest = head.dropLast(separator.count).trimmingCharacters(in: .whitespacesAndNewlines)
        return rest.isEmpty ? title : rest
    }

    private static func trim(_ titles: [String], leading: Bool) -> [String] {
        guard titles.count > 1 else { return titles }
        let parts = titles.map { leading ? Array($0) : Array($0.reversed()) }
        let delimiters = "-–—|·»>：:"
        var cut = 0
        for (i, ch) in parts[0].enumerated() {
            guard parts.dropFirst().allSatisfy({ i < $0.count && $0[i] == ch }) else { break }
            if delimiters.contains(ch) { cut = i + 1 }
        }
        guard cut > 0 else { return titles }
        let reduced = titles.map { title in
            (leading ? title.dropFirst(cut) : title.dropLast(cut)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return reduced.contains("") ? titles : reduced
    }

    static func initials(_ title: String) -> String {
        let words = title.split { $0.isWhitespace || $0 == "-" || $0 == "_" }
        let letters = words.compactMap { word in
            word.first { $0.isLetter || $0.isNumber || $0.unicodeScalars.first?.properties.isEmojiPresentation == true }
        }
        guard let first = letters.first else { return String(title.prefix(1)) }
        func alphabetic(_ ch: Character) -> Bool { ch.isNumber || ch.isUppercase || ch.isLowercase }
        guard alphabetic(first) else { return String(first) }
        return letters.prefix(2).prefix(while: alphabetic).map { String($0.uppercased().prefix(1)) }.joined()
    }
}
