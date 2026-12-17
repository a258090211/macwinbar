import AppKit

/// One ledger per live process. A slot survives AX handle churn, but its action
/// target must always be the currently observed handle. Titles are never keys.
struct WindowIdentity {
    private var records: [TrackedWindow] = []
    private var missingSince = [UUID: TimeInterval]()
    private var history = [CGWindowID: UUID]()
    var needsConfirmation: Bool { !missingSince.isEmpty }
    var handles: Set<AXUIElement> { Set(records.map(\.element)) }

    mutating func update(_ snapshot: WindowSnapshot, hidden: Bool, destroyed: Set<AXUIElement>,
                         server: [CGWindowID: WindowServer.Window]?, now: TimeInterval) -> WindowSnapshot {
        let old = records.filter { !destroyed.contains($0.element) }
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
                return prior.frame == frame && server[number]?.frame == frame &&
                    server[priorNumber]?.frame == frame && unmatched.count == 1
            }
            if candidates.count == 1, let match = candidates.first { inherit(i, match) }
        }
        var missing = [UUID: TimeInterval]()
        for var previous in old where remaining[previous.id] != nil {
            let since = missingSince[previous.id] ?? now
            let exists = previous.number.flatMap { server?[$0] } != nil
            // Give an ordinary empty scan time to recover. Keep known minimized
            // documents while the server can still account for them.
            guard now - since < (exists ? 5 : 0.9) || (exists && (previous.minimized || hidden)) else { continue }
            previous.available = false
            next.append(previous)
            missing[previous.id] = since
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
