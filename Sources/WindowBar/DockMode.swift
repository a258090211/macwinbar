import AppKit

struct DockState: Equatable, Codable {
    enum Edge: String, Codable { case bottom, left, right }

    struct Delays: Equatable, Codable {
        static let suppressed: Double = 86_400
        var hover: Double?
        var push: Double?

        var replacement: Self {
            Self(hover: max(hover ?? 0, Self.suppressed), push: max(push ?? 0, Self.suppressed))
        }

        func restoring(over current: Self) -> Self {
            Self(hover: current.hover == replacement.hover ? hover : current.hover,
                 push: current.push == replacement.push ? push : current.push)
        }
    }

    // An absent key must be removed again on exit, even if its effective default is known.
    var edge: Edge?
    var hidden: Bool?
    // A missing object identifies backups from v0.1.0, which didn't own either timing key.
    var delays: Delays? = Delays()

    var replacement: Self {
        Self(edge: .bottom, hidden: true, delays: delays?.replacement)
    }

    func restoring(over current: Self) -> Self {
        var next = current
        let expectedEdge: Edge? = delays == nil && edge == .bottom ? .left : replacement.edge
        if current.edge == expectedEdge { next.edge = edge }
        if current.hidden == replacement.hidden { next.hidden = hidden }
        if let delays, let live = current.delays { next.delays = delays.restoring(over: live) }
        return next
    }
}

enum DockError: LocalizedError {
    case unexpected
    case reload
    case backup
    case corruptBackup
    case validBackup
    case rollbackFailed(Error, Error)

    var errorDescription: String? {
        switch self {
        case .unexpected: return "无法确认程序坞设置，请检查「系统设置 → 桌面与程序坞」。"
        case .reload: return "系统未能重新载入程序坞。请稍后重试。"
        case .backup: return "无法保存程序坞原设置，已停止修改。"
        case .corruptBackup: return "无法读取程序坞原设置备份。已保留备份，未更改程序坞。请在「系统设置 → 桌面与程序坞」中检查。"
        case .validBackup: return "已有可用的程序坞备份。请直接恢复备份，保留原有的自定义延迟。"
        case let .rollbackFailed(primary, rollback):
            return "修改程序坞失败，且自动恢复也未成功（\(primary.localizedDescription)；\(rollback.localizedDescription)）。请在「系统设置 → 桌面与程序坞」中手动检查。"
        }
    }
}

/// Apply the entire change in a single user-domain write, then reload only this login's Dock.
struct DockPreferences {
    private let domain: CFString
    private let reload: () throws -> Void
    private let keys = ["orientation", "autohide", "autohide-delay", "digduration-duration"]

    init(domain: String, reload: @escaping () throws -> Void) {
        self.domain = domain as CFString
        self.reload = reload
    }

    static func reloadDock(attempts: Int = 5, interval: TimeInterval = 0.1) throws {
        for attempt in 0..<attempts {
            if let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock")
                .first(where: { $0.bundleURL?.path == "/System/Library/CoreServices/Dock.app" }),
               !dock.isTerminated, dock.processIdentifier > 1,
               Darwin.kill(dock.processIdentifier, SIGTERM) == 0 {
                return
            }
            if attempt + 1 < attempts, interval > 0 {
                Thread.sleep(forTimeInterval: interval)
            }
        }
        throw DockError.reload
    }

    static let system = DockPreferences(domain: "com.apple.dock") {
        try reloadDock()
    }

    func read() throws -> DockState {
        guard CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost),
              let values = CFPreferencesCopyMultiple(keys as CFArray, domain, kCFPreferencesCurrentUser,
                                                     kCFPreferencesAnyHost) as? [String: Any] else {
            throw DockError.unexpected
        }
        let edge = (values["orientation"] as? String).flatMap(DockState.Edge.init(rawValue:))
        let hidden = values["autohide"] as? Bool
        guard values["orientation"] == nil || edge != nil, values["autohide"] == nil || hidden != nil
        else { throw DockError.unexpected }
        func seconds(_ key: String) throws -> Double? {
            guard let raw = values[key] else { return nil }
            guard let number = raw as? NSNumber, CFGetTypeID(number) == CFNumberGetTypeID(),
                  number.doubleValue.isFinite else { throw DockError.unexpected }
            return number.doubleValue
        }
        return try DockState(edge: edge, hidden: hidden, delays: .init(
            hover: seconds("autohide-delay"), push: seconds("digduration-duration")))
    }

    func apply(from before: DockState, to after: DockState) throws {
        guard before != after else { return }
        var writes: [String: Any] = [:]
        var removals: [String] = []
        func change<T: Equatable>(_ key: String, _ old: T?, _ new: T?) {
            guard old != new else { return }
            if let new { writes[key] = new } else { removals.append(key) }
        }
        change("orientation", before.edge?.rawValue, after.edge?.rawValue)
        change("autohide", before.hidden, after.hidden)
        change("autohide-delay", before.delays?.hover, after.delays?.hover)
        change("digduration-duration", before.delays?.push, after.delays?.push)
        guard !(Array(writes.keys) + removals).contains(where: { CFPreferencesAppValueIsForced($0 as CFString, domain) }),
              try read() == before else { throw DockError.unexpected }
        CFPreferencesSetMultiple(writes as CFDictionary, removals as CFArray, domain,
                                 kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        guard try read() == after else { throw DockError.unexpected }
        try reload()
    }
}

final class DockMode {
    private let key = "originalDockState"
    private let defaults: UserDefaults
    private let read: () throws -> DockState
    private let apply: (DockState, DockState) throws -> Void

    init(defaults: UserDefaults = .standard, read: @escaping () throws -> DockState = DockPreferences.system.read,
         apply: @escaping (DockState, DockState) throws -> Void = DockPreferences.system.apply) {
        self.defaults = defaults
        self.read = read
        self.apply = apply
    }

    var enabled: Bool { defaults.object(forKey: key) != nil }

    private func decodeBackup(_ value: Any) -> DockState? {
        guard let data = value as? Data else { return nil }
        return try? JSONDecoder().decode(DockState.self, from: data)
    }

    func enable() throws {
        guard !enabled else { return }
        let before = try read()
        let backup = try JSONEncoder().encode(before)
        defaults.set(backup, forKey: key)
        guard defaults.synchronize(), defaults.data(forKey: key) == backup else {
            defaults.removeObject(forKey: key)
            throw DockError.backup
        }
        do {
            try apply(before, before.replacement)
        } catch {
            do {
                try restore()
            } catch let rollbackError {
                throw DockError.rollbackFailed(error, rollbackError)
            }
            throw error
        }
    }

    func restore() throws {
        guard let value = defaults.object(forKey: key) else { return }
        guard let before = decodeBackup(value) else { throw DockError.corruptBackup }
        let current = try read()
        try apply(current, before.restoring(over: current))
        defaults.removeObject(forKey: key)
    }

    /// Explicit emergency recovery only. Without a readable backup we cannot
    /// infer the previous edge, auto-hide setting or custom delays.
    func resetSuppressedDelays() throws {
        let value = defaults.object(forKey: key)
        if let value, decodeBackup(value) != nil { throw DockError.validBackup }
        let current = try read()
        var next = current
        if next.delays?.hover == DockState.Delays.suppressed { next.delays?.hover = nil }
        if next.delays?.push == DockState.Delays.suppressed { next.delays?.push = nil }
        try apply(current, next)
        if let value {
            let archive = key + ".unreadable." + UUID().uuidString
            defaults.set(value, forKey: archive)
            guard defaults.synchronize(), defaults.object(forKey: archive) != nil else { throw DockError.backup }
            defaults.removeObject(forKey: key)
        }
    }
}
