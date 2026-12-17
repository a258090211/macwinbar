import Foundation

enum DropAction: Equatable { case before, after, group }

/// The order belongs to live windows, not titles, processes, or the current z-order.
struct WindowOrder<Key: Hashable> {
    struct Slot: Equatable {
        let id = UUID()
        var members: [Key]
        var isGroup: Bool { members.count > 1 }
    }

    private(set) var slots: [Slot] = []

    func slot(_ id: UUID) -> Slot? { slots.first { $0.id == id } }

    mutating func reconcile(_ live: [Key]) {
        var remaining = Set(live)
        for index in slots.indices {
            slots[index].members.removeAll { remaining.remove($0) == nil }
        }
        slots.removeAll { $0.members.isEmpty }
        for key in live where remaining.remove(key) != nil {
            slots.append(Slot(members: [key]))
        }
    }

    /// A live update can hand over opaque window keys. Wait for asynchronously loaded
    /// providers and ignore ambiguous or stale entries. Never activate the restored group.
    mutating func resume(_ order: [[String]], tokens: [Key: String], allowMissing: Bool) -> Bool {
        let byToken = Dictionary(grouping: tokens.keys, by: { tokens[$0]! })
        if !allowMissing && order.joined().contains(where: { byToken[$0] == nil }) { return false }
        var remaining = Set(tokens.keys)
        let original = slots.flatMap(\.members)
        slots = order.compactMap { row in
            let members = row.compactMap { token -> Key? in
                guard let matches = byToken[token], matches.count == 1, let key = matches.first,
                      remaining.remove(key) != nil else { return nil }
                return key
            }
            return members.isEmpty ? nil : Slot(members: members)
        }
        reconcile(original)
        return true
    }

    mutating func drop(_ source: UUID, on target: UUID, action: DropAction) {
        guard source != target, let old = slots.firstIndex(where: { $0.id == source }),
              let destination = slots.firstIndex(where: { $0.id == target }) else { return }
        let moving = slots.remove(at: old)
        let new = destination - (old < destination ? 1 : 0)
        switch action {
        case .before: slots.insert(moving, at: new)
        case .after: slots.insert(moving, at: new + 1)
        case .group: slots[new].members.append(contentsOf: moving.members)
        }
    }

    mutating func dissolve(_ id: UUID) {
        guard let index = slots.firstIndex(where: { $0.id == id }), slots[index].isGroup else { return }
        let singles = slots[index].members.map { Slot(members: [$0]) }
        slots.replaceSubrange(index...index, with: singles)
    }
}

/// Require an uninterrupted pause over the target. Passing across a button only reorders.
struct HoverDrop<Key: Hashable> {
    static var delay: TimeInterval { 0.48 }
    private(set) var candidate: Key?
    private var since: TimeInterval = 0

    mutating func update(_ next: Key?, at time: TimeInterval) {
        if next != candidate { candidate = next; since = time }
    }

    func ready(at time: TimeInterval) -> Bool { candidate != nil && time - since >= Self.delay }
}
