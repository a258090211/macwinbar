import AppKit

/// One ledger per live process. A slot survives AX handle churn, but its action
/// target must always be the currently observed handle. Titles are never keys.
struct WindowIdentity {
    private let reopenPID: pid_t?
    private var lastFocus: UUID?
    private var records: [TrackedWindow] = []
    private var missingSince = [UUID: TimeInterval]()
    private var history = [CGWindowID: UUID]()
    var needsConfirmation: Bool { !missingSince.isEmpty }
    var missingIDs: Set<UUID> { Set(missingSince.keys) }
    var handles: Set<AXUIElement> { Set(records.filter { !$0.reopenApplication }.map(\.element)) }

    private static func close(_ a: CGRect, _ b: CGRect, tolerance: CGFloat = 2) -> Bool {
        abs(a.minX - b.minX) <= tolerance && abs(a.minY - b.minY) <= tolerance &&
        abs(a.width - b.width) <= tolerance && abs(a.height - b.height) <= tolerance
    }

    private static func overlapping(_ a: CGRect?, _ b: CGRect?) -> Bool {
        guard let a, let b else { return true }
        let inter = a.intersection(b)
        guard !inter.isNull, inter.width > 0, inter.height > 0 else { return false }
        let minArea = min(a.width * a.height, b.width * b.height)
        guard minArea > 0 else { return true }
        return (inter.width * inter.height) / minArea >= 0.5
    }

    init(reopenPID: pid_t? = nil) { self.reopenPID = reopenPID }

    mutating func update(_ snapshot: WindowSnapshot, hidden: Bool, destroyed: Set<AXUIElement>,
                         server: [CGWindowID: WindowServer.Window]?,
                         fullScreenSpaces: [CGWindowID: UInt64] = [:],
                         displayUUIDs: [CGWindowID: String] = [:],
                         now: TimeInterval) -> WindowSnapshot {
        let old = records.filter { !$0.reopenApplication && !destroyed.contains($0.element) }
        var remaining = Dictionary(uniqueKeysWithValues: old.map { ($0.id, $0) })
        var next = snapshot.windows
        var seen = Set<AXUIElement>()
        next = next.filter { seen.insert($0.element).inserted }
        var unmatched = Set(next.indices)
        let incoming = Set(next.compactMap(\.number))
        if let server {
            history = history.filter { server[$0.key] != nil || incoming.contains($0.key) }
        }
        func inherit(_ index: Int, _ former: TrackedWindow) {
            next[index].id = former.id
            if next[index].frame == nil || hidden || next[index].minimized {
                next[index].frame = former.frame ?? next[index].frame
            }
            remaining[former.id] = nil
            unmatched.remove(index)
        }

        // Resolve exact matches before considering a tab change or a missing read.
        for i in next.indices {
            if let match = old.first(where: { $0.element == next[i].element }), remaining[match.id] != nil {
                inherit(i, match)
            }
        }
        for i in unmatched.sorted() {
            guard let number = next[i].number else { continue }
            let matches = remaining.values.filter { $0.number == number }
            if matches.count == 1, let match = matches.first { inherit(i, match) }
        }
        // Native tabs inside the same macOS full-screen Space share the Space and frame.
        for i in unmatched.sorted() {
            guard next[i].fullScreen, let space = next[i].fullScreenSpaceID else { continue }
            let candidates = remaining.values.filter { prior in
                let priorSpace = prior.fullScreenSpaceID ?? prior.number.flatMap { fullScreenSpaces[$0] }
                return priorSpace == space && Self.overlapping(prior.frame, next[i].frame)
            }
            if candidates.count == 1, let match = candidates.first { inherit(i, match) }
        }
        // AppKit native tabs alternate the visible window number. Require independent
        // evidence of a swap. Never merge two visible windows, even with identical frames.
        if !hidden, let server, let focused = snapshot.focused,
           let i = unmatched.first(where: { next[$0].element == focused }),
           !next[i].minimized, let number = next[i].number, server[number]?.onScreen == true,
           let frame = next[i].frame {
            let candidates = remaining.values.filter { prior in
                guard !prior.minimized, let priorNumber = prior.number, !incoming.contains(priorNumber),
                      server[priorNumber]?.onScreen == false else { return false }
                if let remembered = history[number] { return remembered == prior.id }
                guard let priorFrame = prior.frame,
                      let currentServer = server[number]?.frame,
                      let priorServer = server[priorNumber]?.frame else { return false }
                return Self.close(priorFrame, frame) && Self.close(currentServer, frame) &&
                    Self.close(priorServer, frame) && unmatched.count == 1
            }
            if candidates.count == 1, let match = candidates.first { inherit(i, match) }
        }
        var missing = [UUID: TimeInterval]()
        for var previous in old where remaining[previous.id] != nil {
            let since = missingSince[previous.id] ?? now
            let exists = previous.number.flatMap { server?[$0] } != nil
            let fsSpace = previous.number.flatMap { fullScreenSpaces[$0] } ?? previous.fullScreenSpaceID
            let inFullScreen = previous.fullScreen || fsSpace != nil
            // If another tab in the same full-screen Space is already present in `next`,
            // do not keep the inactive tab as a separate window.
            if inFullScreen, let fsSpace, next.contains(where: {
                $0.fullScreen && $0.fullScreenSpaceID == fsSpace && Self.overlapping($0.frame, previous.frame)
            }) {
                continue
            }
            // Give an ordinary empty scan time to recover. Keep known minimized
            // or macOS native full-screen documents while the server can still account for them.
            guard now - since < (exists ? 5 : 0.9) || (exists && (previous.minimized || hidden || inFullScreen)) else { continue }
            if inFullScreen && exists {
                previous.fullScreen = true
                if let fsSpace { previous.fullScreenSpaceID = fsSpace }
                if let num = previous.number, let uuid = displayUUIDs[num] { previous.displayUUID = uuid }
                if let num = previous.number, let srvFrame = server?[num]?.frame { previous.frame = srvFrame }
                previous.available = previous.number != nil
            } else {
                previous.available = false
            }
            next.append(previous)
            missing[previous.id] = since
        }
        // A resident app can withdraw its last window completely, including its
        // WindowServer number. Keep the slot, never the dead action target.
        if let pid = reopenPID {
            // A hidden or minimized window may retain its server number after AX
            // stops exposing it. The last slot must still be able to reopen the app.
            if next.count <= 1, next.first?.available != true {
                let prior = next.first ?? records.first(where: { $0.id == lastFocus }) ?? records.first
                next = [TrackedWindow(element: AX.app(pid), pid: pid, title: "", frame: prior?.frame,
                                      minimized: true, fullScreen: false, id: prior?.id ?? UUID(),
                                      available: false, reopenApplication: true)]
                missing.removeAll()
            } else if let anchor = records.first, anchor.reopenApplication {
                let i = next.firstIndex { $0.element == snapshot.focused } ?? 0
                next[i].id = anchor.id
                if next[i].frame == nil || hidden || next[i].minimized {
                    next[i].frame = anchor.frame ?? next[i].frame
                }
            }
            if let focused = next.first(where: { $0.element == snapshot.focused }) { lastFocus = focused.id }
        }
        missingSince = missing
        let ids = Set(next.map(\.id))
        history = history.filter { ids.contains($0.value) }
        for item in next {
            if let number = item.number { history[number] = item.id }
        }
        records = next
        return WindowSnapshot(windows: next, focused: snapshot.focused)
    }
}
