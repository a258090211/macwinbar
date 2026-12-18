import AppKit

/// A link is per pair of live windows, never per application or taskbar slot.
/// Hiding a member suspends the handle. Only geometry changes break the link.
@MainActor
private final class SplitLink {
    var pair: SplitPair
    let divider = SplitDivider()
    var writing = false
    var pending: CGFloat?
    var mismatch: TimeInterval?
    var suggestOnFirstShow = true
    var hasOriginalFrames = true
    init(_ pair: SplitPair) { self.pair = pair }
}

@MainActor
final class SplitController {
    private let index: WindowIndex
    private let actions: WindowActions
    private let launcher: Launcher
    var targets: ([UUID]) -> [WindowTarget] = { _ in [] }
    var group: (UUID) -> UUID? = { _ in nil }
    var join: (UUID, UUID) -> Void = { _, _ in }

    private var panels = [TaskbarPanel]()
    private var displays: [Display] { panels.map(\.display) }
    private var enabled = false
    private var edgeEnabled = true
    private var monitor: Any?
    private var drag: Drag?
    private var poll: Timer?
    private var watch: Timer?
    private var recent = [UUID]()
    private var links = [SplitLink]()
    private let preview = EdgePreview()
    private let notice = SplitNotice()
    private let picker = SplitPicker()
    private let shortcut = SplitJoinButton()
    private var shortcutPair: UUID?
    private var hideShortcut: DispatchWorkItem?
    private var request = UUID()
    private var choosing: Anchor?
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    private struct Drag {
        var gesture: EdgeDrag
        let key: UUID
        let number: CGWindowID
        let native: Bool
        var moved = false
        var detached: CGRect?
    }

    private struct Anchor {
        let key: UUID
        let side: SplitSide
        let display: Display
        let original: CGRect
        let frame: CGRect
        let ticket: UUID
        var minimumWidth: CGFloat = 1
        var layout: SplitLayout {
            SplitLayout(area: display.workArea, leftMin: side == .left ? minimumWidth : 1,
                        rightMin: side == .right ? minimumWidth : 1)
        }
    }

    init(index: WindowIndex, actions: WindowActions, launcher: Launcher) {
        self.index = index
        self.actions = actions
        self.launcher = launcher
        picker.dismissed = { [weak self] in self?.choosing = nil }
        picker.choose = { [weak self] key in self?.choose(key) }
        shortcut.join = { [weak self] in
            guard let self, let link = links.first(where: { $0.pair.id == self.shortcutPair }) else { return }
            self.groupPair(link)
        }
    }

    func update(panels: [TaskbarPanel], enabled: Bool, edgeEnabled: Bool = true) {
        self.panels = panels
        if let focus = index.focused, let w = index.windows.first(where: { $0.element == focus && !$0.minimized }),
           w.id != recent.first {
            recent.removeAll { $0 == w.id }
            recent.insert(w.id, at: 0)
        }
        let live = Set(index.windows.map(\.id))
        recent.removeAll { !live.contains($0) }
        guard enabled else {
            if self.enabled { stop() }
            return
        }
        self.enabled = true
        if self.edgeEnabled != edgeEnabled { cancelGesture() }
        self.edgeEnabled = edgeEnabled
        updateMonitor()
        if let anchor = choosing, !live.contains(anchor.key) || !displays.contains(anchor.display) ||
            !index.windows.contains(where: { $0.id == anchor.key && $0.available && !$0.minimized && !$0.fullScreen }) {
            cancelGesture()
        }
        for link in links {
            let p = link.pair
            guard live.isSuperset(of: p.members),
                  displays.contains(where: { $0.screenID == p.screen && $0.workArea == p.layout.area })
            else { remove(link); continue }
            if shortcutPair == p.id {
                if canGroup(p) { locateShortcut(for: p) }
                else { dismissShortcut() }
            }
        }
    }

    func preferredMember(in ids: [UUID]) -> UUID? { recent.first(where: ids.contains) }

    func cancelGesture() {
        request = UUID()
        clearDrag()
        notice.dismiss()
        picker.dismiss()
        dismissShortcut()
    }

    func stop() {
        cancelGesture()
        enabled = false
        for link in links { remove(link) }
        updateMonitor()
    }

    // With edge snapping off, the menu still works. Observe only while a
    // linked window can be dragged out of its current split.
    private func updateMonitor() {
        let needed = enabled && (edgeEnabled || !links.isEmpty)
        if needed && monitor == nil {
            monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp, .rightMouseDown]) {
                [weak self] event in
                MainActor.assumeIsolated { self?.mouseEvent(event) }
            }
        } else if !needed, let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }

    func removePair(containing key: UUID) {
        if let link = link(for: key) { remove(link) }
    }

    func isLinked(_ key: UUID) -> Bool { link(for: key) != nil }

    private func link(for key: UUID) -> SplitLink? { links.first { $0.pair.members.contains(key) } }

    private func remove(_ link: SplitLink) {
        if shortcutPair == link.pair.id { dismissShortcut() }
        link.divider.dismiss()
        links.removeAll { $0 === link }
        if links.isEmpty { watch?.invalidate(); watch = nil; updateMonitor() }
    }

    private func refresh(_ members: [WindowTarget]) {
        for pid in Set(members.map(\.window.pid)) { index.refresh(pid: pid) }
    }

    // Read the system preference only. If macOS owns the preview we wait for
    // its actual half tile, never synthesizing or intercepting a mouse event.
    private var systemTiles: Bool {
        guard #available(macOS 15, *) else { return false }
        return CFPreferencesCopyAppValue("EnableTilingByEdgeDrag" as CFString,
            "com.apple.WindowManager" as CFString) as? Bool ?? true
    }

    private var pointer: CGPoint {
        let point = NSEvent.mouseLocation
        return CGPoint(x: point.x, y: (panels.first?.display.primaryTop ?? 0) - point.y)
    }

    private func mouseEvent(_ event: NSEvent) {
        guard enabled else { return }
        let point = event.cgEvent?.location ?? pointer
        if event.type == .leftMouseUp { sample(at: point, released: true); return }
        if event.type != .leftMouseDown { cancelGesture(); return }
        beginDrag(at: point)
        guard drag != nil else { return }
        // WindowServer may consume mouseDragged while a title bar is tracked.
        // Only poll during a potential window move, including across apps.
        let timer = Timer(timeInterval: 1.0 / 35, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.sample(at: self.pointer, released: NSEvent.pressedMouseButtons & 1 == 0)
            }
        }
        poll = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func beginDrag(at start: CGPoint, native: Bool? = nil) {
        guard enabled else { return }
        request = UUID()
        clearDrag()
        notice.dismiss()
        picker.dismiss()
        guard !panels.isEmpty,
              let hit = WindowServer.surfaces()?.first(where: { $0.frame.contains(start) }),
              hit.layer == 0, hit.frame.insetBy(dx: 3, dy: 3).contains(start), start.y - hit.frame.minY < 112,
              let w = index.windows.first(where: { hit.belongs(to: $0) }),
              w.available, !w.reopenApplication, !w.minimized, !w.fullScreen,
              edgeEnabled || link(for: w.id) != nil else { return }
        drag = Drag(gesture: EdgeDrag(start: start, frame: hit.frame), key: w.id, number: hit.number,
                    native: native ?? systemTiles)
    }

    private func clearDrag() {
        poll?.invalidate()
        poll = nil
        drag = nil
        if preview.isVisible { preview.orderOut(nil) }
    }

    func sample(at pt: CGPoint, released: Bool) {
        guard var d = drag else { return }
        guard hypot(pt.x - d.gesture.start.x, pt.y - d.gesture.start.y) >= 6 || d.moved else {
            if released { clearDrag() }
            return
        }
        let edge = edgeEnabled ? d.gesture.update(pt, screens: displays, now: now) : nil
        let paired = link(for: d.key)
        if !d.moved && (edge != nil || paired != nil) {
            if let row = WindowServer.surfaces()?.first(where: { $0.number == d.number }),
               d.gesture.moved(to: row.frame, pointer: pt) {
                d.moved = true
                if let paired {
                    if paired.hasOriginalFrames { d.detached = paired.pair.before(d.key) }
                    remove(paired)
                }
            }
        }
        drag = d
        let screen = displays.first { $0.screenID == edge?.screen }
        if !released {
            if d.moved, !d.native, let edge, let screen {
                let rect = SplitLayout(area: screen.workArea)[edge.side]
                preview.show(screen.flipped(rect).insetBy(dx: 6, dy: 6))
            } else if preview.isVisible { preview.orderOut(nil) }
            return
        }
        clearDrag()
        if let edge, let screen, d.moved || d.native {
            let ticket = request
            let original = d.detached ?? d.gesture.original
            settle(d, original: original, side: edge.side, on: screen, ticket: ticket, attempt: 0)
        } else if let old = d.detached, let target = targets([d.key]).first,
                  let surface = WindowServer.surfaces()?.first(where: { $0.number == d.number }),
                  let destination = displays.first(where: { $0.flipped($0.frame).contains(pt) }) {
            let rect = SplitLayout.detached(old.size, at: pt, grab: d.gesture.grab, in: destination.workArea)
            let item = SplitMove(target: target, from: surface.frame, to: rect)
            actions.placeSplit([item]) { [weak self] _ in self?.refresh([target]) }
        }
    }

    private func settle(_ d: Drag, original: CGRect, side: SplitSide, on display: Display, ticket: UUID, attempt: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + (d.native ? 0.10 : 0.025)) { [weak self] in
            guard let self, self.request == ticket, self.displays.contains(display),
                  let target = self.targets([d.key]).first,
                  let row = WindowServer.surfaces()?.first(where: { $0.number == d.number }),
                  row.belongs(to: target.window) else { return }
            if d.native {
                guard d.moved || !SplitLayout.close(row.frame, d.gesture.original) else { return }
                guard EdgeDrag.nativeHalf(row.frame, on: display, side: side) else {
                    if attempt < 5 { self.settle(d, original: original, side: side, on: display, ticket: ticket, attempt: attempt + 1) }
                    return
                }
                self.offer(Anchor(key: d.key, side: side, display: display, original: original, frame: row.frame, ticket: ticket))
            } else {
                // Movement at unchanged size was verified before showing the
                // preview. Apps can constrain their frame again at mouse-up.
                guard d.moved else { return }
                self.snap(target, from: row.frame, original: original, side: side, on: display)
            }
        }
    }

    private func snap(_ target: WindowTarget, from: CGRect, original: CGRect, side: SplitSide, on display: Display) {
        let frame = SplitLayout(area: display.workArea)[side]
        let anchor = Anchor(key: target.window.id, side: side, display: display, original: original, frame: frame, ticket: request)
        placeAnchor(anchor, target: target, from: from)
    }

    private func placeAnchor(_ anchor: Anchor, target: WindowTarget, from: CGRect, attempt: Int = 0) {
        let move = SplitMove(target: target, from: from, to: anchor.frame, original: anchor.original)
        actions.placeSplit([move], focus: anchor.key) {
            [weak self] result in
            guard let self, self.request == anchor.ticket, self.displays.contains(anchor.display) else { return }
            switch result {
            case .applied:
                self.refresh([target])
                self.offer(anchor)
            case .stale where attempt < 3:
                // WindowServer can report the release point a few frames before
                // AX. Retry a failed preflight, never relax the write checks.
                let delay = [0.035, 0.065, 0.11][attempt]
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                    guard let self, self.request == anchor.ticket, self.displays.contains(anchor.display),
                          let current = self.targets([anchor.key]).first,
                          current.window.element == target.window.element, !current.app.isHidden,
                          !current.window.minimized, !current.window.fullScreen,
                          let row = WindowServer.surfaces()?.first(where: { $0.belongs(to: current.window) && $0.layer == 0 }),
                          row.belongs(to: target.window), NSEvent.pressedMouseButtons & 1 == 0 else { return }
                    self.placeAnchor(anchor, target: current, from: row.frame, attempt: attempt + 1)
                }
            case .limited(_, let width) where anchor.minimumWidth == 1 &&
                width <= anchor.display.workArea.width - 220:
                // The first window can have a minimum width too. Keep that
                // boundary when drawing the picker and placing its partner.
                let layout = SplitLayout(area: anchor.display.workArea,
                    leftMin: anchor.side == .left ? width : 1, rightMin: anchor.side == .right ? width : 1)
                let fitted = Anchor(key: anchor.key, side: anchor.side, display: anchor.display,
                    original: anchor.original, frame: layout[anchor.side], ticket: anchor.ticket, minimumWidth: width)
                self.placeAnchor(fitted, target: target, from: from, attempt: attempt)
            default:
                self.notice.present(on: anchor.display, side: anchor.side)
            }
        }
    }

    private func offer(_ anchor: Anchor) {
        let available = index.windows.filter { w in
            w.id != anchor.key && w.available && !w.fullScreen && !w.minimized && link(for: w.id) == nil
        }
        guard let rows = WindowServer.surfaces(), let screen = displays.firstIndex(of: anchor.display) else { return }
        let candidates = targets(available.map(\.id)).filter { target in
            guard let item = rows.first(where: { $0.layer == 0 && $0.belongs(to: target.window) }) else { return false }
            return Display.owner(of: item.frame, among: displays) == screen
        }
        guard !candidates.isEmpty else { return }
        actions.splitCandidates(candidates) { [weak self] keys in
            guard let self, self.request == anchor.ticket, !keys.isEmpty,
                  self.displays.contains(anchor.display) else { return }
            self.presentOptions(keys, anchor: anchor)
        }
    }

    private func presentOptions(_ ids: [UUID], anchor: Anchor) {
        let ownGroup = group(anchor.key)
        let ranks = Dictionary(uniqueKeysWithValues: recent.enumerated().map { ($1, $0) })
        let choices = targets(ids).sorted { lhs, rhs in
            let a = lhs.window.id, b = rhs.window.id
            if let ownGroup, (group(a) == ownGroup) != (group(b) == ownGroup) { return group(a) == ownGroup }
            return ranks[a, default: .max] < ranks[b, default: .max]
        }
        guard !choices.isEmpty else { return }
        let titles = TaskTitle.distinct(choices.map {
            TaskTitle(pid: $0.window.pid, title: $0.window.title.isEmpty ? $0.app.localizedName ?? "窗口" : $0.window.title)
        })
        let options = zip(choices, titles).map { item, title in
            SplitChoice(id: item.window.id, title: title, app: item.app.localizedName ?? "应用",
                        icon: item.app.bundleURL.map(launcher.icon) ?? item.app.icon)
        }
        let rect = anchor.layout[anchor.side.opposite]
        choosing = anchor
        picker.present(options, first: anchor.side, at: anchor.display.flipped(rect))
    }

    private func choose(_ key: UUID) {
        guard let anchor = choosing else { return }
        picker.dismiss()
        guard anchor.ticket == request, link(for: key) == nil, link(for: anchor.key) == nil,
              let item = targets([key]).first, let row = WindowServer.surfaces()?.first(where: { $0.belongs(to: item.window) }),
              let screen = displays.firstIndex(of: anchor.display),
              Display.owner(of: row.frame, among: displays) == screen else { return }
        let left = anchor.side == .left
        let pair = SplitPair(screen: anchor.display.screenID, left: left ? anchor.key : key,
                             right: left ? key : anchor.key, beforeLeft: left ? anchor.original : row.frame,
                             beforeRight: left ? row.frame : anchor.original, layout: anchor.layout,
                             leftMin: left ? anchor.minimumWidth : 1, rightMin: left ? 1 : anchor.minimumWidth)
        attach(pair, start: left ? [anchor.frame, row.frame] : [row.frame, anchor.frame], anchor: anchor, partner: key)
    }

    private func attach(_ pair: SplitPair, start: [CGRect], anchor: Anchor, partner: UUID, retry: Bool = true) {
        let members = targets(pair.members)
        guard members.count == 2 else { return }
        let moves = [
            SplitMove(target: members[0], from: start[0], to: pair.layout[.left], original: pair.beforeLeft),
            SplitMove(target: members[1], from: start[1], to: pair.layout[.right], original: pair.beforeRight)
        ]
        actions.placeSplit(moves, focus: partner) { [weak self] result in
            guard let self, self.enabled else { return }
            self.refresh(members)
            if result == .applied {
                guard self.displays.contains(anchor.display), pair.members.allSatisfy({ self.link(for: $0) == nil }) else { return }
                self.install(pair)
            } else if self.request == anchor.ticket {
                if retry, case let .limited(index, width) = result, let p = self.adjustLimit(pair, index, width) {
                    self.attach(p, start: start, anchor: anchor, partner: partner, retry: false)
                } else {
                    NSSound.beep()
                    self.offer(anchor)
                }
            }
        }
    }

    private func adjustLimit(_ pair: SplitPair, _ index: Int, _ width: CGFloat) -> SplitPair? {
        var p = pair
        if index == 0 { p.leftMin = width } else { p.rightMin = width }
        guard p.leftMin + p.rightMin <= p.layout.area.width else { return nil }
        p.layout = p.resized(to: p.layout.boundary)
        return p
    }

    /// Immediate live update only. The old build can identify an existing
    /// seam but has no way to export the pre-split frames. Never guess them.
    @discardableResult
    func resumePair(_ ids: [UUID]) -> Bool {
        guard enabled, ids.count == 2, ids[0] != ids[1], ids.allSatisfy({ link(for: $0) == nil }) else { return false }
        let pair = targets(ids)
        guard pair.count == 2, pair.allSatisfy({ $0.live && !$0.window.fullScreen && !$0.window.minimized && !$0.app.isHidden }),
              let surfaces = WindowServer.surfaces(),
              let left = surfaces.first(where: { $0.layer == 0 && $0.belongs(to: pair[0].window) })?.frame,
              let right = surfaces.first(where: { $0.layer == 0 && $0.belongs(to: pair[1].window) })?.frame else { return false }
        for display in displays {
            let layout = SplitLayout(area: display.workArea, boundary: left.maxX)
            guard SplitLayout.close(left, layout[.left]), SplitLayout.close(right, layout[.right]) else { continue }
            install(SplitPair(screen: display.screenID, left: ids[0], right: ids[1],
                              beforeLeft: left, beforeRight: right, layout: layout), resuming: true)
            return true
        }
        return false
    }

    private func install(_ pair: SplitPair, resuming: Bool = false) {
        let link = SplitLink(pair)
        link.hasOriginalFrames = !resuming
        link.suggestOnFirstShow = !resuming
        if resuming, let display = displays.first(where: { $0.screenID == pair.screen }) {
            link.divider.position(pair.layout, on: display)
        }
        links.append(link)
        updateMonitor()
        link.divider.handle.adjust = { [weak self, weak link] x in
            guard let self, let link else { return }
            self.resize(link, to: x ?? floor(link.pair.layout.area.midX))
        }
        link.divider.handle.hover = { [weak self, weak link] in
            if let link { self?.suggestGroup(link) }
        }
        link.divider.handle.menuForPair = { [weak self, weak link] in
            guard let self, let link else { return nil }
            let menu = NSMenu()
            self.addControls(to: menu, link: link)
            return menu
        }
        if watch == nil {
            let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.checkLinks() }
            }
            timer.tolerance = 0.035
            watch = timer
            RunLoop.main.add(timer, forMode: .common)
        }
        checkLinks()
    }

    private func checkLinks() {
        guard !links.isEmpty, let rows = WindowServer.surfaces() else { return }
        for link in links where !link.writing && !link.divider.handle.dragging {
            let p = link.pair
            let members = targets(p.members)
            let screen = displays.first { $0.screenID == p.screen }
            if members.contains(where: { $0.window.fullScreen }) { remove(link); continue }
            guard let screen, members.count == 2,
                  members.allSatisfy({ !$0.app.isHidden && !$0.window.minimized }),
                  let l = rows.firstIndex(where: { $0.belongs(to: members[0].window) }),
                  let r = rows.firstIndex(where: { $0.belongs(to: members[1].window) }) else {
                suspend(link); continue
            }
            let same = SplitLayout.close(rows[l].frame, p.layout[.left]) && SplitLayout.close(rows[r].frame, p.layout[.right])
            if !same {
                suspend(link)
                // Allow the compositor to finish a restore, or a mouse drag to
                // capture the original size, before declaring a manual resize.
                if drag.map({ p.members.contains($0.key) }) == true { continue }
                if let since = link.mismatch, now - since > 0.38 { remove(link) }
                else if link.mismatch == nil { link.mismatch = now }
                continue
            }
            link.mismatch = nil
            let seam = CGRect(x: p.layout.boundary - 6, y: p.layout.area.minY + 8,
                              width: 12, height: p.layout.area.height - 16)
            let covered = rows.indices.prefix(max(l, r)).contains { i in
                i != l && i != r && rows[i].frame.intersects(seam)
            }
            if covered || picker.isVisible { suspend(link); continue }
            link.divider.present(p.layout, on: screen)
            if link.suggestOnFirstShow {
                link.suggestOnFirstShow = false
                suggestGroup(link)
            }
        }
    }

    private func suspend(_ link: SplitLink) {
        if link.divider.isVisible { link.divider.dismiss() }
        if shortcutPair == link.pair.id { dismissShortcut() }
    }

    // Coalesce drag updates. Never queue an animation's worth of AX calls.
    private func resize(_ link: SplitLink, to x: CGFloat, retry: Bool = true) {
        guard links.contains(where: { $0 === link }) else { return }
        if link.writing { link.pending = x; return }
        let pair = link.pair
        let next = pair.resized(to: x)
        guard next != pair.layout else { return }
        let members = targets(pair.members)
        guard members.count == 2 else { return }
        let moves = [
            SplitMove(target: members[0], from: pair.layout[.left], to: next[.left]),
            SplitMove(target: members[1], from: pair.layout[.right], to: next[.right])
        ]
        link.writing = true
        actions.placeSplit(moves) { [weak self, weak link] result in
            guard let self, let link, let screen = self.displays.first(where: { $0.screenID == pair.screen }) else { return }
            link.writing = false
            var requested = link.pending
            link.pending = nil
            switch result {
            case .applied:
                link.pair.layout = next
                link.divider.present(next, on: screen, feedback: true)
            case let .limited(index, width):
                if retry, let constrained = self.adjustLimit(pair, index, width) {
                    link.pair.leftMin = constrained.leftMin
                    link.pair.rightMin = constrained.rightMin
                    if requested == nil { requested = x }
                }
            case .stale, .failed:
                requested = nil
                self.checkLinks()
            }
            if let requested {
                self.resize(link, to: requested, retry: result == .applied)
            }
            if !link.writing { self.refresh(members) }
        }
    }

    private func restore(_ link: SplitLink) {
        let pair = link.pair
        let members = targets(pair.members)
        guard !link.writing, members.count == 2 else { return }
        link.writing = true
        let moves = [
            SplitMove(target: members[0], from: pair.layout[.left], to: pair.beforeLeft),
            SplitMove(target: members[1], from: pair.layout[.right], to: pair.beforeRight)
        ]
        actions.placeSplit(moves, restoring: true) { [weak self, weak link] result in
            guard let self, let link else { return }
            link.writing = false
            if result == .applied { self.remove(link) }
            else { NSSound.beep() }
            self.refresh(members)
        }
    }

    private func canGroup(_ pair: SplitPair) -> Bool {
        pair.members.allSatisfy { group($0) == nil }
    }

    private func groupPair(_ link: SplitLink) {
        let pair = link.pair
        dismissShortcut()
        guard canGroup(pair) else { return }
        join(pair.left, pair.right)
    }

    private func suggestGroup(_ link: SplitLink) {
        let pair = link.pair
        guard canGroup(pair), link.divider.isVisible else { return }
        shortcutPair = pair.id
        locateShortcut(for: pair)
        hideShortcut?.cancel()
        let hide = DispatchWorkItem { [weak self] in self?.dismissShortcut() }
        hideShortcut = hide
        DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: hide)
    }

    private func locateShortcut(for pair: SplitPair) {
        guard let panel = panels.first(where: { $0.display.screenID == pair.screen }) else { return }
        shortcut.present(on: panel.display, bar: panel.frame)
    }

    private func dismissShortcut() {
        hideShortcut?.cancel()
        hideShortcut = nil
        shortcutPair = nil
        if shortcut.isVisible { shortcut.orderOut(nil) }
    }

    func addCommands(to menu: NSMenu, for keys: [UUID], on display: Display) {
        guard enabled else { return }
        let matches = links.filter { $0.pair.screen == display.screenID && $0.pair.members.contains(where: keys.contains) }
        for link in matches {
            if matches.count > 1 {
                let title = targets(link.pair.members).map { $0.window.title }.joined(separator: " + ")
                let sub = NSMenu()
                addControls(to: sub, link: link)
                menu.command(title, symbol: "rectangle.split.2x1") { }.submenu = sub
            } else { addControls(to: menu, link: link) }
        }
        guard keys.count == 1, matches.isEmpty, let key = keys.first else { return }
        let sub = NSMenu()
        for side in [SplitSide.left, .right] {
            sub.command("靠" + side.name + "，选择搭档", symbol: side == .left ? "rectangle.lefthalf.filled" : "rectangle.righthalf.filled") {
                [weak self] in
                guard let self, let target = targets([key]).first,
                      let row = WindowServer.surfaces()?.first(where: { $0.belongs(to: target.window) }),
                      let i = displays.firstIndex(of: display), Display.owner(of: row.frame, among: displays) == i else { return }
                cancelGesture()
                snap(target, from: row.frame, original: row.frame, side: side, on: display)
            }
        }
        menu.command("分屏", symbol: "rectangle.split.2x1") { }.submenu = sub
    }

    private func addControls(to menu: NSMenu, link: SplitLink) {
        if canGroup(link.pair) {
            menu.command("与分屏搭档成组", symbol: "square.on.square") { [weak self, weak link] in
                if let link { self?.groupPair(link) }
            }
        }
        menu.command("左右等分", symbol: "rectangle.split.2x1") { [weak self, weak link] in
            if let link { self?.resize(link, to: floor(link.pair.layout.area.midX)) }
        }
        menu.command("解除联动", symbol: "link") { [weak self, weak link] in
            if let link { self?.remove(link) }
        }
        guard link.hasOriginalFrames else { return }
        menu.command("还原分屏前布局", symbol: "arrow.uturn.backward") { [weak self, weak link] in
            if let link { self?.restore(link) }
        }
    }
}
