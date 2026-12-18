import AppKit

/// Mirror only the short label a running app has already made public in the Dock.
/// No notification database, message bodies, or screen capture are involved.
@MainActor
final class DockBadges {
    private let queue = DispatchQueue(label: "local.windowbar.badges", qos: .utility)
    private var timer: Timer?
    private var generation = 0
    private var busy = false
    private(set) var values: [String: String] = [:]
    var changed: () -> Void = {}

    func start(_ enabled: Bool) {
        generation += 1
        timer?.invalidate()
        timer = nil
        guard enabled else {
            if !values.isEmpty { values.removeAll(); changed() }
            return
        }
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        timer?.tolerance = 1
        refresh()
    }

    func refresh() {
        guard !busy, timer != nil, AXIsProcessTrusted(),
              let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock")
                  .first(where: { $0.bundleURL?.path == "/System/Library/CoreServices/Dock.app" }),
              !dock.isTerminated else { return }
        let pid = dock.processIdentifier
        guard pid > 1 else { return }
        let token = generation
        busy = true
        queue.async { [weak self] in
            let values = Self.read(pid: pid)
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.busy = false
                    if token != self.generation {
                        if self.timer != nil { self.refresh() }
                        return
                    }
                    guard let values, self.values != values else { return }
                    self.values = values
                    self.changed()
                }
            }
        }
    }

    nonisolated static func read(pid: pid_t) -> [String: String]? {
        let root = AX.app(pid)
        guard let children = AX.get(root, kAXChildrenAttribute) as? [AXUIElement] else { return nil }
        for child in children { AX.setTimeout(child) }
        guard let list = children.first(where: { AX.get($0, kAXRoleAttribute) as? String == kAXListRole }) else { return nil }
        AX.setTimeout(list)
        guard let icons = AX.get(list, kAXChildrenAttribute) as? [AXUIElement] else { return nil }
        var result = [String: String]()
        let fields = [kAXSubroleAttribute, kAXURLAttribute, "AXStatusLabel"] as CFArray
        for icon in icons {
            AX.setTimeout(icon)
            var response: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(icon, fields, [], &response) == .success,
                  let info = response as? [Any], info.count == 3, info[0] as? String == "AXApplicationDockItem",
                  let url = info[1] as? URL, let label = info[2] as? String,
                  let compact = Self.compact(label) else { continue }
            result[url.standardizedFileURL.path] = compact
        }
        return result
    }

    nonisolated static func compact(_ label: String) -> String? {
        let clean = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }
        if let count = Int(clean) {
            if count == 0 { return nil }
            if count > 0 { return count > 99 ? "99+" : String(count) }
        }
        return clean.count <= 3 ? clean : "•"
    }

    func badge(for urls: [URL]) -> String? {
        let labels = Set(urls.map { $0.standardizedFileURL.path }).compactMap { values[$0] }
        if labels.count < 2 { return labels.first }
        if labels.contains("99+") { return "99+" }
        let numbers = labels.compactMap { Int($0) }
        guard numbers.count == labels.count else { return "•" }
        return Self.compact(String(numbers.reduce(0, +)))
    }
}
