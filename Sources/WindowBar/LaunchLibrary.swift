import Foundation

/// Search terms are computed once per installed app. The filename often has a
/// different language from the localized Finder name.
struct LaunchSearch: Equatable {
    private let names: [String]
    private let phonetic: [String]

    static func key(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current)
            // Pinyin IMEs expose marked text such as "w'x" or "wei'xin".
            // Normalize the comparison only. The editor still owns composition.
            .filter { !$0.isWhitespace && $0 != "'" && $0 != "’" }
    }

    init(name: String, url: URL) {
        let filename = url.deletingPathExtension().lastPathComponent
        var labels = [name, filename]
        if Self.key(filename) == "wechat" { labels.append("微信") }
        names = Set(labels.map(Self.key)).sorted()
        var aliases = Set<String>()
        for label in Set(labels) {
            let latin = label.unicodeScalars.allSatisfy(\.isASCII) ? label :
                (label.applyingTransform(.toLatin, reverse: false) ?? label)
            let words = latin.split { $0.isWhitespace || $0.isPunctuation }
            aliases.insert(Self.key(words.joined()))
            if words.count > 1 { aliases.insert(Self.key(String(words.compactMap(\.first)))) }
        }
        phonetic = aliases.filter { !$0.isEmpty }.sorted()
    }

    func rank(_ key: String) -> Int? {
        if key.isEmpty || names.contains(key) { return 0 }
        if phonetic.contains(key) { return 1 }
        if names.contains(where: { $0.hasPrefix(key) }) { return 2 }
        if phonetic.contains(where: { $0.hasPrefix(key) }) { return 3 }
        if names.contains(where: { $0.contains(key) }) { return 4 }
        return phonetic.contains(where: { $0.contains(key) }) ? 5 : nil
    }
}

/// A path appears once in the current grid. A manual edit freezes the suggested
/// row, so launching an app never moves a hand-placed icon.
final class LaunchLibrary {
    static let maxFavorites = 6
    typealias Entry = Launcher.Entry
    struct Sections {
        var favorites: [Entry]
        var apps: [Entry]
    }

    private let defaults: UserDefaults
    private let favoritesKey = "launchpadFavorites"
    private let orderKey = "launchpadOrder"
    private let usageKey = "launchpadUsage"
    var changed: (() -> Void)?

    init(defaults: UserDefaults) { self.defaults = defaults }

    var hasCustomFavorites: Bool { defaults.object(forKey: favoritesKey) != nil }
    var hasCustomOrder: Bool { defaults.object(forKey: orderKey) != nil }
    var showFavorites: Bool {
        get { !defaults.bool(forKey: "hideLaunchpadFavorites") }
        set {
            guard showFavorites != newValue else { return }
            defaults.set(!newValue, forKey: "hideLaunchpadFavorites")
            changed?()
        }
    }

    func resetFavorites() {
        let had = hasCustomFavorites
        defaults.removeObject(forKey: favoritesKey)
        if had { changed?() }
    }
    func resetOrder() {
        let had = hasCustomOrder
        defaults.removeObject(forKey: orderKey)
        if had { changed?() }
    }

    func recordLaunch(_ url: URL) {
        guard showFavorites && !hasCustomFavorites else { return }
        let recent = defaults.stringArray(forKey: usageKey) ?? []
        defaults.set([url.path] + recent.prefix(39), forKey: usageKey)
    }

    func sections(_ entries: [Entry], pins: [URL], capacity: Int) -> Sections {
        var byPath = Dictionary(entries.map { ($0.url.path, $0) }, uniquingKeysWith: { first, _ in first })
        var suggested = showFavorites ? defaults.stringArray(forKey: favoritesKey) : []
        if suggested == nil {
            let recent = defaults.stringArray(forKey: usageKey) ?? []
            let counts = Dictionary(grouping: recent, by: { $0 }).mapValues(\.count)
            let frequent = recent.sorted { counts[$0, default: 0] > counts[$1, default: 0] }
            suggested = frequent + pins.map(\.path) + entries.filter(\.running).map { $0.url.path }
        }
        var favorites: [Entry] = []
        for path in suggested ?? [] {
            guard favorites.count < capacity else { break }
            if let entry = byPath.removeValue(forKey: path) { favorites.append(entry) }
        }
        var apps = (defaults.stringArray(forKey: orderKey) ?? []).compactMap { byPath.removeValue(forKey: $0) }
        apps += entries.compactMap { byPath.removeValue(forKey: $0.url.path) }
        return Sections(favorites: favorites, apps: apps)
    }

    func search(_ entries: [Entry], query: String) -> [Entry] {
        let key = LaunchSearch.key(query)
        return entries.compactMap { entry in entry.search.rank(key).map { ($0, entry) } }
            .sorted { $0.0 < $1.0 }.map(\.1)
    }

    /// The destination is a gap between icons, before removing the source.
    func move(_ entry: Entry, in sections: Sections, toFavorites: Bool, at gap: Int, capacity: Int) {
        let path = entry.url.path
        var favorites = sections.favorites.map { $0.url.path }
        var grid = sections.apps.map { $0.url.path }
        guard favorites.contains(path) || grid.contains(path) else { return }
        let source = (toFavorites ? favorites : grid).firstIndex(of: path)
        let index = max(0, gap - ((source ?? Int.max) < gap ? 1 : 0))
        let wasFavorite = favorites.contains(path)
        let visible = Set(favorites)
        let prior = defaults.stringArray(forKey: favoritesKey) ?? []
        favorites.removeAll { $0 == path }
        let oldIndex = grid.firstIndex(of: path)
        grid.removeAll { $0 == path }
        var evicted: String?
        if toFavorites {
            guard capacity > 0 else { return }
            favorites.insert(path, at: min(index, favorites.count, capacity - 1))
            if favorites.count > capacity {
                let removed = favorites.removeLast()
                evicted = removed
                grid.insert(removed, at: oldIndex ?? 0)
            }
        } else {
            grid.insert(path, at: min(index, grid.count))
        }
        if wasFavorite || toFavorites {
            // A narrow display may show only part of a saved six-icon row.
            var hidden = prior.filter { !visible.contains($0) && $0 != path && !favorites.contains($0) }
            if let evicted, capacity < Self.maxFavorites, !hidden.isEmpty, !favorites.contains(evicted) {
                hidden.insert(evicted, at: 0)
            }
            defaults.set(Array((favorites + hidden).prefix(Self.maxFavorites)), forKey: favoritesKey)
        }
        defaults.set(grid, forKey: orderKey)
        changed?()
    }
}

/// One deliberate page step per trackpad gesture. Wheel mice do not send phases.
struct PageGesture {
    private var accumulated: CGFloat = 0
    private var stepped = false
    private var lastWheel: TimeInterval = -.infinity

    mutating func step(delta: CGFloat, time: TimeInterval, phased: Bool, began: Bool, momentum: Bool) -> Int {
        guard !momentum else { return 0 }
        if began { accumulated = 0; stepped = false }
        if phased {
            guard !stepped else { return 0 }
            accumulated += delta
            guard abs(accumulated) >= 24 else { return 0 }
            stepped = true
            return accumulated < 0 ? 1 : -1
        }
        guard abs(delta) >= 0.5, time - lastWheel >= 0.16 else { return 0 }
        lastWheel = time
        return delta < 0 ? 1 : -1
    }
}
