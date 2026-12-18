import Foundation

enum GroupCommand { case toggle, show, minimize }

enum DropAction: Equatable { case before, after, group }

/// The order belongs to live windows, not titles, processes, or the current z-order.
struct WindowOrder<Key: Hashable>: Equatable {
    struct Slot: Equatable {
        let id = UUID()
        var members: [Key]
        var isGroup: Bool { members.count > 1 }
    }

    private(set) var slots: [Slot] = []

    func slot(_ id: UUID) -> Slot? { slots.first { $0.id == id } }

    func containing(_ key: Key) -> Slot? { slots.first { $0.members.contains(key) } }

    mutating func extract(_ key: Key, from id: UUID) {
        separate([key], from: id)
    }

    /// Validate the entire selection before changing any slot. A closed source
    /// or a stale target must never turn a "move" into a partial extraction.
    mutating func separate(_ keys: Set<Key>, from id: UUID, asGroup: Bool = false) {
        guard !keys.isEmpty, let index = slots.firstIndex(where: { $0.id == id }),
              slots[index].isGroup, keys.isSubset(of: slots[index].members) else { return }
        let selected = slots[index].members.filter(keys.contains)
        if selected.count == slots[index].members.count {
            if !asGroup { dissolve(id) }
            return
        }
        guard !asGroup || selected.count > 1 else { return }
        slots[index].members.removeAll(where: keys.contains)
        let result = asGroup ? [Slot(members: selected)] : selected.map { Slot(members: [$0]) }
        slots.insert(contentsOf: result, at: index + 1)
    }

    mutating func form(_ keys: Set<Key>) {
        let selected = slots.filter { !$0.isGroup && keys.contains($0.members[0]) }
        guard selected.count > 1, selected.count == keys.count, let first = selected.first else { return }
        move(keys.subtracting(first.members), to: first.id)
    }

    struct SplitGroup: Equatable {
        let target: UUID
        let extending: Bool
        let additions: [Key]

        func canAutoJoin(_ newcomer: Key) -> Bool {
            extending && additions == [newcomer]
        }
    }

    /// Only extend a group already shared by at least two participants.
    /// Never take a member from a different group or merge groups implicitly.
    func splitGroupPlan(_ keys: [Key]) -> SplitGroup? {
        guard keys.count >= 2, Set(keys).count == keys.count else { return nil }
        let owners = keys.compactMap(containing)
        guard owners.count == keys.count else { return nil }
        let grouped = owners.filter(\.isGroup)
        if let first = grouped.first {
            guard grouped.count >= 2, grouped.count < keys.count,
                  grouped.allSatisfy({ $0.id == first.id }) else { return nil }
            return SplitGroup(target: first.id, extending: true, additions: keys.filter { !first.members.contains($0) })
        }
        return SplitGroup(target: owners[0].id, extending: false, additions: Array(keys.dropFirst()))
    }

    mutating func groupSplitWindows(_ keys: [Key]) {
        guard let plan = splitGroupPlan(keys) else { return }
        // Preserve an existing group's order. Append new windows in cell order.
        for key in plan.additions {
            if let source = containing(key) { drop(source.id, on: plan.target, action: .group) }
        }
    }

    mutating func move(_ keys: Set<Key>, to id: UUID) {
        guard !keys.isEmpty, let target = slot(id), keys.isDisjoint(with: target.members) else { return }
        let ordered = slots.flatMap(\.members).filter(keys.contains)
        guard ordered.count == keys.count else { return }
        for i in slots.indices {
            if slots[i].id == id { slots[i].members += ordered }
            else { slots[i].members.removeAll(where: keys.contains) }
        }
        slots.removeAll { $0.members.isEmpty }
    }

    mutating func moveMember(_ key: Key, from source: UUID, onto target: UUID, action: DropAction) {
        guard let group = slot(source), group.isGroup, group.members.contains(key),
              source != target, slot(target) != nil else { return }
        if action == .group { move([key], to: target); return }
        extract(key, from: source)
        if let new = containing(key) { drop(new.id, on: target, action: action) }
    }

    mutating func reorder(_ key: Key, in id: UUID, relativeTo other: Key, after: Bool) {
        guard key != other, let i = slots.firstIndex(where: { $0.id == id }),
              let old = slots[i].members.firstIndex(of: key),
              let dest = slots[i].members.firstIndex(of: other) else { return }
        slots[i].members.remove(at: old)
        slots[i].members.insert(key, at: dest - (old < dest ? 1 : 0) + (after ? 1 : 0))
    }

    /// Undo membership and ordering only. Never resurrect a closed document.
    mutating func undo(_ prior: Self) {
        let live = slots.flatMap(\.members)
        self = prior
        reconcile(live)
    }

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
        case .group:
            if moving.isGroup && !slots[new].isGroup {
                var group = moving
                group.members += slots[new].members
                slots[new] = group
            } else {
                slots[new].members += moving.members
            }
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
